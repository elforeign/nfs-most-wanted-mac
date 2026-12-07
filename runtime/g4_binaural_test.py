#!/usr/bin/env python3
"""Compare the production WAV exporter and measured sweep to the pinned SOFA.

The 360° sweep's largest 1° RMS step is 0.46410 dB, versus 1.35955 dB with
nearest-vertex selection. The worst sample-delta residual against a smooth
reference is 0.0000115 FS, versus 0.2617821 FS in the same broken control.
The near-field ILD rises by at least 3.405 dB, versus 0 dB with its correction
disabled. The sloped-roof echo ITD is +10.981 samples versus +0.300 samples
when the tap uses the direct bearing.
"""
import hashlib
import math
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from g4_dry_test import (
    ACOUSTIC_FRAMES, PULSES as ACOUSTIC_PULSES, build, FFMPEG, make_acoustic_trace,
    read_wave, ROOT, SOURCE, trace_record,
)
from g4_sadie import generate, read_sofa, SOURCE as SOFA_NAME

ANGLES = (0, 30, 90, 180, -90, -30)
CHUNK = 256
FRAMES = (len(ANGLES) * 4 + 4) * CHUNK
PULSES = tuple(math.ceil((i * 4 + 2) * CHUNK / 147) * 147 for i in range(len(ANGLES)))
WET = FRAMES - 2 * CHUNK
SWEEP_FRAMES = 1024
CEILING = 10 ** (-1 / 20)

PROBE = r'''
#define main g4_dry_main
#include "g4_dry.c"
#undef main

static void check_triangle(const HrirMesh *mesh) {
    const HrirFace *face = &mesh->faces[37];
    const HrirVertex *a = &mesh->vertices[face->index[0]];
    const HrirVertex *b = &mesh->vertices[face->index[1]];
    const HrirVertex *c = &mesh->vertices[face->index[2]];
    double direction[3];
    for (unsigned j = 0; j < 3; ++j)
        direction[j] = (double)a->direction[j] + b->direction[j] + c->direction[j];
    HeadFilter filter;
    unsigned index = 0;
    head_filter(mesh, direction, &index, &filter);
    require(index == 37, "wrong triangle at face center");
    for (unsigned ear = 0; ear < 2; ++ear) {
        double delay = ((double)a->delay[ear] + b->delay[ear] + c->delay[ear]) / 3;
        require(fabs(filter.delay[ear] - delay) < 1e-9, "three-vertex delay interpolation");
        for (unsigned tap = 0; tap < HRIR_TAPS; ++tap) {
            double mean = ((double)a->fir[ear][tap] + b->fir[ear][tap] + c->fir[ear][tap]) / 3;
            require(fabs(filter.fir[ear][tap] - mean) < 1e-7, "three-vertex FIR interpolation");
        }
    }
}

static void limiter_fixture(const char *path) {
    enum { LENGTH = 4800 };
    float input[LENGTH * 2] = {0}, reference[LENGTH * NATIVE] = {0};
    for (unsigned i = 0; i < LENGTH; ++i) {
        float peak = i == LENGTH / 2 ? 1.25f : .125f;
        input[2 * i] = peak;
        input[2 * i + 1] = -.5f * peak;
        reference[NATIVE * i] = i == LENGTH / 2 ? .75f : .125f;
        reference[NATIVE * i + 1] = -.5f * reference[NATIVE * i];
    }
    Wave headphones = {.frames = LENGTH, .samples = input, .layout = &stereo};
    Wave lo_ro = {.frames = LENGTH, .samples = reference, .layout = &surround51};
    write_binaural(&headphones, &lo_ro, 1, path);
}

static void near_fixture(Binaural *mix, const char *path) {
    FILE *file = fopen(path, "wb");
    require(file != NULL, "near-field fixture output");
    float output[HEAD_TAIL * 2];
    mix->output = output;
    mix->output_frames = HEAD_TAIL;
    for (unsigned side = 0; side < 2; ++side) {
        for (unsigned cm = 30; cm <= 300; ++cm) {
            double distance = cm / 100.0;
            Trace trace = {.handle = 1, .generation = 1, .azimuth = side ? 16384 : 49152,
                           .listener = {10, 0, 2}, .xyz = {10, (float)(side ? -distance : distance), 2}};
            mix->voices[0] = (BinauralVoice){0};
            memset(output, 0, sizeof output);
            BinauralVoice *voice = binaural_voice(mix, &trace, 0, near_position(&trace, NULL));
            // Arbitrary authored attenuation, held identical for the intact and broken routes.
            binaural_sample(mix, voice, 0, 4096 / distance);
            binaural_tail(mix, voice, HEAD_TAIL);
            require(fwrite(output, sizeof output, 1, file) == 1, "write near-field fixture");
        }
    }
    require(!fclose(file), "close near-field fixture");
}

int main(int argc, char **argv) {
    require(argc == 3 || argc == 4, "expected subset and output");
    if (!strcmp(argv[1], "--limiter")) {
        limiter_fixture(argv[2]);
        return 0;
    }
    Binaural *mix = calloc(1, sizeof *mix);
    require(mix != NULL, "sweep allocation");
    if (argc == 4 && !strcmp(argv[1], "--near")) {
        binaural_init(mix, argv[2], 0, CHUNK);
        near_fixture(mix, argv[3]);
        free(mix->mesh.vertices);
        free(mix->mesh.faces);
        free(mix);
        return 0;
    }
    binaural_init(mix, argv[1], 0, CHUNK);
    if (argc == 4) check_triangle(&mix->mesh);
    enum { STEP = 1024, DEGREES = 361, PERIOD = STEP / 2, REFERENCE_RAMP = 128 };
    mix->output_frames = DEGREES * STEP;
    mix->output = calloc(mix->output_frames * 2, sizeof *mix->output);
    require(mix->output != NULL, "sweep output allocation");
    BinauralVoice *voice = &mix->voices[0];
    float input[PERIOD];
    uint32_t seed = 17;
    for (unsigned i = 0; i < PERIOD; ++i) {
        seed = seed * 1664525u + 1013904223u;
        input[i] = .12f * ((float)(seed >> 8) / 8388608 - 1);
    }
    for (unsigned angle = 0; angle < DEGREES; ++angle) {
        if (argc == 3) binaural_target(mix, voice, angle, 0, 0, 0, angle == 0);
        for (unsigned i = 0; i < STEP; ++i) {
            if (argc == 4 && i < REFERENCE_RAMP) {
                // Reference: move one degree continuously on the sample clock.
                // Preserve convolution history while setting each pose directly.
                double fraction = (double)(i + 1) / REFERENCE_RAMP;
                binaural_target(mix, voice, angle ? angle - 1 + fraction : 0, 0, 0, 0, true);
            }
            unsigned frame = angle * STEP + i;
            binaural_emit(mix, voice, frame, input[i % PERIOD]);
        }
    }
    FILE *out = fopen(argv[2], "wb");
    require(out && fwrite(mix->output, sizeof(float), mix->output_frames * 2, out) == mix->output_frames * 2,
            "could not write sweep");
    require(!fclose(out), "could not close sweep");
    free(mix->output);
    free(mix->mesh.vertices);
    free(mix->mesh.faces);
    free(mix);
    return 0;
}
'''


def make_trace(path):
    with path.open('wb') as stream:
        stream.write(b'G4NULL01')
        stream.write(trace_record(0, 1, voice=1))
        for chunk in range(FRAMES // CHUNK):
            frame = chunk * CHUNK
            stream.write(trace_record(frame, 8, count=CHUNK, after=(0x825957,) * 6, kernel=0x8251f0))
            index = min(chunk // 4, len(ANGLES) - 1)
            angle = ANGLES[index] % 360
            gain = (1, 0, 0, 0, 0, 0)
            sample = [0] * CHUNK
            pcm = [0] * (CHUNK * 6)
            if frame <= PULSES[index] < frame + CHUNK:
                offset = PULSES[index] - frame
                sample[offset] = pcm[offset * 6 + 2] = 8192
            stream.write(trace_record(frame, 3, voice=1, count=CHUNK, bearing=round(angle * 65536 / 360),
                                      after=gain, payload=struct.pack('<256f', *sample)))
            if frame == WET:
                sample[96] = 4096
                stream.write(trace_record(frame, 9, plane=4, count=CHUNK, after=gain,
                                          payload=struct.pack('<256f', *sample), kernel=0x8251f0))
                pcm[96 * 6] = 4096
            stream.write(trace_record(frame, 11, count=CHUNK, payload=struct.pack('<1536h', *pcm)))
        stream.write(trace_record(FRAMES, 2, voice=1))


def cues(ears):
    # Time the broad arrival rather than the largest full-band lobe, which
    # can switch with fractional sample phase or the 44.1 kHz input bandwidth.
    freq = np.fft.rfftfreq(512, 1 / 48000)
    magnitude = np.abs(np.fft.irfft(np.fft.rfft(ears, n=512) * np.exp(-.5 * (freq / 4500) ** 4)))
    peak = np.argmax(magnitude, axis=-1)
    left, center, right = [magnitude[np.arange(2), peak + delta] for delta in (-1, 0, 1)]
    arrival = peak + .5 * (right - left) / (2 * center - left - right)
    energy = np.sum(ears ** 2, axis=-1)
    return arrival[0] - arrival[1], 10 * math.log10(energy[1] / energy[0])


def compare_wavs(work, binary, hrtf, sofa, env):
    trace = work / 'fixture.bin'
    make_trace(trace)
    five, seven, fixed, yaw = (work / f'{name}.wav' for name in ('51', '71', 'fixed', 'yaw'))
    args = [binary, trace, '0', str(FRAMES), five, seven]
    command = [*args, '--hrtf', hrtf, '--binaural']
    proof = subprocess.run([*command, fixed], env=env, capture_output=True, text=True)
    assert proof.returncode == 1 and 'requires NFS_G4_BINAURAL=on' in proof.stderr and not fixed.exists()
    subprocess.run(args, env=env, check=True, stdout=subprocess.DEVNULL)
    baseline = [path.read_bytes() for path in (five, seven)]
    enabled = dict(env, NFS_G4_BINAURAL='on')
    subprocess.run([*command, fixed], env=enabled, check=True, stdout=subprocess.DEVNULL)
    assert baseline == [path.read_bytes() for path in (five, seven)]
    subprocess.run([*command, yaw, '--yaw-sweep', '90'], env=enabled, check=True, stdout=subprocess.DEVNULL)
    assert baseline == [path.read_bytes() for path in (five, seven)]
    print(f'null 5.1 and 7.1 WAVs identical, {sum(map(len, baseline)):,} bytes compared')

    fixed_pcm, yaw_pcm = [np.array(read_wave(path, 2, FRAMES), dtype=np.float64).reshape(-1, 2)
                          for path in (fixed, yaw)]
    assert not np.array_equal(fixed_pcm, yaw_pcm), 'yaw script did not move the response'
    positions, responses = read_sofa(sofa)
    max_error = [0, 0]
    for angle, pulse in zip(ANGLES, PULSES):
        start = pulse * 160 // 147
        actual = cues(fixed_pcm[start - 20:start + 300].T)
        match = (positions[:, 0] == -angle % 360) & (positions[:, 1] == 0)
        expected = cues(responses[match][0])
        error = [abs(a - e) for a, e in zip(actual, expected)]
        max_error = list(map(max, max_error, error))
        print(f'{angle:+4}°  ITD {actual[0]:+7.3f} / {expected[0]:+7.3f} samples; '
              f'ILD {actual[1]:+7.3f} / {expected[1]:+7.3f} dB (render / SOFA)')
    assert max_error[0] <= 1 and max_error[1] <= .5, max_error

    native = np.array(read_wave(five, 6, FRAMES), dtype=np.float64).reshape(-1, 6)
    reference = native[:, :2] + (native[:, [2]] + native[:, 4:]) / math.sqrt(2)
    for pcm in (fixed_pcm, yaw_pcm):
        delta = 10 * math.log10(np.sum(pcm ** 2) / np.sum(reference ** 2))
        peak = np.max(np.abs(pcm)) / 8388608
        wet = (WET + 96) * 160 // 147
        assert np.max(pcm[wet - 20:wet + 60, 0]) > 100000 and not np.any(pcm[wet - 20:wet + 60, 1])
        assert abs(delta) < .001 and peak <= CEILING + 1 / 8388608, (delta, peak)
        print(f'fixture Lo/Ro delta {delta:+.6f} dB, peak {20 * math.log10(peak):.5f} dBFS')


def sweep(work, hrtf):
    probe = work / 'sweep.c'
    probe.write_text(PROBE)
    build(probe, work / 'sweep')
    limited = work / 'limited.wav'
    subprocess.run([work / 'sweep', '--limiter', limited], check=True, stdout=subprocess.DEVNULL)
    pcm = np.array(read_wave(limited, 2, 4410), dtype=np.float64).reshape(-1, 2) / 8388608
    peak = np.max(np.abs(pcm))
    target = 1.25 * (4799 * .125 ** 2 + .75 ** 2)
    delta = 10 * math.log10(np.sum(pcm ** 2) / target)
    static = 10 * math.log10(1.25 * (4799 * .125 ** 2 + 1.25 ** 2) * (CEILING / 1.25) ** 2 / target)
    assert abs(delta) < .001 and abs(peak - CEILING) <= 1 / 8388608
    assert np.max(np.abs(pcm[:, 1] + .5 * pcm[:, 0])) <= 1 / 8388608
    assert abs(static) > .001
    print(f'limiter Lo/Ro delta {delta:+.6f} dB, peak {20 * math.log10(peak):.6f} dBFS; '
          f'static ceiling trim {static:+.6f} dB')
    reference, actual, nearest = (work / f'{name}.f32' for name in ('reference', 'actual', 'nearest'))
    command = [work / 'sweep', hrtf]
    subprocess.run([*command, reference, 'smooth'], check=True)
    subprocess.run([*command, actual], check=True)

    mutant = work / 'mutant'
    mutant.mkdir()
    (mutant / SOURCE.name).write_bytes(SOURCE.read_bytes())
    header = SOURCE.with_name('g4_hrir.h').read_text()
    original = 'memset(filter, 0, sizeof *filter);'
    mutation = '''
            unsigned closest = 0;
            for (unsigned j = 1; j < 3; ++j)
                if (weight[j] > weight[closest]) closest = j;
            for (unsigned j = 0; j < 3; ++j) weight[j] = j == closest;
            total = 1;
            '''
    assert header.count(original) == 1
    (mutant / 'g4_hrir.h').write_text(header.replace(original, mutation + original))
    (mutant / 'g4_binaural.h').write_bytes(SOURCE.with_name('g4_binaural.h').read_bytes())
    (mutant / probe.name).write_text(PROBE)
    build(mutant / probe.name, mutant / 'sweep')
    subprocess.run([mutant / 'sweep', hrtf, nearest], check=True)

    def read(path):
        return np.fromfile(path, dtype='<f4').reshape(361, SWEEP_FRAMES, 2).astype(np.float64)

    def metrics(render, smooth):
        # Measure a full period after each degree transition has settled, per ear.
        level = 10 * np.log10(np.mean(render[:, SWEEP_FRAMES // 2:, :] ** 2, axis=1))
        step = np.max(np.abs(np.diff(level, axis=0)))
        # A click adds an impulse to the first difference of the smooth reference.
        residual = (render - smooth).reshape(-1, 2)
        click = np.max(np.abs(np.diff(residual, axis=0)))
        return step, click

    smooth = read(reference)
    step, click = metrics(read(actual), smooth)
    broken_step, broken_click = metrics(read(nearest), smooth)
    print(f'0→360° sweep max adjacent 1° step {step:.5f} dB, '
          f'max sample-delta residual {click:.7f} FS; '
          f'nearest-only control {broken_step:.5f} dB, {broken_click:.7f} FS')
    assert step <= 1 and click < .0001, (step, click)
    assert broken_step > 1, 'removing interpolation did not fail the 1 dB sweep check'


def spatial_paths(work, hrtf, env):
    mutant = work / 'spatial-mutant'
    mutant.mkdir()
    header = SOURCE.with_name('g4_binaural.h').read_text()
    original = 'if (distance > 0 && distance < 1.2) near_field'
    assert header.count(original) == 1
    (mutant / 'g4_binaural.h').write_text(header.replace(original, 'if (distance < 0) near_field'))
    source = SOURCE.read_text()
    original = 'tap->delay, tap->bearing, tap->elevation'
    assert source.count(original) == 1
    (mutant / SOURCE.name).write_text(source.replace(
        original, 'tap->delay, trace->azimuth * (360.0 / 65536), 0'))
    (mutant / 'sweep.c').write_text(PROBE)
    build(mutant / 'sweep.c', mutant / 'sweep')
    build(mutant / SOURCE.name, mutant / 'renderer')

    def near(probe):
        output = work / 'near.f32'
        subprocess.run([probe, '--near', hrtf, output], check=True)
        pcm = np.fromfile(output, dtype='<f4').astype(np.float64).reshape(2, 271, 512, 2)
        energy = np.sum(pcm ** 2, axis=2)
        compensated = np.sum(energy, axis=-1) * (np.arange(30, 301) / 100) ** 2
        norm_db = 10 * np.log10(compensated / compensated[:, -1:])
        ild = 10 * np.log10(energy[:, :, 1] / energy[:, :, 0]) * np.array([[-1], [1]])
        return norm_db, ild

    norm, ild = near(work / 'sweep')
    _, broken_ild = near(mutant / 'sweep')
    error = np.max(np.abs(norm), axis=0)
    fade = np.max(np.abs(np.diff(ild[:, 85:96], axis=1)))
    rise = np.min(ild[:, 0] - ild[:, -1])
    broken_rise = np.min(broken_ild[:, 0] - broken_ild[:, -1])
    print(f'near-field pair norm max error {np.max(error):.6f} dB '
          f'(0.3/0.6/1.2/3 m: {error[[0, 30, 90, 270]]}); '
          f'fade max 1 cm ILD step {fade:.6f} dB, minimum ILD rise {rise:.6f} dB, '
          f'disabled {broken_rise:.6f} dB')
    assert np.max(error) <= .1 and fade <= .5
    assert np.max(np.diff(ild, axis=1)) <= .00001
    assert rise > .5 and broken_rise <= .5, (rise, broken_rise)

    trace, mesh = (work / name for name in ('reflection.bin', 'reflection-mesh.bin'))
    make_acoustic_trace(trace)
    # Roof z = 5 + y / 2. Its image of the center emitter arrives from
    # listener-right, at (2, -2.4, 4.8) relative to the listener.
    a, b, c, d = (14, -5, 2.5), (14, 5, 7.5), (22, -5, 2.5), (22, 5, 7.5)
    mesh.write_bytes(b'G4MESH01' + struct.pack('<I', 0) + b''.join(
        struct.pack('<I9f', 1, *(p + q + r)) for p, q, r in ((a, b, c), (b, d, c))))
    delay = (math.sqrt(2 ** 2 + 2.4 ** 2 + 4.8 ** 2) - 2) * 48000 / 343
    center = round(ACOUSTIC_PULSES[1] * 160 / 147 + delay)

    def reflection(renderer):
        five, seven, two = (work / f'reflection-{ch}.wav' for ch in (6, 8, 2))
        subprocess.run([renderer, trace, '0', str(ACOUSTIC_FRAMES), five, seven,
                        '--acoustics', mesh, '--binaural', two, '--hrtf', hrtf],
                       env=dict(env, NFS_G4_BINAURAL='on'), check=True, stdout=subprocess.DEVNULL)
        pcm = np.array(read_wave(two, 2, ACOUSTIC_FRAMES), dtype=np.float64).reshape(-1, 2)
        assert not np.any(pcm[center - 120:center - 2])
        echo = pcm[center - 2:center + 300]
        assert np.max(np.abs(echo)) > 10_000
        return cues(echo.T)[0]

    itd = reflection(work / 'renderer')
    broken_itd = reflection(mutant / 'renderer')
    print(f'roof echo ITD {itd:+.3f} samples vs {broken_itd:+.3f} with direct bearing')
    assert itd > 2 and broken_itd <= 2


def main():
    sofa = Path(sys.argv[1]) if len(sys.argv) == 2 else ROOT.parent / 'inputs/sadie2/D2_HRIR_SOFA' / SOFA_NAME
    if not (FFMPEG / 'lib/libswresample.a').is_file() or not sofa.is_file():
        print(f'SKIP: G4 binaural test requires the bundled FFmpeg resampler and {SOFA_NAME}')
        return 3
    env = os.environ.copy()
    env.pop('NFS_G4_BINAURAL', None)
    with tempfile.TemporaryDirectory(prefix='g4-binaural-') as directory:
        work = Path(directory)
        hrtf = generate(sofa, work / 'sadie')
        duplicate = generate(sofa, work / 'duplicate')
        assert hrtf.read_bytes() == duplicate.read_bytes(), 'SADIE subset generation was not deterministic'
        assert (hrtf.parent / 'LICENSE-Apache-2.0.txt').read_bytes() == (
            ROOT / 'media/licenses/SADIE-II-Apache-2.0.txt').read_bytes()
        assert (hrtf.parent / 'NOTICE.md').read_bytes() == (ROOT / 'runtime/docs/sadie-d2.md').read_bytes()
        print(f'SADIE subset SHA-256 {hashlib.sha256(hrtf.read_bytes()).hexdigest()}')
        build(SOURCE, work / 'renderer')
        compare_wavs(work, work / 'renderer', hrtf, sofa, env)
        sweep(work, hrtf)
        spatial_paths(work, hrtf, env)
    return 0


if __name__ == '__main__':
    sys.exit(main())

#!/usr/bin/env python3
"""Offline G4 production panner, world acoustics and WAV proof.

WAV FL/FR swap control: good 0, swapped 1, with all header fields held fixed.
Acoustics controls in signed 24-bit units: blocked peak 147,246 vs 2,090,489
without the barrier, and delayed peak 140,612 vs 0 without the roof or
with the source-to-roof leg obstructed.
Unchanged EA PCM has zero errors.
The fixture replays runtime/g4_dry.c with runtime/g4_acoustics.h and covers
the exact speakers and interpolated bearings.
"""
import csv
import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'runtime/g4_dry.c'
FFMPEG = ROOT / 'third_party/ffmpeg'
HEADER = struct.Struct('<Q18I26f')
PCM_GUID = uuid.UUID('00000001-0000-0010-8000-00aa00389b71')
NATIVE_FRAMES = 10 * 256
PULSE = 96

PROBE = r'''
#define main g4_dry_main
#include "g4_dry.c"
#undef main

static double check_ramp(const Layout *layout) {
    Renderer renderer = {.layout = layout};
    Block block = {.trace = {.kind = RAMP, .family = 1, .generation = 1, .emitter = 1,
                            .xyz = {31, 12, 54}, .frames = 16}};
    Mix mix = {.blocks = &block, .count = 1};
    Planes planes;
    float output[CHUNK * CHANNELS];
    double max_db = 0, previous_center = 1;
    for (unsigned i = 0; i < CHUNK; ++i) block.samples[i] = i % 2 ? -4096 : 4096;
    block.trace.from[0] = .25; block.trace.from[1] = 1; block.trace.from[5] = .125;
    block.trace.to[0] = .75; block.trace.to[1] = .5; block.trace.to[5] = .125;
    for (unsigned part = 0; part < 4; ++part) {
        unsigned offset = part % 2 ? (part < 2 ? 8 : 64) : 0;
        unsigned count = part < 2 ? 8 : part == 2 ? 64 : 192;
        if (part == 2) {
            mix.start.frame = block.trace.frame = 16;
            block.trace.kind = DRY;
            block.trace.frames = 256;
            block.trace.azimuth = 16384;
        }
        render_slice(&renderer, &mix, offset, count, true, &planes, output);
        for (unsigned i = 0; i < count; ++i) {
            unsigned sample = offset + i;
            double t = part < 2 ? (double)(sample + 1) / 17 : 1;
            double c = .25 + .5 * t, fr = 1 - .5 * t;
            double expected = (c * c + fr * fr + .125 * .125) / 64;
            double actual = 0;
            for (unsigned ch = 0; ch < layout->channels; ++ch) {
                double s = output[i * layout->channels + ch];
                actual += s * s;
            }
            max_db = fmax(max_db, fabs(10 * log10(actual / expected)));
            float lfe = output[i * layout->channels + LFE];
            require(lfe == (sample % 2 ? -.015625f : .015625f), "EA LFE changed");
            if (part >= 2) {
                double center = fabs(output[i * layout->channels + FC]);
                double step = (double)sample / 256;
                double expected_center = hypot(.75, .5) / 8 *
                    (1 - step) / hypot(1 - step, step);
                require(fabs(center - expected_center) < 1e-7 &&
                        center < previous_center, "sample-clock pan ramp drifted");
                previous_center = center;
            }
        }
    }
    // The next sample reaches the target. A reused slot starts at its own bearing.
    mix.start.frame = block.trace.frame = 272;
    render_slice(&renderer, &mix, 0, 1, true, &planes, output);
    require(output[FC] == 0, "pan never reached its target");
    block.trace.generation = 2;
    block.trace.azimuth = 0;
    render_slice(&renderer, &mix, 0, 1, true, &planes, output);
    require(output[FC] > .1f, "reused slot inherited pan");
    for (unsigned ch = 0; ch < layout->channels; ++ch)
        require(ch == FC || ch == LFE || output[ch] == 0, "reused slot leaked stale pan");
    free(renderer.energy);
    return max_db;
}

int main(void) {
    const Layout *layouts[] = {&surround51, &surround71};
    const double bearings[] = {-150, -135, -110, -90, -45, -30, 0, 30, 45, 90, 110, 135, 150, 180, 360};
    for (unsigned l = 0; l < 2; ++l) {
        const Layout *layout = layouts[l];
        for (unsigned i = 0; i < sizeof bearings / sizeof *bearings; ++i) {
            double gains[CHANNELS];
            pan_gains(layout, bearings[i], gains);
            printf("pan %u %.0f", layout->channels, bearings[i]);
            for (unsigned ch = 0; ch < layout->channels; ++ch) printf(" %.10f", gains[ch]);
            puts("");
        }
        printf("energy %u %.10f\n", layout->channels, check_ramp(layout));
    }
}
'''


def build(source, executable):
    libs = [FFMPEG / 'lib' / f'lib{name}.a' for name in ('swresample', 'avutil')]
    subprocess.run(['clang', '-O3', '-std=c11', '-Wall', '-Wextra', '-Werror', '-ffp-contract=off',
                    '-I', ROOT / 'runtime', '-I', FFMPEG / 'include', source, *libs, '-lm',
                    '-o', executable], check=True)


def check_pan(probe):
    got, energy = {}, {}
    for line in subprocess.check_output([probe], text=True).splitlines():
        kind, channels, first, *rest = line.split()
        if kind == 'pan':
            got[int(channels), int(first)] = tuple(map(float, rest))
        else:
            energy[int(channels)] = float(first)
    speakers51 = {-110: 4, -30: 0, 0: 2, 30: 1, 110: 5, 360: 2}
    speakers71 = {-150: 4, -90: 6, -30: 0, 0: 2, 30: 1, 90: 7, 150: 5, 360: 2}
    between51 = {
        45: {1: .961559262, 5: .274597497},
        135: {5: .906307787, 4: .422618262},
    }
    between71 = {
        45: {1: .939070802, 7: .343723769},
        135: {7: .343723769, 5: .939070802},
    }
    mirror = (1, 0, 2, 3, 5, 4, 7, 6)
    scored = 0
    for channels, speakers, between in ((6, speakers51, between51), (8, speakers71, between71)):
        expected = {bearing: {channel: 1} for bearing, channel in speakers.items()}
        expected.update(between)
        expected[180] = {4: math.sqrt(.5), 5: math.sqrt(.5)}
        for angle, gains in between.items():
            expected[-angle] = {mirror[ch]: gain for ch, gain in gains.items()}
        for angle, gains in expected.items():
            for channel, gain in enumerate(got[channels, angle]):
                assert abs(gain - gains.get(channel, 0)) < 1e-8, (channels, angle, channel, gain)
            scored += 1
        assert energy[channels] < 0.1, (channels, energy)
    print(f'{scored} angle rows, sample-clock ramp across splits and slot reuse PASS; '
          f'worst independent sample energy errors 5.1={energy[6]:.8f} dB 7.1={energy[8]:.8f} dB')


def trace_record(frame, kind, *, voice=0, plane=0, bearing=0, count=0, payload=b'',
                 before=(0,) * 6, after=(0,) * 6, kernel=0, xyz=None, listener=(0,) * 3, family=1):
    # Each bound synthetic voice has its own handle, generation, emitter and slot.
    if xyz is None:
        xyz = (40, 50, 60) if voice else (0,) * 3
    return HEADER.pack(frame, kind, voice, voice, voice, 0, 0, voice or plane, family if voice else 0, 0, bearing,
                       count, len(payload), kernel, *(0,) * 5, *xyz, *listener,
                       *before, *after, *(0,) * 8) + payload


def make_trace(path):
    data = bytearray(b'G4NULL01')
    # Slot indices here follow the independently decoded EA plane order.
    ea_planes = (4, 1, 0, 5, 3, 2)
    for index in range(10):
        frame = 256 * index
        tail = (0, 0, 0, 0, 1700, 0) if index == 9 else (0,) * 6
        data.extend(trace_record(frame, 8, count=256, before=tail, after=(0x825957,) * 6, kernel=0x8251f0))
        mono = struct.pack('<256f', *(8192 if i == PULSE else 0 for i in range(256)))
        pcm = [0] * (256 * 6)
        if index < 6:
            gains = tuple(int(plane == ea_planes[index]) for plane in range(6))
            data.extend(trace_record(frame, 3, count=256, after=gains, payload=mono))
            pcm[PULSE * 6 + index] = 8192
        elif index < 8:
            voice = index - 5
            data.extend(trace_record(frame, 1, voice=voice))
            data.extend(trace_record(frame, 3, voice=voice, count=256, bearing=16384 if index == 6 else 49152,
                                     after=(1, 0, 0, 0, 0, 0), payload=mono))
            data.extend(trace_record(frame + 256, 2, voice=voice))
            pcm[PULSE * 6 + 2] = 8192
        elif index == 8:
            data.extend(trace_record(frame, 9, plane=2, count=256, after=(1, 0, 0, 0, 0, 0),
                                     payload=mono, kernel=0x8251f0))
            pcm[PULSE * 6 + 5] = 8192
        else:
            for i in range(16):
                pcm[i * 6] = (16 - i) * 100
        data.extend(trace_record(frame, 11, count=256, payload=struct.pack('<1536h', *pcm)))
    path.write_bytes(data)


def read_wave(path, channels, frames=NATIVE_FRAMES):
    blob = path.read_bytes()
    assert blob[:4] == b'RIFF' and blob[8:12] == b'WAVE', path
    assert struct.unpack_from('<I', blob, 4)[0] == len(blob) - 8
    chunks = {}
    offset = 12
    while offset < len(blob):
        name, size = struct.unpack_from('<4sI', blob, offset)
        offset += 8
        chunks[name] = blob[offset:offset + size]
        offset += size + size % 2
    assert offset == len(blob)
    fmt = chunks[b'fmt ']
    assert struct.unpack('<HHIIHHHHI', fmt[:24]) == (0xfffe, channels, 48000, 48000 * channels * 3,
                                                    channels * 3, 24, 22, 24, {2: 0x3, 6: 0x3f, 8: 0x63f}[channels])
    assert uuid.UUID(bytes_le=fmt[24:]) == PCM_GUID
    pcm = chunks[b'data']
    assert len(pcm) == math.ceil(frames * 160 / 147) * channels * 3
    return [int.from_bytes(pcm[i:i+3], 'little', signed=True) for i in range(0, len(pcm), 3)]


def check_wave_order(paths):
    for channels, path in zip((6, 8), paths):
        pcm = read_wave(path, channels)
        routed = [(0,), (1,), (2,), (3,), (4,), (5,),
                  (1, 5) if channels == 6 else (7,), (0, 4) if channels == 6 else (6,), (5,), (0,)]
        for index, expected in enumerate(routed):
            center = round((index * 256 + (PULSE if index < 9 else 5)) * 160 / 147)
            peaks = [max(abs(pcm[frame * channels + ch]) for frame in range(center - 3, center + 4))
                     for ch in range(channels)]
            observed = tuple(ch for ch, peak in enumerate(peaks) if peak > 100_000)
            assert observed == expected, f'channel order mismatch ({channels}ch impulse {index}): {observed} != {expected}'
            assert all(peak == 0 for ch, peak in enumerate(peaks) if ch not in expected), peaks


def check_collision_strip():
    sys.path.insert(0, str(ROOT / 'runtime'))
    from g4_capture_trace import collision_faces, collision_transform

    article = bytearray(96)
    struct.pack_into('<4H', article, 0, 1, 48, 1, 32)
    struct.pack_into('<3f2H', article, 16, 0, 2, 0, 0, 16)
    struct.pack_into('<16h', article, 32, 0, 0, 0, 4, 128, 0, 0, 0, 0, 0, 128, 0, 128, 0, 128, 0)
    struct.pack_into('<3fI3fI', article, 64, 0, 0, 0, 0, 2, 3, 0, 0)
    packed_instance = bytearray(64)
    struct.pack_into('<3f', packed_instance, 0, 0, 0, 1)
    packed_instance[0x12] = 1
    struct.pack_into('<3f', packed_instance, 0x20, -1, 0, 0)
    struct.pack_into('<3f', packed_instance, 0x30, 10, 20, 30)
    faces = list(collision_faces(article, collision_transform(packed_instance, 0)))
    assert faces[:2] == [(1, 10, 30, -18, 9, 30, -18, 10, 29, -18),
                         (1, 10, 29, -18, 9, 30, -18, 9, 29, -18)]
    assert faces[2:] == [(2, 10, 30, -20, 8, 30, -20, 10, 30, -17),
                         (2, 8, 30, -20, 8, 30, -17, 10, 30, -17)]


ACOUSTIC_FRAMES = 18432
PULSES = (2048 + PULSE, 8192 + PULSE, 16384 + PULSE)


def make_acoustic_trace(path, family=1):
    data = bytearray(b'G4NULL01')
    for frame in range(0, ACOUSTIC_FRAMES, 256):
        data.extend(trace_record(frame, 8, count=256, after=(0x825957,) * 6, kernel=0x8251f0))
        if not frame:
            data.extend(trace_record(frame, 1, voice=1, family=family))
        inside = 3072 <= frame < 12288
        x = 16 if inside else 8
        samples = [8192 if frame + i in PULSES else 0 for i in range(256)]
        data.extend(trace_record(frame, 3, voice=1, count=256, xyz=(x + 2, 0, 2), listener=(x, 0, 2), family=family,
                                 after=(1, 0, 0, 0, 0, 0), payload=struct.pack('<256f', *samples)))
        pcm = [0] * (256 * 6)
        pcm[2::6] = samples
        data.extend(trace_record(frame, 11, count=256, payload=struct.pack('<1536h', *pcm)))
    path.write_bytes(data)


def make_mesh(path, *, roof=True, barrier=True, obstruct_echo=False):
    zone = struct.pack('<IfI8f', 3, 5, 4, 15, -4, 19, -4, 19, 4, 15, 4)
    a, b, c, d = (14, -5, 5), (14, 5, 5), (22, -5, 5), (22, 5, 5)
    # The downward-facing roof reflects from (17, 0, 5). The low barrier
    # intersects the direct ray while the specular ray passes above it.
    e, f, g, h = (16.8, -1, 0), (16.8, 1, 0), (16.8, -1, 2.55), (16.8, 1, 2.55)
    faces = ([(1, a, b, c), (1, b, d, c)] if roof else [])
    faces += ([(2, e, f, g), (2, f, h, g)] if barrier else [])
    if obstruct_echo:
        # This face spans only the reflected leg between the source and roof.
        faces.append((1, (17.5, -1, 3), (17.5, 1, 3), (17.5, 0, 4.2)))
    # Floor fallback also makes the mesh valid when neither surface is used.
    faces += [(1, (0, 0, 0), (1, 0, 0), (0, 1, 0))]
    path.write_bytes(b'G4MESH01' + struct.pack('<I', 1) + zone + b''.join(
        struct.pack('<I9f', kind, *(v1 + v2 + v3)) for kind, v1, v2, v3 in faces))


def check_acoustics(binary, work):
    trace, mesh, table = (work / name for name in ('acoustic.bin', 'mesh.bin', 'control.tsv'))
    make_acoustic_trace(trace)
    paths = [work / f'acoustic-{ch}.wav' for ch in (6, 8)]
    render = [binary, trace, '0', str(ACOUSTIC_FRAMES), *paths]

    def levels(fixture):
        log = subprocess.check_output([*render, *fixture], text=True)
        assert log.count('ea_changed=0 ea_max_lsb=0') == 2
        pcm = read_wave(paths[0], 6, ACOUSTIC_FRAMES)
        delay = (math.hypot(2, 6) - 2) * 44100 / 343

        def peak(frame):
            center = round(frame * 160 / 147)
            return max(abs(pcm[i * 6 + 2]) for i in range(center - 8, center + 9))

        return tuple(peak(pulse + delta) for pulse in PULSES for delta in (0, delay))

    base = levels([])
    assert min(base[::2]) > 1_000_000 and base[1::2] == (0, 0, 0), base
    make_mesh(mesh)
    live = levels(['--acoustics', mesh, '--acoustic-log', table])
    assert live[:2] == base[:2] and live[4:] == base[4:], live
    assert live[2] < base[2] / 2 and live[3] > base[2] / 20, live
    with table.open() as stream:
        controls = list(csv.DictReader(stream, delimiter='\t'))
    assert [controls[i]['enclosed'] for i in (0, 8, -1)] == ['0', '1', '0'], controls
    assert max(float(row['occlusion']) for row in controls) == 1

    make_mesh(mesh, roof=False)
    no_roof = levels(['--acoustics', mesh])
    assert no_roof[2] == live[2] and no_roof[3] == 0, no_roof
    make_mesh(mesh, obstruct_echo=True)
    echo_blocked = levels(['--acoustics', mesh])
    assert echo_blocked[2] == live[2] and echo_blocked[3] == 0, echo_blocked
    make_mesh(mesh, barrier=False)
    no_barrier = levels(['--acoustics', mesh])
    assert no_barrier[2] == base[2] and no_barrier[3] == live[3], no_barrier
    assert no_barrier[2] >= base[2] / 2 and no_roof[3] <= base[2] / 20

    make_mesh(mesh)
    make_acoustic_trace(trace, family=5)
    engine = levels(['--acoustics', mesh])
    assert engine[2] == base[2] and engine[3] == live[3], engine
    make_acoustic_trace(trace)
    make_mesh(mesh, roof=False, barrier=False)
    subprocess.run(render, check=True, stdout=subprocess.DEVNULL)
    off = [path.read_bytes() for path in paths]
    levels(['--acoustics', mesh])
    assert off == [path.read_bytes() for path in paths]
    print(f'acoustics PASS: blocked pulse {live[2]} vs {no_barrier[2]} without barrier, '
          f'delayed reflection {live[3]} vs {no_roof[3]} without roof / {echo_blocked[3]} with blocked leg, '
          'EA and clear-path WAVs byte-exact')


def main():
    if not (FFMPEG / 'lib/libswresample.a').is_file():
        print('SKIP: G4 WAV test needs the bundled FFmpeg resampler')
        return 3
    with tempfile.TemporaryDirectory(prefix='g4-dry-') as directory:
        work = Path(directory)
        probe = work / 'probe.c'
        probe.write_text(PROBE)
        build(probe, work / 'probe')
        check_pan(work / 'probe')
        check_collision_strip()
        trace = work / 'fixture.bin'
        make_trace(trace)
        for swap in (False, True):
            source = SOURCE
            if swap:
                source = work / 'swapped.c'
                text = SOURCE.read_text()
                original = 'wave->samples[index] * master'
                assert text.count(original) == 1
                changed = 'wave->samples[index % channels == FL ? index + 1 : index % channels == FR ? index - 1 : index] * master'
                source.write_text(text.replace(original, changed))
            binary = work / ('swapped' if swap else 'renderer')
            build(source, binary)
            paths = [work / f'{binary.name}-{channels}.wav' for channels in (6, 8)]
            log = subprocess.check_output([binary, trace, '0', str(NATIVE_FRAMES), *paths], text=True)
            assert log.count('voices=2 object_frames=512') == 2, log
            assert log.count('ea_changed=0 ea_max_lsb=0') == 2, log
            checked = subprocess.run([sys.executable, '-I', __file__, '--check-order', *paths],
                                     capture_output=True, text=True)
            assert checked.returncode == int(swap), checked.stderr
            if swap:
                assert 'channel order mismatch' in checked.stderr, checked.stderr
            else:
                check_acoustics(binary, work)
        print('5.1 0x003f and 7.1 0x063f masks, 24-bit/48 kHz and 10 routing impulses per layout PASS')
        print('WAV ordering proof: good exit 0, FL/FR swap exit 1')
    return 0


if __name__ == '__main__':
    if len(sys.argv) == 4 and sys.argv[1] == '--check-order':
        check_wave_order([Path(path) for path in sys.argv[2:]])
    else:
        sys.exit(main())

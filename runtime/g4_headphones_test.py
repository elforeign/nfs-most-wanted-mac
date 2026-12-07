#!/usr/bin/env python3
"""Translated Snd bypass, stage 2b energy, and the twelve-object cap.

With 13 candidates, the maximum sample-step difference from the smooth
reference was 0.00000995 FS, against 0.02957499 FS without the fade. The
roof echo matched the stage 2b peak frame with 0.0143 dB gain error.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from g4_binaural_test import SOFA_NAME
from g4_dry_test import FFMPEG, ROOT, make_mesh
from g4_live_test import build as build_guest, recomp
from g4_sadie import generate

PROBE = r'''
#define main g4_dry_main
#include "g4_dry.c"
#undef main
#include "g4_headphones.h"

enum { OBJECTS = 13, BLOCKS = 8, LENGTH = BLOCKS * HEAD_CHUNK, OUTPUT = 2240 };
static float actual[2][OUTPUT], expected[2][OUTPUT], raw_bed[2][LENGTH + RESAMPLE_TAPS];
static float dry[OBJECTS][2 * OUTPUT];
static float mono(unsigned slot, unsigned frame) {
    float level = slot < 11 ? .12f : .05f;
    return level * cosf(frame * .013f);
}
static float fold(unsigned slot, unsigned ear) {
    return ((slot + ear) % 2 ? .3f : 1.f) / 4;
}
static float smooth(unsigned progress) {
    double t = fmin(progress, 128) / 128;
    return (float)(t * t * (3 - 2 * t));
}
static float reference_weight(unsigned slot, unsigned block, unsigned elapsed) {
    if (slot < 11) return block ? 1 : smooth(elapsed);
    if (slot == 11) {
        if (!block) return smooth(elapsed);
        if (block < 4) return 1;
        if (block == 4 && elapsed < 128) return 1 - smooth(elapsed);
        return 0;
    }
    if (block < 5) return 0;
    return block == 5 ? smooth(elapsed) : 1;
}
static unsigned bearing(unsigned slot) { return 0x9234 + slot * 1287; }

static void stage2b(Binaural *ref) {
    for (unsigned slot = 0; slot < OBJECTS; ++slot) {
        BinauralVoice voice = {0};
        binaural_target(ref, &voice, bearing(slot) * (360. / 65536), 0, .35, .9, true);
        ref->wave_start = 0;
        ref->output_frames = OUTPUT;
        ref->output = dry[slot];
        unsigned start = slot == 12 ? 5 * HEAD_CHUNK : 0;
        for (unsigned frame = start; frame < LENGTH; ++frame)
            binaural_capture(ref, &voice, frame, mono(slot, frame));
    }
    for (unsigned frame = 0; frame < LENGTH; ++frame) {
        unsigned block = frame / HEAD_CHUNK;
        uint64_t first = head_output_index(block * HEAD_CHUNK);
        unsigned elapsed = (unsigned)((uint64_t)frame * 160 / 147 + 1 - first);
        for (unsigned slot = 0; slot < OBJECTS; ++slot)
            for (unsigned ear = 0; ear < 2; ++ear)
                raw_bed[ear][frame + RESAMPLE_TAPS] += mono(slot, frame) * fold(slot, ear) *
                    (1 - reference_weight(slot, block, elapsed));
    }
    for (unsigned frame = 0; frame < head_output_index(LENGTH); ++frame) {
        unsigned source = frame * 147 / 160, phase = frame * 147 % 160;
        unsigned block = source / HEAD_CHUNK;
        unsigned elapsed = frame + 1 - head_output_index(block * HEAD_CHUNK);
        for (unsigned ear = 0; ear < 2; ++ear) {
            double sample = 0;
            for (unsigned i = 0; i < RESAMPLE_TAPS; ++i)
                sample += raw_bed[ear][source + RESAMPLE_TAPS - i] * ref->resample[phase][i];
            for (unsigned slot = 0; slot < OBJECTS; ++slot)
                sample += dry[slot][2 * frame + ear] * reference_weight(slot, block, elapsed);
            expected[ear][frame] = (float)sample;
        }
    }
}

static void render_block(Headphones *mix, unsigned begin, float output[2][OUTPUT]) {
    for (unsigned offset = 0; offset < HEAD_CHUNK;) {
        uint64_t frame = begin + offset, first = head_output_index(frame);
        unsigned frames = (unsigned)((first + HEAD_QUANTUM) * HEAD_DOWN / HEAD_UP - frame);
        if (frames > HEAD_CHUNK - offset) frames = HEAD_CHUNK - offset;
        float bed[2][HEAD_QUANTUM] = {0}, stereo[2][HEAD_QUANTUM], native[2][HEAD_CHUNK];
        for (unsigned slot = 0; slot < mix->count; ++slot)
            for (unsigned ear = 0; ear < 2; ++ear)
                for (unsigned i = 0; i < frames; ++i)
                    bed[ear][i] += mix->stems[mix->slots[slot]].fold[ear][offset + i];
        head_quantum(mix, frame, offset, frames, bed, stereo, native);
        for (unsigned ear = 0; ear < 2; ++ear)
            memcpy(output[ear] + first, stereo[ear], (mix->output_next - first) * sizeof(float));
        offset += frames;
    }
    head_clear_stems(mix);
}

static void live_mix(Headphones *mix) {
    for (unsigned block = 0; block < BLOCKS; ++block) {
        unsigned begin = block * HEAD_CHUNK;
        for (unsigned slot = 0; slot < OBJECTS; ++slot) {
            HeadStem *stem = head_stem(mix, slot, slot + 1);
            stem->bearing = bearing(slot);
            stem->distance = .35f;
            stem->lateral = .9f;
            stem->priority = slot == (block < 4 ? 11 : 12) ? 99 : 0;
            for (unsigned i = 0; i < HEAD_CHUNK; ++i) {
                float sample = mono(slot, begin + i);
                stem->mono[i] = sample;
                stem->power += sample * sample;
                for (unsigned ear = 0; ear < 2; ++ear)
                    stem->fold[ear][i] = sample * fold(slot, ear);
            }
        }
        head_rank(mix);
        render_block(mix, begin, actual);
    }
}

static void roof_pulse(Headphones *mix, float output[2][OUTPUT]) {
    memset(mix->lanes, 0, sizeof mix->lanes);
    memset(mix->bed_src, 0, sizeof mix->bed_src);
    memset(mix->return_src, 0, sizeof mix->return_src);
    mix->source_next = mix->output_next = 0;
    for (unsigned block = 0; block < BLOCKS; ++block) {
        unsigned begin = block * HEAD_CHUNK;
        HeadStem *stem = head_stem(mix, 0, 1);
        stem->player = true;
        stem->position = (Vector){18, 0, 2};
        // An inaudible pilot keeps this lane admitted before the impulse.
        for (unsigned i = 0; i < HEAD_CHUNK; ++i)
            stem->mono[i] = 1e-6f + (begin + i == 600 ? .25f : 0);
        stem->power = 1e-6f;
        if (mix->room) head_room_scene(mix, (Vector){16, 0, 2}, begin);
        head_rank(mix);
        if (mix->room) head_room_query(mix, begin);
        render_block(mix, begin, output);
    }
}

static void check_roof(Headphones *mix, Binaural *ref, const char *mesh) {
    HeadRoom *room = calloc(1, sizeof *room);
    require(room != NULL, "headphone room allocation");
    room->mesh = collision_load(mesh);
    require(room->mesh.used, "headphone room mesh");
    roof_pulse(mix, actual);
    mix->room = room;
    roof_pulse(mix, expected);
    require(room->reflections > 0 && !room->shadowed, "roof fixture did not render an unobstructed echo");

    static float offline[2 * OUTPUT];
    ref->early_output = offline;
    ref->early = calloc(SLOTS, sizeof *ref->early);
    require(ref->early != NULL, "stage 2b room allocation");
    // Image source is 2 m ahead and 6 m above the listener.
    double refl = hypot(2, 6);
    double delay = (refl - 2) * (CAPTURE_RATE / 343.);
    Trace trace = {.handle = 1, .generation = 1};
    BinauralVoice *voice = binaural_reflection(ref, &trace, 0, 0, 0, delay, 0, atan2(6, 2));
    for (unsigned i = 0; i < LENGTH; ++i)
        binaural_capture(ref, voice, i, i == 600 ? .25f * .22f * (float)(2 / refl) : 0);
    double error = 0;
    unsigned shift = 0;
    for (unsigned ear = 0; ear < 2; ++ear) {
        double energy = 0, reference = 0;
        unsigned at = 0, reference_at = 0;
        float peak = 0, reference_peak = 0;
        for (unsigned i = 0; i < mix->output_next; ++i) {
            float live = expected[ear][i] - actual[ear][i], ref = offline[2 * i + ear];
            energy += (double)live * live;
            reference += (double)ref * ref;
            if (fabsf(live) > peak) { peak = fabsf(live); at = i; }
            if (fabsf(ref) > reference_peak) { reference_peak = fabsf(ref); reference_at = i; }
        }
        unsigned difference = at > reference_at ? at - reference_at : reference_at - at;
        if (difference > shift) shift = difference;
        error = fmax(error, fabs(10 * log10(energy / reference)));
    }
    printf("roof_reflections=%llu peak_shift=%u energy_db=%.7f\n",
           (unsigned long long)room->reflections, shift, error);
    require(shift <= 2 && error < .5, "room echo differs from stage 2b");
}

int main(int argc, char **argv) {
    require(argc == 3, "expected HRIR subset and acoustic mesh");
    Binaural *ref = calloc(1, sizeof *ref);
    Headphones *mix = calloc(1, sizeof *mix);
    require(ref && mix && headphones_init(mix, argv[1], true), "could not initialize headphone test");
    binaural_init(ref, argv[1], 0, LENGTH);
    stage2b(ref);
    live_mix(mix);
    require(mix->most_objects == 12 && mix->switches == 13 && !mix->drift &&
            mix->source_next == LENGTH && mix->output_next == head_output_index(LENGTH), "wrong cap or clock");
    double error_db = 0, delta = 0;
    for (unsigned ear = 0; ear < 2; ++ear) {
        double a = 0, b = 0;
        for (unsigned i = 0; i < mix->output_next; ++i) {
            a += (double)actual[ear][i] * actual[ear][i];
            b += (double)expected[ear][i] * expected[ear][i];
            if (i >= head_output_index(4 * HEAD_CHUNK)) {
                double step = (double)actual[ear][i] - actual[ear][i - 1];
                double ref_step = (double)expected[ear][i] - expected[ear][i - 1];
                delta = fmax(delta, fabs(step - ref_step));
            }
        }
        error_db = fmax(error_db, fabs(10 * log10(a / b)));
    }
    printf("admissions=%llu max_objects=%u output_frames=%llu drift=%llu energy_db=%.7f sample_delta=%.8f FS\n",
           (unsigned long long)mix->switches, mix->most_objects, (unsigned long long)mix->output_next,
           (unsigned long long)mix->drift, error_db, delta);
    require(delta < .003, "overflow crossfade differs from smooth reference");
    require(error_db < .1, "live energy differs from stage 2b");
    check_roof(mix, ref, argv[2]);
    return 0;
}
'''


def translated(work, hrtf):
    exe = build_guest(work, [])
    pe = recomp.PE()
    image = bytearray(0x1000000)
    for _, _, va, size, raw in pe.sections:
        image[pe.base + va:pe.base + va + size] = pe.data[raw:raw + size]
    (work / 'image').write_bytes(image)
    env = os.environ.copy()
    env.update(NFS_G4_BINAURAL='off', NFS_G4_HRTF=str(hrtf))
    env.pop('NFS_G4_OBJECTS', None)

    def run(mode, binaural, subset=hrtf):
        output = work / 'pcm'
        r = subprocess.run([exe, work / 'image', output, str(mode)],
                           env=dict(env, NFS_G4_BINAURAL=binaural, NFS_G4_HRTF=str(subset)),
                           capture_output=True, text=True, check=True)
        return output.read_bytes(), r.stdout

    retail, _ = run(4, 'off')
    assert retail == run(7, 'unrouted')[0], 'unrouted changed retail PCM'
    assert retail == run(7, 'on', work / 'missing.hrir')[0], 'missing HRIR changed retail PCM'
    routed, counts = run(8, 'on')
    assert 'headphone_frames=2048 objects=2 drift=0' in counts, counts
    pcm = np.frombuffer(routed, '<i2').reshape(-1, 6)
    assert np.any(pcm[:, :2]) and not np.any(pcm[:, 2:]) and retail != routed
    print(f'Off/unrouted/missing HRIR: {len(retail) // 2} identical samples. {counts.strip()}')


def main():
    sofa = Path(sys.argv[1]) if len(sys.argv) == 2 else ROOT.parent / 'inputs/sadie2/D2_HRIR_SOFA' / SOFA_NAME
    if not sofa.is_file() or not (FFMPEG / 'lib/libswresample.a').is_file() or not Path(recomp.EXE).is_file():
        print('SKIP: needs the measured HRIR source, FFmpeg, and translated MW fixture')
        return 3
    with tempfile.TemporaryDirectory(prefix='g4-headphones-') as directory:
        work = Path(directory)
        hrtf = generate(sofa, work / 'sadie')
        translated(work, hrtf)
        mesh = work / 'roof.bin'
        make_mesh(mesh, barrier=False)
        source = work / 'probe.c'
        source.write_text(PROBE)
        for broken in (False, True):
            exe = work / ('broken' if broken else 'live')
            define = ['-DG4_HEAD_NO_OVERFLOW_FADE'] if broken else []
            cmd = ['clang', '-O3', '-std=c11', '-ffp-contract=off', '-Wno-deprecated-declarations',
                   '-I', str(ROOT / 'runtime'), '-I', str(FFMPEG / 'include'), *define, str(source),
                   '-framework', 'Accelerate', str(FFMPEG / 'lib/libswresample.a'),
                   str(FFMPEG / 'lib/libavutil.a'), '-o', str(exe)]
            subprocess.run(cmd, check=True)
            result = subprocess.run([exe, hrtf, mesh], capture_output=True, text=True)
            print(('crossfade disabled: ' if broken else 'live: ') + result.stdout.strip())
            if broken:
                assert result.returncode == 1 and 'overflow crossfade' in result.stderr, result.stderr
            else:
                assert result.returncode == 0, result.stderr
    return 0


if __name__ == '__main__':
    sys.exit(main())

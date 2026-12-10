#!/usr/bin/env python3
"""Translated Snd bypass, stage 2b energy, and the twelve-object cap.

With 13 candidates, the maximum sample-step difference from the smooth
reference was 0.00000995 FS, against 0.02957499 FS without the fade. The
roof echo matched the stage 2b peak frame with 0.0143 dB gain error.

Yaw +90 matched source -90 at 0 samples ITD and 0 dB ILD error. Removing
rotation gave 33.048634 samples and 18.397396 dB. The scripted sweep's largest
adjacent RMS step was 0.214445 dB, against 1.517325 dB without pose smoothing.
The first 0.0001 FS change followed an in-flight pose update by 2.625 ms on
the render clock. Translated Off, no-device and denied each matched 12,288
camera-relative PCM samples.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from g4_binaural_test import SOFA_NAME, cues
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


TRACK_PROBE = r'''
#include <time.h>
#include "g4_headphones.h"

enum { BLOCKS = 96, PULSE_STRIDE = 441, SWEEP_STRIDE = 6 * PULSE_STRIDE, TIMED_BLOCKS = 1000 };
enum { FRONT, LEFT, TURNED, STEP, SWEEP, TIMING };
static HeadPose feed;
static HeadTracking tracking;

static void check(bool okay, const char *reason) {
    if (okay) return;
    fprintf(stderr, "%s\n", reason);
    exit(1);
}

static HeadQuaternion turn(double yaw, double pitch, double roll) {
    double y = -yaw * .008726646259971648, p = pitch * .008726646259971648, r = roll * .008726646259971648;
    return (HeadQuaternion){
        sin(r)*cos(p)*cos(y) - cos(r)*sin(p)*sin(y), cos(r)*sin(p)*cos(y) + sin(r)*cos(p)*sin(y),
        cos(r)*cos(p)*sin(y) - sin(r)*sin(p)*cos(y), cos(r)*cos(p)*cos(y) + sin(r)*sin(p)*sin(y),
    };
}

static void check_center(void) {
    HeadCenter center = {0};
    const double half = sqrt(.5);
    HeadQuaternion origin = {0, -.25881904510252074, 0, .9659258262890683};
    HeadQuaternion got = head_motion_relative(&center, origin, 1);
    check(head_quat_dot(got, head_centered) > .999999, "startup pose was not centred");
    // A right turn is -90 around Core Motion's +Z (up). Compose that with
    // a nonidentity neutral attitude, which maps device coordinates to world.
    HeadQuaternion changed = {-origin.y * half, origin.y * half, -origin.w * half, origin.w * half};
    got = head_motion_relative(&center, changed, 1.25);
    check(head_quat_dot(got, turn(90, 0, 0)) > .999999, "Core Motion yaw conversion");
    for (unsigned i = 1; i < 40; ++i) got = head_motion_relative(&center, changed, 1.25 + i * .25);
    check(head_quat_dot(got, turn(90, 0, 0)) > .999999, "recentered before ten still seconds");
    got = head_motion_relative(&center, changed, 11.25);
    check(head_quat_dot(got, head_centered) > .999999, "still pose was not centred");
    got = head_motion_relative(&center, origin, 12.25);
    check(head_quat_dot(got, head_centered) > .999999, "a returning stream kept a stale centre");

    HeadTracking pose = {.rotation = turn(0, 30, 0)};
    double azimuth = 0, elevation = 0;
    head_tracking_angles(&pose, &azimuth, &elevation, NULL);
    check(fabs(azimuth) < 1e-10 && fabs(elevation + .5235987755982988) < 1e-10, "inverse pitch");
    pose.rotation = turn(0, 0, 30);
    azimuth = 90;
    elevation = 0;
    head_tracking_angles(&pose, &azimuth, &elevation, NULL);
    check(fabs(azimuth - 90) < 1e-10 && fabs(elevation - .5235987755982988) < 1e-10, "inverse roll");
}

static void capture(const float stereo[2][HEAD_QUANTUM], unsigned count, FILE *out) {
    float interleaved[HEAD_QUANTUM][2];
    for (unsigned i = 0; i < count; ++i) {
        interleaved[i][0] = stereo[0][i];
        interleaved[i][1] = stereo[1][i];
    }
    check(fwrite(interleaved, sizeof *interleaved, count, out) == count, "pose fixture write");
}

static int compare_time(const void *a, const void *b) {
    uint64_t left = *(const uint64_t *)a, right = *(const uint64_t *)b;
    return (left > right) - (left < right);
}

static double render(Headphones *mix, unsigned mode, bool track, FILE *out) {
    unsigned blocks = BLOCKS, voices = 1;
    if (mode == SWEEP) blocks = (92 * SWEEP_STRIDE + HEAD_CHUNK - 1) / HEAD_CHUNK;
    if (mode == TIMING) {
        blocks = TIMED_BLOCKS;
        voices = HEAD_OBJECTS;
    }
    tracking = (HeadTracking){.feed = &feed, .rotation = head_centered, .target = head_centered};
    head_pose_clear(&feed);
    mix->tracking = track ? &tracking : NULL;
    memset(mix->lanes, 0, sizeof mix->lanes);
    memset(mix->bed_src, 0, sizeof mix->bed_src);
    memset(mix->return_src, 0, sizeof mix->return_src);
    mix->source_next = mix->output_next = 0;

    uint64_t times[3 * TIMED_BLOCKS];
    unsigned measured = 0, previous = 0;
    for (unsigned block = 0; block < blocks; ++block) {
        unsigned begin = block * HEAD_CHUNK;
        if (mode == TURNED && block == 1) head_pose_publish(&feed, turn(90, 0, 0));
        if (mode == TIMING && track && block % 3 == 0) {
            double seconds = begin / 44100.0;
            head_pose_publish(&feed, turn(80 * sin(seconds * 3), 30 * sin(seconds * 4), 20 * sin(seconds * 5)));
        }
        for (unsigned slot = 0; slot < voices; ++slot) {
            HeadStem *stem = head_stem(mix, slot, slot + 1);
            stem->bearing = mode == LEFT ? 49152 : slot * 65536 / voices;
            stem->power = 1;
            for (unsigned i = 0; i < HEAD_CHUNK; ++i) {
                unsigned frame = begin + i;
                if (mode == TIMING || mode == STEP || mode == FRONT)
                    stem->mono[i] = .125f * sinf(frame * (.31f + .023f * slot));
                else stem->mono[i] = frame % PULSE_STRIDE ? 1e-7f : .25f;
            }
        }
        for (unsigned offset = 0; offset < HEAD_CHUNK;) {
            uint64_t frame = begin + offset, first = head_output_index(frame);
            unsigned frames = (unsigned)((first + HEAD_QUANTUM) * HEAD_DOWN / HEAD_UP - frame);
            if (frames > HEAD_CHUNK - offset) frames = HEAD_CHUNK - offset;
            if (mode == SWEEP) {
                unsigned packet = (unsigned)frame / SWEEP_STRIDE;
                if (packet != previous) head_pose_publish(&feed, turn(4 * packet, 0, 0));
                previous = packet;
            }
            uint64_t start = mode == TIMING ? clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) : 0;
            if (!offset) head_rank(mix);
            float bed[2][HEAD_QUANTUM] = {0}, stereo[2][HEAD_QUANTUM], native[2][HEAD_CHUNK];
            head_quantum(mix, frame, offset, frames, bed, stereo, native);
            unsigned count = (unsigned)(mix->output_next - first);
            if (mode == TIMING && block > 20 && count == HEAD_QUANTUM)
                times[measured++] = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start;
            if (out) capture(stereo, count, out);
            if (mode == STEP && block == 15 && !offset) {
                // Model an update arriving one sample after the quantum polled the feed.
                printf("publication=%llu\n", (unsigned long long)first + 1);
                head_pose_publish(&feed, turn(90, 0, 0));
            }
            offset += frames;
        }
        head_clear_stems(mix);
    }
    check(mix->output_next == head_output_index(blocks * HEAD_CHUNK) && !mix->drift, "pose fixture clock");
    if (mode != TIMING) return 0;
    check(mix->most_objects == HEAD_OBJECTS && measured > 900, "timing needs twelve lanes and full quanta");
    qsort(times, measured, sizeof times[0], compare_time);
    return times[(measured * 99 + 99) / 100 - 1] / 1e6;
}

int main(int argc, char **argv) {
    check(argc == 4, "expected HRIR subset, mode and output path");
    unsigned mode = (unsigned)atoi(argv[2]);
    check_center();
    Headphones *mix = calloc(1, sizeof *mix);
    check(mix && headphones_init(mix, argv[1], false), "pose fixture HRTF setup");
    if (mode >= TURNED) check(headphones_track(mix, argv[1], &tracking), "pose fixture directional setup");
    if (mode == TIMING) {
        double base_a = render(mix, mode, false, NULL), on_a = render(mix, mode, true, NULL);
        double on_b = render(mix, mode, true, NULL), base_b = render(mix, mode, false, NULL);
        printf("full-quantum CPU p99 in ms, stage 3a / tracking: %.6f / %.6f, %.6f / %.6f\n",
               base_a, on_a, base_b, on_b);
        check(fmax(on_a - base_a, on_b - base_b) <= .1, "head tracking exceeded the 0.1 ms p99 CPU budget");
    } else {
        FILE *out = fopen(argv[3], "wb");
        check(out != NULL, "pose fixture output");
        render(mix, mode, mode >= TURNED, out);
        check(!fclose(out), "pose fixture close");
    }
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
    for switch in ('NFS_G4_OBJECTS', 'NFS_G4_HEADTRACK', 'NFS_G4_MESH', 'G4_TEST_MOTION'):
        env.pop(switch, None)

    def run(mode, binaural, subset=hrtf, **motion):
        output = work / 'pcm'
        r = subprocess.run([exe, work / 'image', output, str(mode)],
                           env=dict(env, NFS_G4_BINAURAL=binaural, NFS_G4_HRTF=str(subset), **motion),
                           capture_output=True, text=True, check=True)
        return output.read_bytes(), r.stdout

    retail, _ = run(4, 'off')
    assert retail == run(7, 'unrouted')[0], 'unrouted changed retail PCM'
    assert retail == run(7, 'on', work / 'missing.hrir')[0], 'missing HRIR changed retail PCM'
    inactive, status = run(7, 'off', NFS_G4_HEADTRACK='1', G4_TEST_MOTION='scripted')
    assert inactive == retail and 'motion_checks=0 motion_starts=0 motion_fallbacks=0' in status, status
    routed, counts = run(8, 'on')
    assert 'headphone_frames=2048 objects=2 drift=0' in counts, counts
    assert 'motion_checks=0 motion_starts=0 motion_fallbacks=0' in counts, counts
    off, status = run(8, 'on', NFS_G4_HEADTRACK='0', G4_TEST_MOTION='scripted')
    changes = np.flatnonzero(np.frombuffer(routed, '<i2') != np.frombuffer(off, '<i2'))
    assert not len(changes) and 'motion_checks=0 motion_starts=0 motion_fallbacks=0' in status, (
        len(changes), changes[:12], status)
    for fixture in ('unavailable', 'denied'):
        fallback, status = run(8, 'on', NFS_G4_HEADTRACK='1', G4_TEST_MOTION=fixture)
        assert fallback == routed and 'motion_checks=1 motion_starts=0 motion_fallbacks=1' in status, (fixture, status)
    moved, status = run(8, 'on', NFS_G4_HEADTRACK='1', G4_TEST_MOTION='scripted')
    assert moved != routed and 'motion_checks=1 motion_starts=1 motion_fallbacks=0' in status, status
    pcm = np.frombuffer(routed, '<i2').reshape(-1, 6)
    assert np.any(pcm[:, :2]) and not np.any(pcm[:, 2:]) and retail != routed
    print(f'Off/unrouted/missing HRIR: {len(retail) // 2} identical samples. {counts.strip()}')
    print(f'Head tracking Off, unavailable and denied each matched {len(routed) // 2} stage 3a PCM samples.')


def head_tracking(work, hrtf):
    runtime = ROOT / 'runtime'
    # Compile the shipped provider without invoking Core Motion or opening audio hardware.
    subprocess.run(['clang', '-fobjc-arc', '-Wall', '-Wextra', '-Werror', '-mmacosx-version-min=13.0',
                    '-c', str(runtime / 'g4_head_motion.m'), '-o', str(work / 'motion.o')], check=True)

    def build(directory):
        source = directory / 'tracking.c'
        source.write_text(TRACK_PROBE)
        exe = directory / 'tracking'
        subprocess.run(['clang', '-O2', '-std=c11', '-ffp-contract=off', '-Wno-deprecated-declarations',
                        '-I', str(runtime), str(source), '-framework', 'Accelerate', '-o', str(exe)], check=True)
        return exe

    def capture(exe, mode):
        path = work / 'pose.f32'
        result = subprocess.run([exe, hrtf, str(mode), path], capture_output=True, text=True)
        assert result.returncode == 0, result.stdout + result.stderr
        return np.fromfile(path, dtype='<f4').reshape(-1, 2).astype(np.float64), result.stdout

    def cue(pcm):
        # Same impulse phase after the pose has settled. Use the stage 2a cue metric.
        return np.array(cues(pcm[19200:19680].T))

    renderer = runtime / 'g4_headphones.h'
    without_rotation = work / 'without-rotation'
    without_rotation.mkdir()
    original = 'head_tracking_angles(mix->tracking, &azimuth, &elevation, &right);'
    text = renderer.read_text()
    assert text.count(original) == 1
    (without_rotation / renderer.name).write_text(text.replace(original, '(void)0;'))
    broken = build(without_rotation)
    reference = cue(capture(broken, 1)[0])
    limits = np.array([.061, .325])
    broken_error = abs(cue(capture(broken, 2)[0]) - reference)
    print(f'With rotation removed: ITD error {broken_error[0]:.6f} samples, ILD error {broken_error[1]:.6f} dB')
    assert np.any(broken_error > limits), 'rotation bar still passed with the inverse rotation removed'

    exe = build(work)
    error = abs(cue(capture(exe, 2)[0]) - reference)
    print(f'Yaw +90 vs source -90: ITD error {error[0]:.6f} samples, ILD error {error[1]:.6f} dB')
    assert np.all(error <= limits), error

    def sweep_step(exe):
        pcm, _ = capture(exe, 4)
        pulses = pcm[:len(pcm) // 480 * 480].reshape(-1, 480, 2)
        db = 10 * np.log10(np.sum(pulses[1:] ** 2, axis=(1, 2)))
        return float(np.max(abs(np.diff(db))))

    without_smoothing = work / 'without-smoothing'
    without_smoothing.mkdir()
    pose_header = runtime / 'g4_headtrack.h'
    original = 'double blend = -expm1(-(double)frames / (48 * HEAD_POSE_TAU_MS));'
    text = pose_header.read_text()
    assert text.count(original) == 1
    (without_smoothing / pose_header.name).write_text(text.replace(original, 'double blend = 1;'))
    (without_smoothing / renderer.name).write_bytes(renderer.read_bytes())
    zipper = sweep_step(exe)
    broken_zipper = sweep_step(build(without_smoothing))
    print(f'Head yaw sweep: largest adjacent pulse RMS step {zipper:.6f} dB, {broken_zipper:.6f} dB without smoothing')
    assert zipper < .464 < broken_zipper, (zipper, broken_zipper)

    centered, _ = capture(exe, 0)
    stepped, status = capture(exe, 3)
    published = int(status.strip().split('=', 1)[1])
    changed = np.flatnonzero(np.max(abs(stepped - centered), axis=1) >= 1e-4)
    assert len(changed) and np.array_equal(stepped[:published], centered[:published])
    delay = (changed[0] - published) / 48
    assert 0 <= delay <= 128 / 48 + 32, delay
    print(f'Pose publication to first 0.0001 FS change: {delay:.6f} ms (128 frames + 32 ms budget)')

    result = subprocess.run([exe, hrtf, '5', work / 'unused'], capture_output=True, text=True)
    print(result.stdout.strip())
    assert result.returncode == 0, result.stderr


def main():
    sofa = Path(sys.argv[1]) if len(sys.argv) == 2 else ROOT.parent / 'inputs/sadie2/D2_HRIR_SOFA' / SOFA_NAME
    if not sofa.is_file() or not (FFMPEG / 'lib/libswresample.a').is_file() or not Path(recomp.EXE).is_file():
        print('SKIP: needs the measured HRIR source, FFmpeg, and translated MW fixture')
        return 3
    with tempfile.TemporaryDirectory(prefix='g4-headphones-') as directory:
        work = Path(directory)
        hrtf = generate(sofa, work / 'sadie')
        translated(work, hrtf)
        head_tracking(work, hrtf)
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

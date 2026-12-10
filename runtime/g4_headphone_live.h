// MW adapter for the camera-relative headphone mix. Included by g4_capture.c.
#include "g4_headphones.h"

_Static_assert(MAX_FRAMES == HEAD_CHUNK && MAX_SLOTS == HEAD_SLOTS, "Snd block limits");
static Headphones *headphones;
static HeadPose headphone_pose;
static HeadTracking headphone_tracking = {.feed = &headphone_pose, .rotation = {.w = 1}, .target = {.w = 1}};
static bool headphone_ready, headphone_active, headphone_diagnostics;
static unsigned headphone_frames;
static uint64_t headphone_epoch, headphone_last, headphone_live_frames, headphone_last_report;
static uint32_t headphone_time[1002];
static unsigned headphone_peak, headphone_overflow, headphone_gaps;
static int16_t headphone_reference[HEAD_CHUNK][CHANNELS];

static void headphone_report(void) {
    if (!headphones) return;
    uint64_t quanta = 0, cumulative = 0;
    for (unsigned i = 0; i < sizeof headphone_time / sizeof *headphone_time; ++i) quanta += headphone_time[i];
    unsigned p99 = 0;
    while (p99 <= headphone_peak && (cumulative += headphone_time[p99]) < (99 * quanta + 99) / 100) ++p99;
    diag_event("g4 binaural: source_frame=%llu native_frames=%llu render_frames=%llu expected=%llu "
               "max_drift_frames=%llu gaps=%u objects=%u overflow_chunks=%u admissions=%llu full_quanta=%llu "
               "p99_us=%u max_us=%u reflections=%llu shadowed_frames=%llu",
               (unsigned long long)source_frame, (unsigned long long)headphone_live_frames,
               (unsigned long long)headphones->output_next,
               (unsigned long long)head_output_index(headphone_live_frames),
               (unsigned long long)headphones->drift, headphone_gaps, headphones->most_objects, headphone_overflow,
               (unsigned long long)headphones->switches, (unsigned long long)quanta, p99, headphone_peak,
               headphones->room ? (unsigned long long)headphones->room->reflections : 0,
               headphones->room ? (unsigned long long)headphones->room->shadowed : 0);
}

static void headphone_init(void) {
    const char *mode = getenv("NFS_G4_BINAURAL");
    if (!mode || (strcmp(mode, "on") && strcmp(mode, "unrouted"))) return;
    if (!strcmp(mode, "on")) {
        const char *path = getenv("NFS_G4_HRTF");
        if (!path || !*path) {
            diag_event("g4 binaural: set NFS_G4_HRTF to a G4HRIR01 subset");
            return;
        }
        const char *mesh_path = getenv("NFS_G4_MESH");
        HeadRoom *room = NULL;
        if (mesh_path && *mesh_path) {
            room = calloc(1, sizeof *room);
            if (room) room->mesh = collision_load(mesh_path);
            if (!room || !room->mesh.used) {
                free(room);
                room = NULL;
                diag_event("g4 binaural: could not load G4MESH01 collision mesh");
            }
        }
        Headphones *mix = calloc(1, sizeof *mix);
        if (!mix || !headphones_init(mix, path, room != NULL)) {
            if (room) collision_free(&room->mesh);
            free(room);
            free(mix);
            diag_event("g4 binaural: could not prepare G4HRIR01 filters");
            return;
        }
        mix->room = room;
        headphones = mix;
        const char *tracking = getenv("NFS_G4_HEADTRACK");
        if (tracking && !strcmp(tracking, "1")) {
            const char *reason = g4_head_motion_prepare();
            if (!reason && !headphones_track(mix, path, &headphone_tracking))
                reason = "could not prepare directional filters";
            if (reason) diag_event("g4 head tracking: %s, using camera-relative audio", reason);
            else g4_head_motion_start(&headphone_pose);
        }
        const char *capture = diag_on ? getenv("BOOT_DIAG_G4_CAPTURE") : NULL;
        headphone_diagnostics = headphone_file || (capture && !strcmp(capture, "timing"));
        if (headphone_diagnostics) atexit(headphone_report);
    }
    g4_capture_active = 1;
    if (refill == f_0082049E_orig) refill = g4_0082049E;
}

static void headphone_begin(unsigned frames) {
    headphone_active = false;
    headphone_frames = 0;
    if (!headphones || frames > HEAD_CHUNK || !frames ||
        M8(0x009C2319u) != CHANNELS || !M8(0x009C231Au) || M16(0x009C2046u) != 44100) return;
    // Only enable on the six transparent master converters. The optional
    // guest post-processing callback/filter chain can change the signal layout.
    for (unsigned ch = 0; ch < CHANNELS; ++ch) {
        uint32_t master = M32(0x009C2448u + ch * 4);
        if (!master || M32(master) != 0x00825957u || M32(master + 8) || M32(0x009C2460u + ch * 4))
            return;
    }
    if (!headphone_ready || headphone_last != source_frame) {
        if (headphone_ready) {
            ++headphone_gaps;
            memset(headphones->lanes, 0, sizeof headphones->lanes);
            memset(headphones->bed_src, 0, sizeof headphones->bed_src);
            memset(headphones->return_src, 0, sizeof headphones->return_src);
            head_room_clear(headphones->room);
        }
        if (!headphone_ready) headphone_epoch = source_frame;
        headphone_ready = true;
        // Track silent/discontinuous intervals on the same native clock.
        uint64_t frame = source_frame - headphone_epoch;
        headphones->source_next = frame;
        headphones->output_next = head_output_index(frame);
    }
    headphone_active = true;
    headphone_frames = frames;
}

static void headphone_voice(Cpu *c, int ramp) {
#pragma clang fp reassociate(on)
    if (!headphone_active || (int32_t)c->eax <= 0) return;
    unsigned slot = render_slot(c->esi), offset = ramp ? 0 : c->ebx, frames = ramp ? 16 : c->eax;
    if (slot >= MAX_SLOTS || offset > headphone_frames || frames > headphone_frames - offset) return;
    const Voice *voice = &voices[slot];
    if (!voice->generation || !voice->owner.emitter || !(voice->owner.pose.flags & POSE_VALID)) return;
    uint32_t root = voice_record(voice->root);
    if (!root || M32(root) != voice->handle) return;
    uint32_t samples = M32(0x009C23F4u);
    if (!pointer(samples)) return;
    HeadStem *stem = head_stem(headphones, slot, voice->generation);
    stem->bearing = M16(root + 0x1C);
    stem->priority = M8(root + 0x2A);
    const float *position = voice->owner.pose.position;
    const float *listener = (const float *)(G + 0x00914430u);
    if (headphones->room) {
        unsigned family = voice->owner.family;
        stem->position = vector(position);
        stem->player = family == PLAYER_GINSU || family == PLAYER_BANK || family == PLAYER_GINSU_SECONDARY;
        stem->ea_barrier = family == OPPONENT_ENGINE || family == COP_ENGINE || family == SIREN;
        stem->contact = family == COLLISION_STITCH || family == COLLISION_SCRAPE;
    }
    double dx = position[0] - (double)listener[0], dy = position[1] - (double)listener[1];
    double dz = position[2] - (double)listener[2];
    double distance2 = dx * dx + dy * dy + dz * dz;
    stem->distance = stem->lateral = 0;
    if (listener[2] && distance2 > 0 && distance2 < 1.2 * 1.2) {
        stem->distance = (float)sqrt(distance2);
        stem->lateral = (float)(sqrt(dx * dx + dy * dy) / stem->distance);
    }

    float start[EA_DRY], step[EA_DRY];
    for (unsigned ch = 0; ch < EA_DRY; ++ch) {
        float target = MF32(c->esi + 0x1C + ch * 4);
        start[ch] = ramp ? MF32(c->esi + 4 + ch * 4) : target;
        step[ch] = ramp ? (target - start[ch]) * (1.f / 17) : 0;
    }
    const float fold = .7071067811865476f;
    float power = 0;
    for (unsigned i = 0; i < frames; ++i) {
        float c = start[0] + (i + 1) * step[0], fr = start[1] + (i + 1) * step[1];
        float br = start[2] + (i + 1) * step[2], bl = start[3] + (i + 1) * step[3];
        float fl = start[4] + (i + 1) * step[4];
        float sample = MF32(samples + i * 4) * (1.f / 32768);
        float norm = c * c + fr * fr + br * br + bl * bl + fl * fl;
        stem->mono[offset + i] = sample * sqrtf(norm);
        stem->fold[0][offset + i] = sample * (fl + fold * (c + bl));
        stem->fold[1][offset + i] = sample * (fr + fold * (c + br));
        power += sample * sample * norm;
    }
    stem->power += power;
}

static void headphone_render(unsigned frames) {
    if (!headphone_active || headphone_frames != frames) return;
    float *planes[CHANNELS];
    for (unsigned i = 0; i < CHANNELS; ++i) planes[i] = (float *)(G + M32(0x009C2410u + i * 4));
    if (capture_mix) {
        static const unsigned order[CHANNELS] = {4, 1, 0, 5, 3, 2};
        for (unsigned i = 0; i < frames; ++i)
            for (unsigned ch = 0; ch < CHANNELS; ++ch) {
                float value = planes[order[ch]][i];
                headphone_reference[i][ch] = isfinite(value)
                    ? (int16_t)nearbyintf(fminf(32767.f, fmaxf(-32768.f, value))) : 0;
            }
    }
    float native[2][HEAD_CHUNK];
    const float fold = .7071067811865476f;
    const float pcm_scale = 1.f / 32768;
    for (unsigned offset = 0; offset < frames;) {
        uint64_t begin = headphone_diagnostics ? host_ticks() : 0;
        if (!offset) {
            if (headphones->room) {
                Vector listener = vector((const float *)(G + 0x00914430u));
                head_room_scene(headphones, listener, source_frame);
            }
            head_rank(headphones);
            if (headphones->room) head_room_query(headphones, source_frame);
            headphone_overflow += headphones->count > HEAD_OBJECTS;
        }
        uint64_t frame = source_frame + offset - headphone_epoch;
        uint64_t sample = head_output_index(frame);
        unsigned count = (unsigned)((sample + HEAD_QUANTUM) * HEAD_DOWN / HEAD_UP - frame);
        if (count > frames - offset) count = frames - offset;
        // Keep DSP buffer alignment independent of the caller's stack layout.
        _Alignas(32) float bed[2][HEAD_QUANTUM], stereo[2][HEAD_QUANTUM];
        for (unsigned i = 0; i < count; ++i) {
            unsigned k = offset + i;
            bed[0][i] = (planes[4][k] + fold * (planes[0][k] + planes[3][k])) * pcm_scale;
            bed[1][i] = (planes[1][k] + fold * (planes[0][k] + planes[2][k])) * pcm_scale;
        }
        head_quantum(headphones, frame, offset, count, bed, stereo, native);
        unsigned rendered = (unsigned)(headphones->output_next - sample);
        if (headphone_diagnostics && rendered == HEAD_QUANTUM) {
            unsigned us = (unsigned)((host_ticks() - begin + 999) / 1000);
            if (us > 1001) us = 1001;
            ++headphone_time[us];
            if (us > headphone_peak) headphone_peak = us;
        }
        if (headphone_file) {
            float pcm[2 * HEAD_QUANTUM];
            for (unsigned i = 0; i < rendered; ++i) {
                pcm[2 * i] = stereo[0][i];
                pcm[2 * i + 1] = stereo[1][i];
            }
            Trace trace = {.type = HEAD_PCM, .frame = sample, .frames = rendered,
                           .bytes = rendered * 2 * sizeof(float)};
            enqueue(&trace, pcm);
        }
        offset += count;
    }
    // Preserve the existing linked Snd limiter and final PCM quantization.
    for (unsigned i = 0; i < frames; ++i) {
        planes[4][i] = native[0][i] * 32768.f;
        planes[1][i] = native[1][i] * 32768.f;
    }
    memset(planes[0], 0, frames * sizeof(float));
    memset(planes[2], 0, frames * sizeof(float));
    memset(planes[3], 0, frames * sizeof(float));
    memset(planes[5], 0, frames * sizeof(float));
    head_clear_stems(headphones);
    headphone_last = source_frame + frames;
    headphone_live_frames = headphone_last - headphone_epoch;
    if (headphone_diagnostics && headphone_live_frames >= headphone_last_report) {
        headphone_last_report = headphone_live_frames + 441000;
        headphone_report();
    }
}

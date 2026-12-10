// NFS_G4_OBJECTS: live object panning for bound MW gameplay voices (included by g4_capture.c).
// Off (unset): nothing here runs and the retail mixer bodies execute unchanged.
// on: an admitted voice's dry block is panned by the 5.1 pair panner into EA's master
//     planes at its own chunk offset, and its EA dry gains (all but LFE) read zero while
//     both dry accumulation paths run, so EA skips them. The stop/declick residual
//     00822E1A takes the panned gains instead. EA wet sends, LFE and unbound voices stay EA's.
// unrouted: binding and hooks run but no voice is admitted (the conservation null).
// Objects share EA's chunk, so their clock is EA's source frame: device re-creation,
// pause and seek move both together.

enum { LIVE_OFF, LIVE_ON, LIVE_UNROUTED };
enum { EA_LFE = 5, EA_DRY = 5, LIVE_RAMP = 256 };
static int live_mode;
typedef struct {
    uint32_t generation;
    uint16_t azimuth;
    unsigned progress;
    uint64_t next;
    float from[EA_DRY], target[EA_DRY];
} LivePan;
static LivePan live_pan[MAX_SLOTS];
static _Thread_local int live_slot = -1;
static _Thread_local int live_ramp;
static _Thread_local float live_saved[2][EA_DRY];
static uint64_t live_routed, live_unrouted, live_chunks, live_breaks, live_drift_max, live_residuals;
static uint64_t live_voices, live_omitted, live_next_report;

// 5.1 speakers on EA's planes (C, FR, BR, BL, FL): C 0, fronts +-30, surrounds +-110 degrees.
static const struct { float bearing; unsigned plane; } live_ring[5] = {
    {0, 0}, {30, 1}, {110, 2}, {250, 3}, {330, 4}};

static void live_gains(uint16_t azimuth, float gains[EA_DRY]) {
    double bearing = azimuth * (360.0 / 65536), rad = 0.01745329251994329577;
    unsigned left = 0;
    while (left + 1 < 5 && live_ring[left + 1].bearing <= bearing) ++left;
    unsigned right = (left + 1) % 5;
    double a = live_ring[left].bearing, b = right ? live_ring[right].bearing : 360;
    double x = sin((b - bearing) * rad), y = sin((bearing - a) * rad), norm = 1 / sqrt(x * x + y * y);
    memset(gains, 0, EA_DRY * sizeof *gains);
    gains[live_ring[left].plane] = (float)(x * norm);
    gains[live_ring[right].plane] = (float)(y * norm);
}

static int live_admit_voice(const Voice *voice) {
    if (live_mode != LIVE_ON || M8(0x009C2319u) != CHANNELS) return 0;
    if (!voice->generation || !voice->owner.emitter || !(voice->owner.pose.flags & POSE_VALID)) return 0;
    uint32_t root = voice_record(voice->root);
    return root && M32(root) == voice->handle;
}

static int live_admit(unsigned slot) {
    return slot < MAX_SLOTS && live_admit_voice(&voices[slot]);
}

static LivePan *live_start(unsigned slot, uint64_t frame) {
    Voice *voice = &voices[slot];
    LivePan *pan = &live_pan[slot];
    uint16_t azimuth = M16(voice_record(voice->root) + 0x1C);
    if (pan->generation != voice->generation || pan->next != frame) {
        live_voices += pan->generation != voice->generation;
        *pan = (LivePan){.generation = voice->generation, .azimuth = azimuth, .progress = LIVE_RAMP};
        live_gains(azimuth, pan->target);
        memcpy(pan->from, pan->target, sizeof pan->from);
    } else if (pan->azimuth != azimuth) {
        double t = pan->progress < LIVE_RAMP ? (double)pan->progress / LIVE_RAMP : 1;
        for (unsigned ch = 0; ch < EA_DRY; ++ch) pan->from[ch] += (float)((pan->target[ch] - pan->from[ch]) * t);
        live_gains(azimuth, pan->target);
        pan->azimuth = azimuth;
        pan->progress = 0;
    }
    return pan;
}

// At the render return (flat 00823205, ramp 008229AF) with EAX > 0.
static void g4_live_dry(Cpu *c, int ramp) {
    unsigned slot = render_slot(c->esi);
    int32_t count = (int32_t)c->eax;
    if (live_mode == LIVE_OFF || count <= 0 || slot >= MAX_SLOTS) return;
    unsigned offset = ramp ? 0 : c->ebx, frames = ramp ? 16 : (unsigned)count;
    if (!live_admit(slot) || offset + frames > MAX_FRAMES) {
        live_unrouted += ramp ? 0 : frames;
        return;
    }
    uint64_t frame = source_frame + offset;
    LivePan *pan = &live_pan[slot];
    // A voice's next block must start where its last one ended on EA's source clock.
    if (pan->generation == voices[slot].generation && pan->next != frame) {
        uint64_t drift = pan->next > frame ? pan->next - frame : frame - pan->next;
        if (drift > live_drift_max) live_drift_max = drift;
        ++live_breaks;
    }
    pan = live_start(slot, frame);
    uint32_t record = c->esi, samples = M32(0x009C23F4u);
    for (unsigned ch = 0; ch < EA_DRY; ++ch) {
        live_saved[0][ch] = MF32(record + 4 + ch * 4);
        live_saved[1][ch] = MF32(record + 0x1C + ch * 4);
    }
#ifdef NFS_JOC_LIVE
    float (*object)[1 + JOC_SCENE_BED] = NULL;
    if (atmos.enabled) {
        bool audible = false;
        for (unsigned ch = 0; ch < EA_DRY; ++ch)
            audible |= live_saved[1][ch] != 0 || (ramp && live_saved[0][ch] != 0);
        if (audible) object = atmos_voice(slot, offset, frames, pan->azimuth);
    }
    // EA planes C FR BR BL FL -> the five JOC speaker rows.
    static const unsigned bed_row[EA_DRY] = {2, 1, 4, 3, 0};
#endif
    for (unsigned i = 0; i < frames; ++i) {
        float s = MF32(samples + i * 4);
        double horizontal = 0;
        for (unsigned ch = 0; ch < EA_DRY; ++ch) {
            // 0082279F steps a changed gain by 1/17 per sample; a flat block uses the target.
            float from = live_saved[0][ch], to = live_saved[1][ch];
            double g = ramp && from != to ? from + ((double)to - from) * (i + 1) / 17 : to;
            horizontal += (s * g) * (s * g);
        }
        double t = pan->progress + i < LIVE_RAMP ? (double)(pan->progress + i) / LIVE_RAMP : 1;
        double scale = copysign(sqrt(horizontal), s);
#ifdef NFS_JOC_LIVE
        double normal = 1;
        if (object) object[i][0] = isfinite(scale) ? (float)(scale / 32768) : 0;
        if (atmos.enabled && t < 1) {
            double power = 0;
            for (unsigned ch = 0; ch < EA_DRY; ++ch) {
                double g = pan->from[ch] + (pan->target[ch] - pan->from[ch]) * t;
                power += g * g;
            }
            normal = 1 / sqrt(power);
        }
#endif
        for (unsigned ch = 0; ch < EA_DRY; ++ch) {
            double g = pan->from[ch] + (pan->target[ch] - pan->from[ch]) * t;
#ifdef NFS_JOC_LIVE
            g *= normal;
#endif
            float sample = (float)(scale * g);
            if (g != 0) MF32(M32(0x009C2410u + ch * 4) + (offset + i) * 4) += sample;
#ifdef NFS_JOC_LIVE
            if (object) object[i][1 + bed_row[ch]] = isfinite(sample) ? sample / 32768 : 0;
#endif
        }
    }
    // The ramp returns 16 and the flat block of the same chunk starts at offset 16.
    pan->next = frame + frames;
    pan->progress = pan->progress + frames < LIVE_RAMP ? pan->progress + frames : LIVE_RAMP;
#ifndef G4_LIVE_KEEP_EA_DRY  // g4_live_test.py builds the broken-omission control with it
    for (unsigned ch = 0; ch < EA_DRY; ++ch) {
        MF32(record + 4 + ch * 4) = 0;
        MF32(record + 0x1C + ch * 4) = 0;
    }
    live_slot = (int)slot;
    ++live_omitted;
#endif
    live_ramp = ramp;
    live_routed += ramp ? 0 : frames;
}

// After the dry loop (flat 00823291, ramp 00822B2E): EA's own gains come back. The ramp
// path leaves from = to, as 00822AEA does for every changed gain.
static void g4_live_restore(Cpu *c) {
    (void)c;
    if (live_slot < 0) return;
    uint32_t record = M32(RENDER_TABLE) + (unsigned)live_slot * RENDER_SIZE;
    for (unsigned ch = 0; ch < EA_DRY; ++ch) {
        MF32(record + 4 + ch * 4) = live_ramp ? live_saved[1][ch] : live_saved[0][ch];
        MF32(record + 0x1C + ch * 4) = live_saved[1][ch];
    }
    live_slot = -1;
}

// 00822E1A adds dry_from[ch] * last sample into the declick residual 009C242C. A routed
// voice adds its panned level there instead.
// The capture closes the voice first, so the caller passes the voice as it was.
static void g4_live_stop(Cpu *c, void (*stop)(Cpu *), const Voice *voice) {
    unsigned slot = arg(c, 0);
    if (slot >= MAX_SLOTS || !live_admit_voice(voice)) { stop(c); return; }
    uint32_t record = M32(RENDER_TABLE) + slot * RENDER_SIZE;
    float saved[EA_DRY], last = MF32(record + 0x3C);
    double horizontal = 0;
    for (unsigned ch = 0; ch < EA_DRY; ++ch) {
        saved[ch] = MF32(record + 4 + ch * 4);
        horizontal += (double)saved[ch] * saved[ch];
        MF32(record + 4 + ch * 4) = 0;
    }
    stop(c);
    LivePan *pan = &live_pan[slot];
    double t = pan->progress < LIVE_RAMP ? (double)pan->progress / LIVE_RAMP : 1;
    double level = last * sqrt(horizontal);
    if (pan->generation == voice->generation && level != 0) {
        for (unsigned ch = 0; ch < EA_DRY; ++ch)
            MF32(0x009C242Cu + ch * 4) += (float)(level * (pan->from[ch] + (pan->target[ch] - pan->from[ch]) * t));
        ++live_residuals;
    }
    for (unsigned ch = 0; ch < EA_DRY; ++ch) MF32(record + 4 + ch * 4) = saved[ch];
    pan->generation = 0;
}

static void live_report(void) {
    diag_event("g4 objects: mode=%s source_frame=%llu voices=%llu routed_frames=%llu unrouted_frames=%llu "
               "omitted_blocks=%llu chunks=%llu clock_breaks=%llu max_drift_frames=%llu residuals=%llu",
               live_mode == LIVE_ON ? "on" : "unrouted", (unsigned long long)source_frame,
               (unsigned long long)live_voices, (unsigned long long)live_routed, (unsigned long long)live_unrouted,
               (unsigned long long)live_omitted,
            (unsigned long long)live_chunks, (unsigned long long)live_breaks, (unsigned long long)live_drift_max,
            (unsigned long long)live_residuals);
}

// Every 10 s of mixer frames (44.1 kHz) into events.log / the diag ring; guarded runs end by kill.
static void live_tick(void) {
    if (live_mode == LIVE_OFF || source_frame < live_next_report) return;
    live_next_report = source_frame + 441000;
    live_report();
}

// First refill: the switch is read once, before any race voice exists.
static void g4_live_init(void) {
    const char *mode = getenv("NFS_G4_OBJECTS");
#ifdef NFS_JOC_LIVE
    atmos.enabled = joc_live_requested();
    if (atmos.enabled) mode = "on";
#endif
    if (!mode || !*mode || !strcmp(mode, "off") || !strcmp(mode, "0")) return;
    live_mode = !strcmp(mode, "unrouted") ? LIVE_UNROUTED : LIVE_ON;
    g4_capture_active = 1;
    if (refill == f_0082049E_orig) refill = g4_0082049E;
    atexit(live_report);
}

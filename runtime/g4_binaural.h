// Measured HRIR renderer for the offline capture replay. The game bearings
// and mesh use x-forward, y-right, z-up. FIRs and delays run at 48 kHz.
#include "g4_hrir.h"

typedef struct {
    Identity id;
    uint64_t next, dry_next;
    bool active;
    double bearing, elevation, distance, lateral;
    uint64_t tap_frame;
    unsigned air_frames;
    double air_fraction;
    unsigned face, fade;
    HeadFilter from, target;
    double delay[2];
    float capture[RESAMPLE_TAPS * 2];
    float mono[DELAY_HISTORY * 2];
    float ears[2][HEAD_HISTORY * 2];
} BinauralVoice;
typedef struct {
    HrirMesh mesh;
    uint64_t start, frames, warmup, clock_shift, wave_start;
    double sweep;
    unsigned output_frames;
    float *output, *early_output;
    float resample[RESAMPLE_PHASES][RESAMPLE_TAPS];
    float fractional[DELAY_PHASES + 1][DELAY_TAPS];
    BinauralVoice voices[SLOTS];
    BinauralVoice (*early)[2];
} Binaural;

static void binaural_init(Binaural *mix, const char *path, uint64_t start, uint64_t frames) {
    require(start + frames <= INT64_MAX / RESAMPLE_PHASES, "binaural extent exceeds sample clock");
    mix->mesh = hrir_load(path);
    require(mix->mesh.face_count, "could not load 48 kHz G4HRIR01 subset");
    mix->start = start;
    mix->frames = frames;
    mix->warmup = start > HEAD_TAIL ? start - HEAD_TAIL : 0;
    // Choose a 147-frame epoch so the 48 kHz resampler starts exactly at the export cut.
    mix->clock_shift = (147 - start % 147) % 147;
    mix->wave_start = (start + mix->clock_shift) / 147 * RESAMPLE_PHASES;
    head_resample_table(mix->resample);
    head_fractional_table(mix->fractional);
}

static void near_field(HeadFilter *filter, double right, double distance) {
    double energy[2] = {0}, gain[2];
    for (unsigned ear = 0; ear < 2; ++ear)
        for (unsigned tap = 0; tap < HRIR_TAPS; ++tap)
            energy[ear] += (double)filter->fir[ear][tap] * filter->fir[ear][tap];
    head_near_gains(energy, right, distance, gain);
    for (unsigned ear = 0; ear < 2; ++ear)
        for (unsigned tap = 0; tap < HRIR_TAPS; ++tap)
            filter->fir[ear][tap] *= (float)gain[ear];
}

static void binaural_target(Binaural *mix, BinauralVoice *voice, double bearing, double elevation,
                            double distance, double lateral, bool fresh) {
    if (!fresh && bearing == voice->bearing && elevation == voice->elevation &&
        distance == voice->distance && lateral == voice->lateral) return;
    const double radians = 0.01745329251994329577;
    double horizontal = cos(elevation);
    double direction[] = {horizontal * cos(bearing * radians), horizontal * sin(bearing * radians), sin(elevation)};
    if (!fresh) {
        // If a ramp arrives mid-fade, use the current audible filter as the new starting point.
        float weight = (float)voice->fade / HEAD_FADE;
        for (unsigned ear = 0; ear < 2; ++ear) {
            voice->from.delay[ear] = voice->delay[ear];
            for (unsigned tap = 0; tap < HRIR_TAPS; ++tap)
                voice->from.fir[ear][tap] += weight * (voice->target.fir[ear][tap] - voice->from.fir[ear][tap]);
        }
    }
    require(head_filter(&mix->mesh, direction, &voice->face, &voice->target), "bearing outside HRIR mesh");
    if (distance > 0 && distance < 1.2) near_field(&voice->target, lateral * direction[1], distance);
    if (fresh) {
        voice->from = voice->target;
        memcpy(voice->delay, voice->target.delay, sizeof voice->delay);
    }
    voice->fade = fresh ? HEAD_FADE : 0;
    voice->bearing = bearing;
    voice->elevation = elevation;
    voice->distance = distance;
    voice->lateral = lateral;
}

static void binaural_emit(Binaural *mix, BinauralVoice *voice, uint64_t frame, float sample) {
    unsigned mono = (unsigned)(frame % DELAY_HISTORY);
    voice->mono[mono] = voice->mono[mono + DELAY_HISTORY] = sample;
    bool fading = voice->fade < HEAD_FADE;
    if (fading) ++voice->fade;
    float weight = (float)voice->fade / HEAD_FADE;
    uint64_t arrival = frame + voice->air_frames;
    float *mix_output = voice->air_frames ? mix->early_output : mix->output;
    for (unsigned ear = 0; ear < 2; ++ear) {
        double delay = voice->target.delay[ear];
        if (fading) delay = voice->from.delay[ear] + weight * (delay - voice->from.delay[ear]);
        voice->delay[ear] = delay;
        delay += voice->air_fraction;
        unsigned whole = (unsigned)delay;
        double fractional = (delay - whole) * DELAY_PHASES;
        unsigned phase = (unsigned)fractional;
        unsigned read = (mono + DELAY_HISTORY - whole + DELAY_TAPS / 2 - 1) % DELAY_HISTORY;
        const float *input = voice->mono + DELAY_HISTORY + read;
        float s = head_dot(input, mix->fractional[phase], DELAY_TAPS);
        if (fractional != phase)
            s += (float)(fractional - phase) * (head_dot(input, mix->fractional[phase + 1], DELAY_TAPS) - s);

        unsigned index = (unsigned)(frame % HEAD_HISTORY);
        float *history = voice->ears[ear] + index + HEAD_HISTORY;
        *history = history[-HEAD_HISTORY] = s;
        if (arrival < mix->wave_start || arrival - mix->wave_start >= mix->output_frames) continue;
        float output = head_dot(history, voice->target.fir[ear], HRIR_TAPS);
        if (fading) {
            float old = head_dot(history, voice->from.fir[ear], HRIR_TAPS);
            output = old + weight * (output - old);
        }
        mix_output[2 * (arrival - mix->wave_start) + ear] += output;
    }
}

static void binaural_capture(Binaural *mix, BinauralVoice *voice, uint64_t frame, float sample) {
    unsigned index = (unsigned)(frame % RESAMPLE_TAPS);
    voice->capture[index] = voice->capture[index + RESAMPLE_TAPS] = sample;
    const float *input = voice->capture + index + RESAMPLE_TAPS;
    uint64_t tick = (frame + mix->clock_shift) * RESAMPLE_PHASES;
    uint64_t first = (tick + 146) / 147;
    uint64_t end = (tick + RESAMPLE_PHASES + 146) / 147;
    for (uint64_t i = first; i < end; ++i) {
        unsigned phase = (unsigned)(i * 147 - tick);
        binaural_emit(mix, voice, i, head_dot(input, mix->resample[phase], RESAMPLE_TAPS));
    }
    voice->next = frame + 1;
}

static void binaural_tail(Binaural *mix, BinauralVoice *voice, uint64_t end) {
    uint64_t tail = voice->dry_next + HEAD_TAIL;
    if (end > tail) end = tail;
    while (voice->next < end) binaural_capture(mix, voice, voice->next, 0);
    if (end == tail) voice->active = false;
}

static bool binaural_begin(Binaural *mix, BinauralVoice *voice, Identity id, uint64_t frame,
                           uint64_t tap_frame) {
    bool fresh = !voice->active || voice->dry_next != frame || !same_voice(voice->id, id) ||
                 voice->tap_frame != tap_frame;
    if (fresh) {
        if (voice->active) binaural_tail(mix, voice, voice->dry_next + HEAD_TAIL);
        memset(voice, 0, sizeof *voice);
        voice->id = id;
        voice->tap_frame = tap_frame;
        voice->active = true;
    }
    return fresh;
}

static double binaural_yaw(const Binaural *mix, uint64_t frame, double air_delay) {
    double progress = ((double)frame - mix->start + air_delay) / mix->frames;
    return mix->sweep * fmax(-1, fmin(1, (progress - .5) / .375));
}

static BinauralVoice *binaural_voice(Binaural *mix, const Trace *trace, unsigned offset, Vector near) {
    BinauralVoice *voice = &mix->voices[trace->slot];
    uint64_t frame = trace->frame + offset;
    bool fresh = binaural_begin(mix, voice, identity(trace), frame, 0);
    if (fresh || !offset) {
        double bearing = trace->azimuth * (360.0 / 65536) - binaural_yaw(mix, frame, 0);
        double distance = sqrt(dot(near, near));
        double lateral = distance ? hypot(near.x, near.y) / distance : 0;
        binaural_target(mix, voice, bearing, 0, distance, lateral, fresh);
    }
    return voice;
}

static BinauralVoice *binaural_reflection(Binaural *mix, const Trace *trace, uint64_t frame,
                                        unsigned lane, uint64_t tap_frame, double air_delay,
                                        double bearing, double elevation) {
    BinauralVoice *voice = &mix->early[trace->slot][lane];
    bool fresh = binaural_begin(mix, voice, identity(trace), frame, tap_frame);
    if (fresh) {
        double wave_delay = air_delay * (WAVE_RATE / (double)CAPTURE_RATE);
        voice->air_frames = (unsigned)wave_delay;
        voice->air_fraction = wave_delay - voice->air_frames;
    }
    binaural_target(mix, voice, bearing - binaural_yaw(mix, trace->frame, air_delay), elevation, 0, 0, fresh);
    return voice;
}

static void binaural_cut(Binaural *mix, uint64_t frame) {
    memset(mix->early, 0, SLOTS * sizeof *mix->early);
    if (frame <= mix->start) frame = mix->start;
    uint64_t first = ((frame - mix->start) * RESAMPLE_PHASES + 146) / 147;
    if (first < mix->output_frames) {
        // Only already rendered air delays and filter tails can cross the cut.
        unsigned queued = ((WET_RING + HEAD_TAIL) * RESAMPLE_PHASES + 146) / 147;
        if (queued > mix->output_frames - first) queued = mix->output_frames - first;
        memset(mix->early_output + 2 * first, 0, queued * 2 * sizeof(float));
    }
}

static void binaural_sample(Binaural *mix, BinauralVoice *voice, uint64_t frame, double sample) {
    binaural_capture(mix, voice, frame, (float)(sample / 32768));
    voice->dry_next = frame + 1;
}

static double loro(const float *pcm, unsigned ear) {
    // Center and surrounds at -3 dB. LFE is omitted from the stereo fold-down.
    return pcm[ear] + 0.7071067811865476 * (pcm[FC] + pcm[BL + ear]);
}

static void binaural_stereo(Binaural *mix, uint64_t frame, unsigned count,
                            const float *bed, float *stereo) {
    for (unsigned slot = 0; slot < SLOTS; ++slot) {
        BinauralVoice *voice = &mix->voices[slot];
        if (voice->active) binaural_tail(mix, voice, frame + count);
        if (mix->early_output)
            for (unsigned i = 0; i < 2; ++i) {
                voice = &mix->early[slot][i];
                if (voice->active) binaural_tail(mix, voice, frame + count);
            }
    }
    for (unsigned i = 0; i < count; ++i, bed += NATIVE)
        for (unsigned ear = 0; ear < 2; ++ear) *stereo++ = (float)loro(bed, ear);
}

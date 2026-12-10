// Camera-relative part of the measured renderer. All render storage is owned by
// the mixer. The two SRCs are causal, and no audio is held for a future refill.
#ifndef G4_HEADPHONES_H
#define G4_HEADPHONES_H
#include <vecLib/vDSP.h>
#include "g4_hrir.h"
#include "g4_acoustics.h"
#include "g4_headtrack.h"

enum {
    HEAD_OBJECTS = 12, HEAD_SLOTS = 256, HEAD_CHUNK = 256, HEAD_QUANTUM = 128,
    HEAD_PREFIX = 32, HEAD_FFT_LOG2 = 9, HEAD_FFT = 1 << HEAD_FFT_LOG2,
    HEAD_BINS = 720, HEAD_UP = 160, HEAD_DOWN = 147,
    HEAD_ROOM_AZIMUTHS = 144, HEAD_ROOM_ELEVATIONS = 37,
};
_Static_assert(HEAD_FFT - HEAD_QUANTUM >= HRIR_TAPS + DELAY_HISTORY, "overlap for delayed HRIR");

typedef struct {
    float real[HEAD_FFT / 2], imag[HEAD_FFT / 2];
} HeadSpectrum;

typedef struct {
    float prefix[2][HEAD_PREFIX];
    HeadSpectrum tail[2];
} HeadKernel;

typedef struct {
    HeadKernel kernel;
    double energy[2];
} HeadEntry;

typedef struct {
    uint32_t generation;
    uint16_t bearing;
    unsigned priority;
    Vector position;
    bool player, ea_barrier, contact;
    float distance, lateral;
    float mono[HEAD_CHUNK], fold[2][HEAD_CHUNK];
    float power;
} HeadStem;

typedef struct {
    unsigned slot, bearing, fade, mix, quiet;
    uint32_t generation;
    float distance, lateral;
    bool wanted;
    HeadKernel from, to;
    float history[HEAD_FFT], src[RESAMPLE_TAPS - 1];
} HeadLane;

typedef struct HeadRoom HeadRoom;

typedef struct {
    FFTSetup fft;
    HeadEntry *entries, *directions;
    HeadRoom *room;
    float up[HEAD_UP][RESAMPLE_TAPS], down[HEAD_UP][RESAMPLE_TAPS];
    float fractional[DELAY_PHASES + 1][DELAY_TAPS];
    HeadLane lanes[HEAD_OBJECTS];
    HeadStem stems[HEAD_SLOTS];
    unsigned slots[HEAD_SLOTS], count;
    float bed_src[2][RESAMPLE_TAPS - 1], return_src[2][RESAMPLE_TAPS];
    uint64_t source_next, output_next, drift, switches;
    unsigned most_objects;
    HeadTracking *tracking;
} Headphones;

static void head_fft(FFTSetup setup, const float *signal, HeadSpectrum *spectrum) {
    DSPSplitComplex z = {spectrum->real, spectrum->imag};
    vDSP_ctoz((const DSPComplex *)signal, 2, &z, 1, HEAD_FFT / 2);
    vDSP_fft_zrip(setup, &z, 1, HEAD_FFT_LOG2, FFT_FORWARD);
}

static bool head_prepare_entry(FFTSetup fft, const HrirMesh *mesh, unsigned *face, double bearing, double elevation,
                               const float fractional[][DELAY_TAPS], HeadEntry *entry) {
    HeadFilter aligned;
    double direction[] = {cos(elevation) * cos(bearing), cos(elevation) * sin(bearing), sin(elevation)};
    if (!head_filter(mesh, direction, face, &aligned)) return false;
    for (unsigned ear = 0; ear < 2; ++ear) {
        float impulse[HEAD_FFT] = {0};
        unsigned whole = (unsigned)aligned.delay[ear];
        double phase = (aligned.delay[ear] - whole) * DELAY_PHASES;
        unsigned lo = (unsigned)phase;
        for (unsigned tap = 0; tap < HRIR_TAPS; ++tap) {
            float ir = aligned.fir[ear][tap];
            entry->energy[ear] += (double)ir * ir;
            for (unsigned j = 0; j < DELAY_TAPS; ++j) {
                float a = fractional[lo][j], b = fractional[lo + 1][j];
                unsigned offset = tap + whole + j - (DELAY_TAPS / 2 - 1);
                impulse[offset] += ir * (a + (float)(phase - lo) * (b - a));
            }
        }
        memcpy(entry->kernel.prefix[ear], impulse, HEAD_PREFIX * sizeof(float));
        memset(impulse, 0, HEAD_PREFIX * sizeof(float));
        HeadSpectrum *tail = &entry->kernel.tail[ear];
        head_fft(fft, impulse, tail);
        // The real forward FFT stores twice the mathematical spectrum.
        const float half = .5f;
        vDSP_vsmul(tail->real, 1, &half, tail->real, 1, HEAD_FFT / 2);
        vDSP_vsmul(tail->imag, 1, &half, tail->imag, 1, HEAD_FFT / 2);
    }
    return true;
}

static bool head_prepare_directions(Headphones *mix, const HrirMesh *mesh, unsigned face) {
    HeadEntry *entries = calloc(HEAD_ROOM_AZIMUTHS * HEAD_ROOM_ELEVATIONS, sizeof *entries);
    if (!entries) return false;
    const double circle = 6.2831853071795864769;
    for (unsigned el = 0; el < HEAD_ROOM_ELEVATIONS; ++el) {
        double elevation = (el / (double)(HEAD_ROOM_ELEVATIONS - 1) - .5) * (circle / 2);
        for (unsigned az = 0; az < HEAD_ROOM_AZIMUTHS; ++az)
            if (!head_prepare_entry(mix->fft, mesh, &face, az * (circle / HEAD_ROOM_AZIMUTHS), elevation,
                                    mix->fractional, &entries[el * HEAD_ROOM_AZIMUTHS + az])) {
                free(entries);
                return false;
            }
    }
    mix->directions = entries;
    return true;
}

static bool headphones_init(Headphones *mix, const char *path, bool early) {
    HrirMesh mesh = hrir_load(path);
    if (!mesh.face_count) return false;
    mix->entries = calloc(HEAD_BINS, sizeof *mix->entries);
    mix->fft = vDSP_create_fftsetup(HEAD_FFT_LOG2, kFFTRadix2);
    bool valid = mix->entries && mix->fft;
    head_fractional_table(mix->fractional);
    const double circle = 6.2831853071795864769;
    unsigned face = 0;
    for (unsigned bin = 0; valid && bin < HEAD_BINS; ++bin)
        valid = head_prepare_entry(mix->fft, &mesh, &face, bin * (circle / HEAD_BINS), 0,
                                   mix->fractional, &mix->entries[bin]);
    if (early && valid) valid = head_prepare_directions(mix, &mesh, face);
    hrir_free(&mesh);
    if (!valid) {
        free(mix->entries);
        if (mix->fft) vDSP_destroy_fftsetup(mix->fft);
        return false;
    }
    head_resample_table(mix->up);
    for (unsigned phase = 0; phase < HEAD_UP; ++phase) {
        float *fir = mix->down[phase];
        double lag = (double)phase / HEAD_UP, sum = 0;
        for (unsigned tap = 0; tap < RESAMPLE_TAPS; ++tap) {
            double x = tap - (RESAMPLE_TAPS / 2 - 1.) + lag;
            sum += (fir[tap] = (float)(head_sinc(x * HEAD_DOWN / HEAD_UP) *
                                       head_sinc(x / (RESAMPLE_TAPS / 2.))));
        }
        for (unsigned tap = 0; tap < RESAMPLE_TAPS; ++tap) fir[tap] /= (float)sum;
    }
    return true;
}

static bool headphones_track(Headphones *mix, const char *path, HeadTracking *tracking) {
    if (!mix->directions) {
        HrirMesh mesh = hrir_load(path);
        bool valid = mesh.face_count && head_prepare_directions(mix, &mesh, 0);
        hrir_free(&mesh);
        if (!valid) return false;
    }
    mix->tracking = tracking;
    return true;
}

static void head_lerp(const float *a, const float *b, float weight, float *out, unsigned count) {
    vDSP_vintb(a, 1, b, 1, &weight, out, 1, count);
}

static void head_kernel_lerp(const HeadKernel *a, const HeadKernel *b, float weight, HeadKernel *out) {
    for (unsigned ear = 0; ear < 2; ++ear) {
        head_lerp(a->prefix[ear], b->prefix[ear], weight, out->prefix[ear], HEAD_PREFIX);
        head_lerp(a->tail[ear].real, b->tail[ear].real, weight, out->tail[ear].real, HEAD_FFT / 2);
        head_lerp(a->tail[ear].imag, b->tail[ear].imag, weight, out->tail[ear].imag, HEAD_FFT / 2);
    }
}

static void head_filter_pair(const HeadEntry *a, const HeadEntry *b, float weight, HeadKernel *out,
                             double energy[2]) {
    head_kernel_lerp(&a->kernel, &b->kernel, weight, out);
    if (energy)
        for (unsigned ear = 0; ear < 2; ++ear)
            energy[ear] = a->energy[ear] + weight * (b->energy[ear] - a->energy[ear]);
}

static void head_horizontal_filter(const Headphones *mix, unsigned bearing, HeadKernel *out, double energy[2]) {
    unsigned index = bearing * HEAD_BINS;
    const HeadEntry *a = &mix->entries[index >> 16];
    const HeadEntry *b = &mix->entries[((index >> 16) + 1) % HEAD_BINS];
    head_filter_pair(a, b, (index & 65535) * (1.f / 65536), out, energy);
}

static void head_grid_row(const Headphones *mix, unsigned row, double az, HeadKernel *out, double energy[2]) {
    unsigned low = (unsigned)az % HEAD_ROOM_AZIMUTHS, high = (low + 1) % HEAD_ROOM_AZIMUTHS;
    const HeadEntry *entries = mix->directions + row * HEAD_ROOM_AZIMUTHS;
    head_filter_pair(&entries[low], &entries[high], (float)(az - floor(az)), out, energy);
}

static void head_grid_filter(const Headphones *mix, double bearing, double elevation, bool detailed_horizon,
                             HeadKernel *out, double energy[2]) {
    double az = (bearing - 360 * floor(bearing / 360)) * (HEAD_ROOM_AZIMUTHS / 360.0);
    double el = fmin(1, fmax(0, elevation / 3.141592653589793 + .5)) * (HEAD_ROOM_ELEVATIONS - 1);
    unsigned low = (unsigned)el, high = low < HEAD_ROOM_ELEVATIONS - 1 ? low + 1 : low;
    unsigned horizon = (HEAD_ROOM_ELEVATIONS - 1) / 2;
    HeadKernel a, b;
    double ea[2], eb[2];
    if (detailed_horizon && low == horizon)
        head_horizontal_filter(mix, (uint16_t)lround(bearing * (65536.0 / 360)), &a, ea);
    else head_grid_row(mix, low, az, &a, energy ? ea : NULL);
    if (detailed_horizon && high == horizon)
        head_horizontal_filter(mix, (uint16_t)lround(bearing * (65536.0 / 360)), &b, eb);
    else head_grid_row(mix, high, az, &b, energy ? eb : NULL);
    float weight = (float)(el - low);
    head_kernel_lerp(&a, &b, weight, out);
    if (energy)
        for (unsigned ear = 0; ear < 2; ++ear) energy[ear] = ea[ear] + weight * (eb[ear] - ea[ear]);
}

static void head_direction(Headphones *mix, HeadLane *lane, unsigned bearing, float distance, float lateral,
                           bool fresh, bool turned) {
    if (!fresh && !turned && lane->bearing == bearing && lane->distance == distance && lane->lateral == lateral) return;
    if (!fresh) head_kernel_lerp(&lane->from, &lane->to, (float)lane->fade / HEAD_FADE, &lane->from);
    double azimuth = bearing * (360.0 / 65536), elevation = 0, right = 0;
    unsigned rotated_bearing = bearing;
    if (head_tracking_rotated(mix->tracking)) {
        head_tracking_angles(mix->tracking, &azimuth, &elevation, &right);
        rotated_bearing = (uint16_t)lround(azimuth * (65536.0 / 360));
    } else if (distance > 0) right = sin(bearing * (6.2831853071795864769 / 65536));
    double energy[2], gains[2];
    if (elevation)
        head_grid_filter(mix, azimuth, elevation, true, &lane->to, distance > 0 ? energy : NULL);
    else head_horizontal_filter(mix, rotated_bearing, &lane->to, distance > 0 ? energy : NULL);
    if (distance > 0) {
        head_near_gains(energy, lateral * right, distance, gains);
        for (unsigned ear = 0; ear < 2; ++ear) {
            const float gain = (float)gains[ear];
            vDSP_vsmul(lane->to.prefix[ear], 1, &gain, lane->to.prefix[ear], 1, HEAD_PREFIX);
            vDSP_vsmul(lane->to.tail[ear].real, 1, &gain, lane->to.tail[ear].real, 1, HEAD_FFT / 2);
            vDSP_vsmul(lane->to.tail[ear].imag, 1, &gain, lane->to.tail[ear].imag, 1, HEAD_FFT / 2);
        }
    }
    if (fresh) lane->from = lane->to;
    lane->bearing = bearing;
    lane->distance = distance;
    lane->lateral = lateral;
    lane->fade = fresh ? HEAD_FADE : 0;
}

static void head_convolve(Headphones *mix, const float *history, const HeadSpectrum *signal,
                          const HeadKernel *kernel, unsigned ear, float *out, unsigned count) {
    // Uniform-size overlap-save for the tail, and the first 32 taps directly.
    // Only the received samples participate and only the valid suffix is read.
    HeadSpectrum product;
    DSPSplitComplex in = {(float *)signal->real, (float *)signal->imag};
    DSPSplitComplex filter = {(float *)kernel->tail[ear].real, (float *)kernel->tail[ear].imag};
    DSPSplitComplex z = {product.real, product.imag};
    vDSP_zvmul(&in, 1, &filter, 1, &z, 1, HEAD_FFT / 2, 1);
    z.realp[0] = in.realp[0] * filter.realp[0];
    z.imagp[0] = in.imagp[0] * filter.imagp[0];
    vDSP_fft_zrip(mix->fft, &z, 1, HEAD_FFT_LOG2, FFT_INVERSE);
    vDSP_conv(history + HEAD_FFT - count - HEAD_PREFIX + 1, 1,
              kernel->prefix[ear] + HEAD_PREFIX - 1, -1, out, 1, count, HEAD_PREFIX);
    const float scale = .5f / HEAD_FFT;
    unsigned offset = HEAD_FFT - count, odd = offset & 1;
    if (count > odd)
        vDSP_vsma(z.realp + (offset + 1) / 2, 1, &scale, out + odd, 2, out + odd, 2, (count + 1 - odd) / 2);
    if (count > !odd)
        vDSP_vsma(z.imagp + offset / 2, 1, &scale, out + !odd, 2, out + !odd, 2, (count + odd) / 2);
}

static void head_filter_fade(float *out, const float *old, unsigned progress, unsigned count) {
    unsigned fade = HEAD_FADE - progress;
    if (fade > count) fade = count;
    for (unsigned i = 0; i < fade; ++i) {
        float t = (progress + i + 1) * (1.f / HEAD_FADE);
        out[i] = old[i] + t * (out[i] - old[i]);
    }
}

static uint64_t head_output_index(uint64_t source) {
    return (source * HEAD_UP + HEAD_DOWN - 1) / HEAD_DOWN;
}

typedef struct { unsigned index, phase; } HeadPoint;

static void head_src(float *out, unsigned count, const HeadPoint *points, const float *input,
                     unsigned frames, float *history, const float table[][RESAMPLE_TAPS]) {
    float data[HEAD_QUANTUM + RESAMPLE_TAPS - 1];
    memcpy(data, history, (RESAMPLE_TAPS - 1) * sizeof(float));
    if (input) memcpy(data + RESAMPLE_TAPS - 1, input, frames * sizeof(float));
    else memset(data + RESAMPLE_TAPS - 1, 0, frames * sizeof(float));
    memcpy(history, data + frames, (RESAMPLE_TAPS - 1) * sizeof(float));
    for (unsigned i = 0; i < count; ++i)
        out[i] = head_dot(data + points[i].index + RESAMPLE_TAPS - 1, table[points[i].phase], RESAMPLE_TAPS);
}

static HeadStem *head_stem(Headphones *mix, unsigned slot, uint32_t generation) {
    HeadStem *stem = &mix->stems[slot];
    if (!stem->generation) {
        mix->slots[mix->count++] = slot;
        memset(stem, 0, sizeof *stem);
    }
    stem->generation = generation;
    return stem;
}

static float head_score(const HeadStem *stem, bool incumbent) {
    // Snd steals the lowest priority first (+0x2A on its root record).
    // A high priority can break close gain ties, while silent stems never take a lane.
    float priority = 1 + (float)stem->priority / 100;
    return stem->power * priority * (incumbent ? 1.25f : 1.f);
}

static void head_rank(Headphones *mix) {
    bool incumbent[HEAD_SLOTS] = {0}, wanted[HEAD_SLOTS] = {0};
    for (unsigned i = 0; i < HEAD_OBJECTS; ++i) {
        HeadLane *lane = &mix->lanes[i];
        if (lane->generation && lane->generation == mix->stems[lane->slot].generation)
            incumbent[lane->slot] = true;
    }
    unsigned top[HEAD_OBJECTS], used = 0;
    float scores[HEAD_OBJECTS];
    for (unsigned i = 0; i < mix->count; ++i) {
        unsigned slot = mix->slots[i];
        float score = head_score(&mix->stems[slot], incumbent[slot]);
        if (!(score > 0)) continue;
        unsigned pos = used;
        while (pos && score > scores[pos - 1]) --pos;
        if (pos == HEAD_OBJECTS) continue;
        if (used < HEAD_OBJECTS) ++used;
        for (unsigned j = used - 1; j > pos; --j) {
            scores[j] = scores[j - 1];
            top[j] = top[j - 1];
        }
        scores[pos] = score;
        top[pos] = slot;
    }
    for (unsigned i = 0; i < used; ++i) wanted[top[i]] = true;

    unsigned tails = HEAD_OBJECTS - used;
    for (unsigned i = 0; i < HEAD_OBJECTS; ++i) {
        HeadLane *lane = &mix->lanes[i];
        if (!lane->generation) continue;
        lane->wanted = wanted[lane->slot] && incumbent[lane->slot];
        if (lane->wanted) {
            const HeadStem *stem = &mix->stems[lane->slot];
            head_direction(mix, lane, stem->bearing, stem->distance, stem->lateral, false, false);
        } else if (tails && !mix->stems[lane->slot].power && lane->quiet < HEAD_FFT && lane->mix) {
            --tails;
            lane->wanted = true;
        } else if (!lane->mix) {
            lane->generation = 0;
        }
    }
    // Reserve newly vacant lanes at the next refill, after the outgoing
    // object has completed its fade. Every sample uses at most twelve lanes.
    for (unsigned j = 0, free = 0; j < used; ++j) {
        unsigned slot = top[j];
        if (incumbent[slot]) continue;
        while (free < HEAD_OBJECTS && mix->lanes[free].generation) ++free;
        if (free == HEAD_OBJECTS) break;
        HeadLane *lane = &mix->lanes[free];
        const HeadStem *stem = &mix->stems[slot];
        *lane = (HeadLane){.slot = slot, .generation = stem->generation, .wanted = true};
        head_direction(mix, lane, stem->bearing, stem->distance, stem->lateral, true, false);
        ++mix->switches;
    }
}

static float head_weight(const HeadLane *lane, unsigned elapsed) {
    unsigned progress = lane->mix;
    if (lane->wanted) {
        progress += elapsed;
        if (progress > HEAD_FADE) progress = HEAD_FADE;
    } else {
        progress -= elapsed < progress ? elapsed : progress;
    }
#ifdef G4_HEAD_NO_OVERFLOW_FADE
    return lane->wanted;
#else
    float t = progress * (1.f / HEAD_FADE);
    return t * t * (3 - 2 * t);
#endif
}

#include "g4_headphone_room.h"

static void head_quantum(Headphones *mix, uint64_t frame, unsigned offset, unsigned frames,
                         float bed[2][HEAD_QUANTUM], float headphones[2][HEAD_QUANTUM],
                         float native[2][HEAD_CHUNK]) {
    uint64_t start = head_output_index(frame);
    unsigned count = (unsigned)(head_output_index(frame + frames) - start);
    if (mix->output_next != start || mix->source_next != frame) {
        uint64_t drift = mix->output_next > start ? mix->output_next - start : start - mix->output_next;
        if (drift > mix->drift) mix->drift = drift;
        if (!mix->drift) mix->drift = 1;
        memset(mix->lanes, 0, sizeof mix->lanes);
        memset(mix->bed_src, 0, sizeof mix->bed_src);
        memset(mix->return_src, 0, sizeof mix->return_src);
        head_room_clear(mix->room);
    }
    HeadPoint up[HEAD_QUANTUM], down[HEAD_QUANTUM];
    for (unsigned i = 0; i < count; ++i) {
        unsigned tick = (unsigned)((start + i) * HEAD_DOWN - frame * HEAD_UP);
        up[i] = (HeadPoint){tick / HEAD_UP, tick % HEAD_UP};
    }
    for (unsigned i = 0; i < frames; ++i) {
        uint64_t tick = (frame + i) * HEAD_UP;
        uint64_t index = tick / HEAD_DOWN;
        // At a refill boundary floor(t) can be in the previous quantum.
        down[i] = (HeadPoint){(unsigned)(index + 1 - start), (unsigned)(tick % HEAD_DOWN) * HEAD_UP / HEAD_DOWN};
    }
    memset(headphones, 0, 2 * HEAD_QUANTUM * sizeof(float));
    bool turned = mix->tracking && head_tracking_advance(mix->tracking, count);
    unsigned active = 0;
    for (unsigned j = 0; j < HEAD_OBJECTS; ++j) {
        HeadLane *lane = &mix->lanes[j];
        if (!lane->generation) continue;
        ++active;
        HeadStem *stem = &mix->stems[lane->slot];
        bool present = stem->generation == lane->generation;
        if (turned) head_direction(mix, lane, lane->bearing, lane->distance, lane->lateral, !lane->mix, true);
        memmove(lane->history, lane->history + count, (HEAD_FFT - count) * sizeof(float));
        const float *mono = present ? stem->mono + offset : NULL;
        float shadowed[HEAD_QUANTUM];
        if (mix->room)
            mono = head_room_voice(mix, j, lane, mono, start, count, frames, up, down, shadowed);
        head_src(lane->history + HEAD_FFT - count, count, up, mono, frames, lane->src, mix->up);
        HeadSpectrum signal;
        head_fft(mix->fft, lane->history, &signal);
        for (unsigned ear = 0; ear < 2; ++ear) {
            float signal_new[HEAD_QUANTUM], signal_old[HEAD_QUANTUM];
            head_convolve(mix, lane->history, &signal, &lane->to, ear, signal_new, count);
            if (lane->fade < HEAD_FADE) {
                head_convolve(mix, lane->history, &signal, &lane->from, ear, signal_old, count);
                head_filter_fade(signal_new, signal_old, lane->fade, count);
            }
            for (unsigned i = 0; i < count; ++i)
                headphones[ear][i] += signal_new[i] * head_weight(lane, i + 1);
            if (present)
                for (unsigned i = 0; i < frames; ++i)
                    bed[ear][i] -= stem->fold[ear][offset + i] * head_weight(lane, down[i].index);
        }
        lane->fade = lane->fade + count < HEAD_FADE ? lane->fade + count : HEAD_FADE;
        lane->quiet = present && stem->power ? 0 : lane->quiet + count;
        if (lane->quiet >= HEAD_FFT) lane->generation = lane->mix = 0;
        else if (lane->wanted) lane->mix = lane->mix + count < HEAD_FADE ? lane->mix + count : HEAD_FADE;
        else if (lane->mix > count) lane->mix -= count;
        else lane->generation = lane->mix = 0;
    }
    if (mix->room) head_room_output(mix->room, start, count, headphones);
    if (active > mix->most_objects) mix->most_objects = active;
    for (unsigned ear = 0; ear < 2; ++ear) {
        float folded[HEAD_QUANTUM];
        head_src(folded, count, up, bed[ear], frames, mix->bed_src[ear], mix->up);
        vDSP_vadd(folded, 1, headphones[ear], 1, headphones[ear], 1, count);
        float past[HEAD_QUANTUM + RESAMPLE_TAPS];
        memcpy(past, mix->return_src[ear], RESAMPLE_TAPS * sizeof(float));
        memcpy(past + RESAMPLE_TAPS, headphones[ear], count * sizeof(float));
        for (unsigned i = 0; i < frames; ++i)
            native[ear][offset + i] = head_dot(past + RESAMPLE_TAPS - 1 + down[i].index,
                                              mix->down[down[i].phase], RESAMPLE_TAPS);
        memcpy(mix->return_src[ear], past + count, RESAMPLE_TAPS * sizeof(float));
    }
    mix->source_next = frame + frames;
    mix->output_next = start + count;
}

static void head_clear_stems(Headphones *mix) {
    for (unsigned i = 0; i < mix->count; ++i) {
        HeadStem *stem = &mix->stems[mix->slots[i]];
        stem->generation = 0;
        stem->power = 0;
    }
    mix->count = 0;
}
#endif

// Offline G4NULL01 renderer. Input frames and gain ramps use the capture clock.
// Build against the bundled libswresample and libavutil with -ffp-contract=off.
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <libavutil/mathematics.h>
#include <libswresample/swresample.h>

enum { OPEN = 1, CLOSE, DRY, RAMP, DUE, PCM_WRITE, TRACE_ERROR, MIX_START, WET_FLAT, WET_RAMP, MIX_PCM,
       VOICE_SPATIAL, BIND_ERROR };
enum { CHUNK = 256, NATIVE = 6, CHANNELS = 8, SLOTS = 256, EA_RAMP = 16 };
enum { CAPTURE_RATE = 44100, WAVE_RATE = 48000 };
enum { FL, FR, FC, LFE, BL, BR, SL, SR };
static const unsigned wave_to_ea[NATIVE] = {4, 1, 0, 5, 3, 2};

typedef struct { double bearing; unsigned channel; } Speaker;
typedef struct { unsigned channels, size, mask; Speaker speakers[7]; } Layout;
static const Layout surround51 = {6, 5, 0x003f, {{0, FC}, {30, FR}, {110, BR}, {250, BL}, {330, FL}}};
static const Layout surround71 = {8, 7, 0x063f, {{0, FC}, {30, FR}, {90, SR}, {150, BR}, {210, BL}, {270, SL}, {330, FL}}};
static const Layout stereo = {.channels = 2, .mask = 0x0003};
static const double wave_ceiling = 0.891250938;

static void require(bool valid, const char *message) {
    if (!valid) {
        fprintf(stderr, "g4_dry: %s\n", message);
        exit(1);
    }
}

#include "g4_acoustics.h"

typedef struct {
    uint64_t frame;
    uint32_t kind, handle, generation, emitter, instance, player, slot, family, codec, azimuth, frames, bytes;
    uint32_t kernel, stages[5];
    float xyz[3], listener[3], from[NATIVE], to[NATIVE], fx_from[4], fx_to[4];
} Trace;
_Static_assert(sizeof(Trace) == 184, "G4NULL01 header layout");

typedef struct { Trace trace; float samples[CHUNK]; } Block;
typedef struct {
    Trace start;
    Block *blocks;
    size_t count, capacity;
    int16_t pcm[CHUNK][NATIVE];
} Mix;
typedef struct { uint32_t handle, generation, family; } Identity;
static bool same_voice(Identity a, Identity b) {
    return a.handle == b.handle && a.generation == b.generation;
}

static Identity identity(const Trace *trace) {
    return (Identity){trace->handle, trace->generation, trace->family};
}

#include "g4_binaural.h"

typedef struct {
    Identity voice;
    uint64_t next;
    uint32_t azimuth;
    unsigned progress;
    double from[CHANNELS], target[CHANNELS];
} Pan;
typedef struct {
    double ea, object;
    uint64_t frames;
    uint32_t slot;
    Identity voice;
} Energy;
typedef struct {
    double delay, gain, pan[CHANNELS], bearing, elevation;
    uint64_t frame;
    unsigned surface, lane;
} Tap;
typedef struct {
    Identity voice;
    uint64_t next_query, next_frame;
    unsigned epoch, transition;
    AcousticPath path;
    AcousticShadow shadow;
    Tap old_tap, tap;
} AcousticVoice;
typedef struct {
    const CollisionMesh *mesh;
    FILE *log;
    AcousticScene scene;
    Vector player;
    uint64_t next_scene, player_frame;
    unsigned epoch, player_zone;
    AcousticVoice voices[SLOTS];
    double wet[WET_RING][CHANNELS];
    uint64_t voice_frames, obstructed_frames, wet_frames, queries;
} Acoustics;
typedef struct ObjectExport ObjectExport;
typedef struct {
    const Layout *layout;
    Pan pan[SLOTS];
    Energy *energy;
    size_t generations;
    uint64_t reference_differences, reference_clipped;
    unsigned reference_max_error;
    Acoustics *acoustics;
    Binaural *binaural;
    ObjectExport *objects;
} Renderer;
typedef struct {
    SwrContext *resampler;
    float *samples;
    int written, frames, capacity;
    const Layout *layout;
} Wave;

static double power(const double *gains, unsigned count) {
    double sum = 0;
    for (unsigned i = 0; i < count; ++i) sum += gains[i] * gains[i];
    return sum;
}

// Solve the adjacent pair's 2D basis with unit speaker vectors, then normalize power.
static void pan_gains(const Layout *layout, double bearing, double gains[CHANNELS]) {
    const double rad = 0.01745329251994329577;
    bearing = fmod(bearing, 360);
    if (bearing < 0) bearing += 360;
    memset(gains, 0, CHANNELS * sizeof *gains);
    unsigned left = 0;
    while (left + 1 < layout->size && layout->speakers[left + 1].bearing <= bearing) ++left;
    unsigned right = (left + 1) % layout->size;
    double a = layout->speakers[left].bearing;
    double b = right ? layout->speakers[right].bearing : 360;
    // The common determinant sin(b-a) cancels during normalization.
    double x = sin((b - bearing) * rad), y = sin((bearing - a) * rad);
    double imp = 1 / sqrt(x * x + y * y);
    gains[layout->speakers[left].channel] = x * imp;
    gains[layout->speakers[right].channel] = y * imp;
}

static double ramp_position(const Pan *pan, unsigned offset) {
    unsigned step = pan->progress + offset;
    return step < CHUNK ? (double)step / CHUNK : 1;
}

static void pan_at(const Pan *pan, unsigned offset, double gains[CHANNELS]) {
    double t = ramp_position(pan, offset);
    for (unsigned ch = 0; ch < CHANNELS; ++ch)
        gains[ch] = pan->from[ch] + (pan->target[ch] - pan->from[ch]) * t;
}

static Pan *start_pan(Renderer *renderer, const Trace *trace, uint64_t frame) {
    Pan *pan = &renderer->pan[trace->slot];
    Identity voice = identity(trace);
    double angle = trace->azimuth * (360.0 / 65536);
    if (pan->next != frame || !same_voice(pan->voice, voice)) {
        *pan = (Pan){.voice = voice, .azimuth = trace->azimuth, .progress = CHUNK};
        pan_gains(renderer->layout, angle, pan->target);
        memcpy(pan->from, pan->target, sizeof pan->from);
    } else if (pan->azimuth != trace->azimuth) {
        double current[CHANNELS];
        pan_at(pan, 0, current);
        memcpy(pan->from, current, sizeof current);
        pan_gains(renderer->layout, angle, pan->target);
        pan->azimuth = trace->azimuth;
        pan->progress = 0;
    }
    return pan;
}

static bool positioned(const Trace *trace) {
    // Use the captured listener-relative bearing for horizontal panning.
    return trace->family && trace->emitter && trace->generation &&
           trace->azimuth < 65536 && isfinite(trace->listener[0]) && isfinite(trace->listener[1]) &&
           isfinite(trace->xyz[0]) && isfinite(trace->xyz[1]) && isfinite(trace->xyz[2]);
}

enum { PLAYER_GINSU = 1, COP_SIREN = 2, PLAYER_SECONDARY = 3, PLAYER_BANK = 4,
       OPPONENT_ENGINE = 5, COP_ENGINE = 6, ROTOR = 8, COLLISION_STITCH = 9, COLLISION_SCRAPE = 10 };

#ifdef JOC_OBJECT_EXPORT
#include "../media/joc/g4_objects.h"
#endif

static void prepare_scene(Renderer *renderer, const Mix *mix) {
    Acoustics *a = renderer->acoustics;
    uint64_t frame = mix->start.frame;
    if (frame < a->next_scene) return;
    a->next_scene = ((frame / ACOUSTIC_PERIOD) + 1) * ACOUSTIC_PERIOD;
    const Trace *pose = NULL;
    for (size_t i = 0; i < mix->count; ++i) {
        const Trace *trace = &mix->blocks[i].trace;
        if ((trace->kind != DRY && trace->kind != RAMP) || !positioned(trace) ||
            !world_position(vector(trace->listener)) || !world_position(vector(trace->xyz))) continue;
        if (!pose) pose = trace;
        if (trace->family == PLAYER_GINSU || trace->family == PLAYER_BANK || trace->family == PLAYER_SECONDARY) {
            a->player = vector(trace->xyz);
            a->player_frame = frame;
            pose = trace;
            break;
        }
    }
    if (!pose) {
        a->scene.valid = false;
        return;
    }
    Vector listener = vector(pose->listener);
    bool have_player = world_position(a->player) && frame - a->player_frame <= CAPTURE_RATE / 5;
    if (update_acoustic_scene(a->mesh, &a->scene, listener, a->player, have_player, &a->player_zone)) {
        ++a->epoch;
        memset(a->wet, 0, sizeof a->wet);
#ifdef JOC_OBJECT_EXPORT
        if (renderer->objects) memset(renderer->objects->wet, 0, sizeof renderer->objects->wet);
#endif
        if (renderer->binaural) binaural_cut(renderer->binaural, frame);
    }
}

static AcousticVoice *acoustic_voice(Renderer *renderer, const Trace *trace, uint64_t frame, bool score) {
    Acoustics *a = renderer->acoustics;
    AcousticVoice *voice = &a->voices[trace->slot];
    Identity id = identity(trace);
    bool fresh = voice->next_frame != frame || voice->epoch != a->epoch || !same_voice(voice->voice, id);
    if (fresh) *voice = (AcousticVoice){.voice = id, .epoch = a->epoch};
    if (frame < voice->next_query) return voice;
    // Stagger subsequent refreshes by slot. The mixer visits the dry block
    // crossing each deadline, regardless of WAV export slice boundaries.
    unsigned phase = trace->slot * 421 % ACOUSTIC_PERIOD;
    unsigned wait = (phase + ACOUSTIC_PERIOD - frame % ACOUSTIC_PERIOD) % ACOUSTIC_PERIOD;
    voice->next_query = frame + (wait ? wait : ACOUSTIC_PERIOD) + (fresh ? ACOUSTIC_PERIOD : 0);

    Vector source = vector(trace->xyz);
    if (trace->family == COLLISION_STITCH || trace->family == COLLISION_SCRAPE) source.z += .45;
    bool ea_barrier = trace->family == OPPONENT_ENGINE || trace->family == COP_ENGINE || trace->family == COP_SIREN;
    AcousticArrival path = acoustic_arrival(a->mesh, &a->scene, &voice->path, source, a->player_zone, ea_barrier, frame);
    Reflection reflection = path.reflection;
    bool source_covered = a->log && a->scene.valid && world_position(source) &&
                          dot(minus(source, a->scene.listener), minus(source, a->scene.listener)) < 125 * 125 &&
                          overhead(a->mesh, source).triangle;
    Tap tap = {.delay = reflection.delay, .gain = reflection.gain, .surface = reflection.surface,
               .frame = frame, .lane = 1 - voice->tap.lane};
    if (tap.gain) {
        Vector arrival = reflection.arrival;
        Vector forward = a->scene.forward;
        double bearing = trace->azimuth * (360.0 / 65536);
        if (dot(forward, forward) > .5 && arrival.x * arrival.x + arrival.y * arrival.y > .0625)
            bearing = atan2(forward.y * arrival.x - forward.x * arrival.y,
                            forward.x * arrival.x + forward.y * arrival.y) * (180.0 / 3.141592653589793);
        if (renderer->binaural)
            reflection_angles(&a->scene, source, arrival, bearing, &tap.bearing, &tap.elevation);
        else {
            tap.bearing = bearing;
            pan_gains(renderer->layout, bearing, tap.pan);
        }
    }
    double wet_before = voice->tap.gain;
    voice->old_tap = voice->tap;
    voice->tap = tap;
    voice->transition = 512;
    if (score) {
        ++a->queries;
        if (a->log && a->scene.valid) {
            Vector p = a->scene.listener;
            double roof = a->scene.covered ? a->scene.roof.distance : 0;
            fprintf(a->log, "%" PRIu64 "\t%u\t%u\t%u\t%u\t%d\t%d\t%d\t%u\t%u\t%d\t%d\t%.4f\t%.4f\t%.4f\t%.4f\t%u\t%.2f\t%.2f\t%.2f\t%.2f\n",
                    frame, trace->emitter, trace->slot, trace->generation, trace->family,
                    a->scene.covered, a->scene.enclosed, source_covered, a->scene.zone, path.zone,
                    path.ea_portal, path.hit, voice->shadow.amount, wet_before, tap.gain, 1000 * tap.delay / CAPTURE_RATE,
                    tap.surface, roof, p.x, p.y, p.z);
        }
    }
    return voice;
}

static void add_tap(Renderer *renderer, const Tap *tap, uint64_t frame, double sample) {
    Acoustics *a = renderer->acoustics;
    unsigned delay = (unsigned)tap->delay;
    double fraction = tap->delay - delay;
    unsigned first = (frame + delay) % WET_RING;
    unsigned second = (first + 1) % WET_RING;
    for (unsigned ch = 0; ch < renderer->layout->channels; ++ch) {
        double wet = sample * tap->gain * tap->pan[ch];
        a->wet[first][ch] += wet * (1 - fraction);
        a->wet[second][ch] += wet * fraction;
    }
#ifdef JOC_OBJECT_EXPORT
    if (renderer->objects) {
        objects_reflection(renderer->objects, tap, first, sample * tap->gain * (1 - fraction));
        objects_reflection(renderer->objects, tap, second, sample * tap->gain * fraction);
    }
#endif
}

static double apply_acoustics(Renderer *renderer, AcousticVoice *voice, uint64_t frame,
                              double dry, bool audible, bool score,
                              BinauralVoice *early, BinauralVoice *old_early) {
    Acoustics *a = renderer->acoustics;
    double mix = 1 - voice->transition / 512.0;
    if (voice->transition) --voice->transition;
    if (renderer->binaural) {
        if (early) binaural_sample(renderer->binaural, early, frame, dry * mix * voice->tap.gain);
        if (old_early && mix < 1)
            binaural_sample(renderer->binaural, old_early, frame, dry * (1 - mix) * voice->old_tap.gain);
    } else {
        if (dry && voice->tap.gain && mix) add_tap(renderer, &voice->tap, frame, dry * mix);
        if (dry && voice->old_tap.gain && mix < 1) add_tap(renderer, &voice->old_tap, frame, dry * (1 - mix));
    }

    double direct = acoustic_shadow(&voice->shadow, voice->path.obstruction, dry, audible);
    if (score) {
        ++a->voice_frames;
        a->obstructed_frames += audible && voice->shadow.amount > 0;
        a->wet_frames += dry && (voice->tap.gain * mix + voice->old_tap.gain * (1 - mix) > 0);
    }
    return direct;
}

static void read_payload(FILE *input, void *data, size_t bytes) {
    require(fread(data, 1, bytes, input) == bytes, "truncated trace payload");
}

static Vector near_position(const Trace *trace, const Acoustics *acoustics) {
    Vector source = vector(trace->xyz), listener = vector(trace->listener);
    if (!world_position(source) || !world_position(listener)) return (Vector){0};
    if (!listener.z) {
        if (!acoustics || !acoustics->scene.valid) return (Vector){0};
        listener.z = acoustics->scene.listener.z;
    }
    Vector offset = minus(source, listener);
    return dot(offset, offset) < 1.2 * 1.2 ? offset : (Vector){0};
}

static BinauralVoice *start_reflection(Binaural *mix, const Trace *trace, uint64_t frame, const Tap *tap) {
    return binaural_reflection(mix, trace, frame, tap->lane, tap->frame, tap->delay, tap->bearing, tap->elevation);
}

// Lifetime changes can occur between dry contributions within a native block.
static bool read_mix(FILE *input, Mix *mix, Identity active[SLOTS], uint64_t expected) {
    Trace trace;
    bool started = false;
    size_t bytes;
    mix->count = 0;
    while ((bytes = fread(&trace, 1, sizeof trace, input))) {
        require(bytes == sizeof trace, "truncated trace header");
        switch (trace.kind) {
        case PCM_WRITE:
            require(trace.bytes == (uint64_t)trace.frames * NATIVE * 2, "invalid PCM write marker");
            break;
        case OPEN:
            require(!trace.bytes && trace.slot < SLOTS && trace.generation && !active[trace.slot].generation,
                    "invalid voice opening");
            active[trace.slot] = identity(&trace);
            break;
        case CLOSE:
        case DUE:
            require(!trace.bytes && trace.slot < SLOTS && trace.generation &&
                    same_voice(active[trace.slot], identity(&trace)), "voice lifetime mismatch");
            if (trace.kind == CLOSE) active[trace.slot] = (Identity){0};
            break;
        case MIX_START:
            require(!started && trace.frame == expected && !trace.bytes &&
                    trace.frames > 0 && trace.frames <= CHUNK && trace.kernel == 0x008251f0,
                    "invalid mixer block or unsupported dry kernel");
            for (unsigned ch = 0; ch < NATIVE; ++ch)
                require(trace.to[ch] == 0x00825957 && !trace.xyz[ch % 3] && !trace.listener[ch % 3],
                        "unsupported EA master processing");
            mix->start = trace;
            started = true;
            break;
        case MIX_PCM:
            require(started && trace.frame == expected && trace.frames == mix->start.frames &&
                    trace.bytes == trace.frames * NATIVE * 2, "invalid reference PCM block");
            read_payload(input, mix->pcm, trace.bytes);
            return true;
        case TRACE_ERROR:
            require(false, "capture recorded a mixer error");
            break;
        case VOICE_SPATIAL:
        case BIND_ERROR:
            require(!trace.bytes, "invalid spatial metadata extent");
            break;
        case DRY:
        case RAMP:
        case WET_FLAT:
        case WET_RAMP: {
            bool wet = trace.kind == WET_FLAT || trace.kind == WET_RAMP;
            bool ramp = trace.kind == RAMP || trace.kind == WET_RAMP;
            unsigned frames = ramp ? EA_RAMP : trace.frames;
            require(started && trace.frame >= expected && trace.frame - expected <= mix->start.frames &&
                    frames && frames <= mix->start.frames - (trace.frame - expected) &&
                    trace.bytes == frames * sizeof(float) && trace.frames <= frames, "invalid sample block");
            if (wet) {
                require(trace.slot < NATIVE && trace.kernel == (ramp ? 0x0082279fu : 0x008251f0u),
                        "unsupported wet kernel or plane");
            } else {
                require(trace.slot < SLOTS && same_voice(active[trace.slot], identity(&trace)),
                        "dry block outside its voice lifetime");
            }
            if (mix->count == mix->capacity) {
                mix->capacity = mix->capacity ? mix->capacity * 2 : 64;
                Block *grown = realloc(mix->blocks, mix->capacity * sizeof *grown);
                require(grown != NULL, "could not allocate mixer blocks");
                mix->blocks = grown;
            }
            Block *block = &mix->blocks[mix->count++];
            block->trace = trace;
            block->trace.frames = frames;
            read_payload(input, block->samples, trace.bytes);
            break;
        }
        default:
            require(false, "unknown trace record");
        }
    }
    require(!ferror(input) && !started, "capture ended inside a mixer block");
    return false;
}

static double ea_gain(float from, float to, bool ramp, unsigned sample) {
    // 0082279F uses 1/17, ..., 16/17; the following flat block starts at target.
    return ramp ? from + ((double)to - from) * (1.0f / 17) * (sample + 1) : to;
}

static Energy *voice_energy(Renderer *renderer, const Trace *trace) {
    size_t generation = trace->generation;
    if (generation >= renderer->generations) {
        size_t count = generation + 32;
        Energy *grown = realloc(renderer->energy, count * sizeof *grown);
        require(grown != NULL, "could not allocate voice counters");
        memset(grown + renderer->generations, 0, (count - renderer->generations) * sizeof *grown);
        renderer->energy = grown;
        renderer->generations = count;
    }
    Energy *energy = &renderer->energy[generation];
    Identity voice = identity(trace);
    if (energy->voice.generation)
        require(energy->slot == trace->slot && same_voice(energy->voice, voice), "generation reused");
    energy->slot = trace->slot;
    energy->voice = voice;
    return energy;
}

typedef struct { float ea[NATIVE][CHUNK]; double split[CHANNELS][CHUNK]; } Planes;

static void add_dry(Renderer *renderer, Planes *planes, const Block *block,
                    unsigned in, unsigned out, unsigned count, bool score) {
    const Trace *trace = &block->trace;
    bool ramp = trace->kind == RAMP;
    Pan *pan = positioned(trace) ? start_pan(renderer, trace, trace->frame + in) : NULL;
#ifdef JOC_OBJECT_EXPORT
    int slot = pan && renderer->objects ? objects_voice_slot(renderer->objects, trace) : -1;
#endif
    Energy *energy = pan && score ? voice_energy(renderer, trace) : NULL;
    Binaural *binaural = pan ? renderer->binaural : NULL;
    BinauralVoice *head = binaural && trace->frame + in + count > binaural->warmup
        ? binaural_voice(binaural, trace, in, near_position(trace, renderer->acoustics)) : NULL;
    BinauralVoice *early = NULL, *old_early = NULL;
    AcousticVoice *acoustic = NULL;
    bool audible = false;
    if (pan && renderer->acoustics) {
        acoustic = in ? &renderer->acoustics->voices[trace->slot] : acoustic_voice(renderer, trace, trace->frame, score);
        if (head) {
            if (acoustic->tap.gain)
                early = start_reflection(binaural, trace, trace->frame + in, &acoustic->tap);
            if (acoustic->old_tap.gain && acoustic->transition)
                old_early = start_reflection(binaural, trace, trace->frame + in, &acoustic->old_tap);
        }
        for (unsigned ch = 0; ch < NATIVE; ++ch)
            if (ch != LFE) audible |= trace->from[wave_to_ea[ch]] != 0 || trace->to[wave_to_ea[ch]] != 0;
    }
    for (unsigned i = 0; i < count; ++i) {
        double horizontal = 0, lfe = 0;
        for (unsigned ch = 0; ch < NATIVE; ++ch) {
            unsigned plane = wave_to_ea[ch];
            double sample = block->samples[in + i] * ea_gain(trace->from[plane], trace->to[plane], ramp, in + i);
            if (ch == LFE) lfe = sample;
            else horizontal += sample * sample;
            planes->ea[ch][out + i] = (float)(planes->ea[ch][out + i] + sample);
            if (!pan || ch == LFE) planes->split[ch][out + i] += sample;
        }
        if (pan) {
            double gains[CHANNELS], object[CHANNELS];
            pan_at(pan, i, gains);
            double scale = copysign(sqrt(horizontal / power(gains, renderer->layout->channels)), block->samples[in + i]);
            double mono = binaural ? copysign(sqrt(horizontal), block->samples[in + i]) : scale;
            double direct = acoustic ? apply_acoustics(renderer, acoustic, trace->frame + in + i,
                                                       mono, audible, score, early, old_early) : mono;
#ifdef JOC_OBJECT_EXPORT
            if (slot >= 0) objects_direct(renderer->objects, slot, out + i, direct, gains);
#endif
            if (head) binaural_sample(binaural, head, trace->frame + in + i, direct);
            for (unsigned ch = 0; ch < renderer->layout->channels; ++ch) {
                object[ch] = scale * gains[ch];
                if (!binaural) planes->split[ch][out + i] += direct * gains[ch];
            }
            object[LFE] = lfe;
            if (energy) {
                energy->ea += horizontal + lfe * lfe;
                energy->object += power(object, renderer->layout->channels);
            }
        }
    }
    if (energy) energy->frames += count;
    if (acoustic) acoustic->next_frame = trace->frame + in + count;
    if (pan) {
        pan->next = trace->frame + in + count;
        pan->progress += count < CHUNK - pan->progress ? count : CHUNK - pan->progress;
    }
}

static void render_slice(Renderer *renderer, const Mix *mix, unsigned offset, unsigned count,
                         bool score, Planes *planes, float *output) {
    memset(planes, 0, sizeof *planes);
#ifdef JOC_OBJECT_EXPORT
    if (renderer->objects) {
        memset(renderer->objects->removed, 0, sizeof renderer->objects->removed);
        memset(renderer->objects->stems, 0, sizeof renderer->objects->stems);
    }
#endif
    if (renderer->acoustics && !offset) prepare_scene(renderer, mix);
    for (unsigned ch = 0; ch < NATIVE; ++ch) {
        float tail = mix->start.from[wave_to_ea[ch]];
        for (unsigned i = offset; tail && i < EA_RAMP && i < offset + count; ++i) {
            // The stop-tail kernel 008226B4 fades the saved sample from 16/17 to 1/17.
            float weight = (float)(EA_RAMP - i) / 17;
            planes->ea[ch][i - offset] = (float)(tail * (double)weight);
            planes->split[ch][i - offset] = tail * (double)weight;
        }
    }
    for (size_t i = 0; i < mix->count; ++i) {
        const Block *block = &mix->blocks[i];
        const Trace *trace = &block->trace;
        unsigned first = (unsigned)(trace->frame - mix->start.frame);
        unsigned last = first + trace->frames;
        if (first >= offset + count || last <= offset) continue;
        unsigned start = first > offset ? first : offset;
        unsigned end = last < offset + count ? last : offset + count;
        if (trace->kind == DRY || trace->kind == RAMP) {
            add_dry(renderer, planes, block, start - first, start - offset, end - start, score);
        } else {
            unsigned ch = 0;
            while (wave_to_ea[ch] != trace->slot) ++ch;
            for (unsigned j = start; j < end; ++j) {
                double sample = block->samples[j - first] *
                    ea_gain(trace->from[0], trace->to[0], trace->kind == WET_RAMP, j - first);
                planes->ea[ch][j - offset] = (float)(planes->ea[ch][j - offset] + sample);
                planes->split[ch][j - offset] += sample;
            }
        }
    }
    for (unsigned i = 0; i < count; ++i) {
        double *wet = renderer->acoustics ? renderer->acoustics->wet[(mix->start.frame + offset + i) % WET_RING] : NULL;
#ifdef JOC_OBJECT_EXPORT
        if (wet && renderer->objects) objects_flush_wet(renderer->objects, mix->start.frame + offset + i, i);
#endif
        for (unsigned ch = 0; ch < renderer->layout->channels; ++ch) {
            double sample = planes->split[ch][i];
            if (wet) {
                sample += wet[ch];
                wet[ch] = 0;
            }
            *output++ = (float)(sample * (1.0 / 32768));
        }
    }
}

// Compare against the captured retail interleave before replacing the object stems.
static void check_reference(Renderer *renderer, const Mix *mix, const Planes *planes,
                            unsigned offset, unsigned count) {
    for (unsigned i = 0; i < count; ++i) {
        for (unsigned ch = 0; ch < NATIVE; ++ch) {
            float src = planes->ea[ch][i];
            require(isfinite(src), "non-finite EA mix");
            double rounded = nearbyint(src);
            renderer->reference_clipped += rounded < -32768 || rounded > 32767;
            int sample = (int)fmax(-32768, fmin(32767, rounded));
            unsigned error = (unsigned)abs(sample - mix->pcm[offset + i][ch]);
            renderer->reference_differences += error != 0;
            if (error > renderer->reference_max_error) renderer->reference_max_error = error;
        }
    }
}

static uint64_t cpu_ns(void) {
    struct timespec time;
    require(clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time) == 0, "thread CPU clock unavailable");
    return (uint64_t)time.tv_sec * 1000000000 + (uint64_t)time.tv_nsec;
}

static int compare_ns(const void *left, const void *right) {
    uint64_t a = *(const uint64_t *)left, b = *(const uint64_t *)right;
    return (a > b) - (a < b);
}

static void print_stats(const Renderer *renderer, uint64_t frames, uint64_t start,
                        uint64_t *timing, size_t chunks, uint64_t total) {
    unsigned voices = 0;
    uint64_t object_frames = 0;
    double max_db = 0;
    for (size_t i = 0; i < renderer->generations; ++i) {
        const Energy *energy = &renderer->energy[i];
        if (!energy->frames) continue;
        require((energy->ea == 0) == (energy->object == 0), "object mute diverged from EA");
        double error = energy->ea ? 10 * log10(energy->object / energy->ea) : 0;
        printf("voice=%u/%u/%u family=%u frames=%" PRIu64 " ea=%.12g split=%.12g error_db=%+.9f\n",
               energy->voice.handle, energy->slot, energy->voice.generation, energy->voice.family,
               energy->frames, energy->ea, energy->object, error);
        max_db = fmax(max_db, fabs(error));
        object_frames += energy->frames;
        voices += energy->ea > 0;
    }
    require(max_db <= 0.1, "object dry energy differs by more than 0.1 dB");
    qsort(timing, chunks, sizeof *timing, compare_ns);
    uint64_t p99 = chunks ? timing[(99 * chunks + 99) / 100 - 1] : 0;
    printf("channels=%u start=%" PRIu64 " frames=%" PRIu64 " voices=%u object_frames=%" PRIu64
           " error_db=%.3g ea_changed=%" PRIu64 " ea_max_lsb=%u ea_clipped=%" PRIu64
           " cpu_ms_per_s=%.4f p99_ms=%.6f chunks=%zu\n",
           renderer->binaural ? stereo.channels : renderer->layout->channels, start, frames, voices, object_frames, max_db,
           renderer->reference_differences, renderer->reference_max_error, renderer->reference_clipped,
           (double)total * CAPTURE_RATE / ((double)frames * 1e6), (double)p99 / 1e6, chunks);
    if (renderer->acoustics) {
        const Acoustics *a = renderer->acoustics;
        printf("acoustic_voice_frames=%" PRIu64 " acoustic_occluded_frames=%" PRIu64
               " acoustic_wet_frames=%" PRIu64 " acoustic_queries=%" PRIu64 "\n",
               a->voice_frames, a->obstructed_frames, a->wet_frames, a->queries);
    }
}

static Wave wave_begin(const Layout *layout, uint64_t input_frames) {
    AVChannelLayout av_layout;
    require(av_channel_layout_from_mask(&av_layout, layout->mask) == 0, "invalid resampler layout");
    int64_t frames = av_rescale_rnd((int64_t)input_frames, WAVE_RATE, CAPTURE_RATE, AV_ROUND_UP);
    require(frames <= (UINT32_MAX - 60) / (layout->channels * 3), "output exceeds RIFF file size");
    Wave wave = {.frames = (int)frames, .capacity = (int)frames + CHUNK, .layout = layout};
    require(swr_alloc_set_opts2(&wave.resampler, &av_layout, AV_SAMPLE_FMT_FLT, WAVE_RATE,
                               &av_layout, AV_SAMPLE_FMT_FLT, CAPTURE_RATE, 0, NULL) == 0 &&
            swr_init(wave.resampler) == 0, "could not initialize export resampler");
    av_channel_layout_uninit(&av_layout);
    wave.samples = calloc((size_t)wave.capacity * layout->channels, sizeof *wave.samples);
    require(wave.samples != NULL, "could not allocate WAV samples");
    return wave;
}

static int wave_resample(Wave *wave, const float *samples, unsigned count) {
    const uint8_t *src = (const uint8_t *)samples;
    uint8_t *dst = (uint8_t *)(wave->samples + (size_t)wave->written * wave->layout->channels);
    int written = swr_convert(wave->resampler, &dst, wave->capacity - wave->written, src ? &src : NULL, count);
    require(written >= 0, "could not resample 48 kHz output");
    wave->written += written;
    return written;
}

static double wave_peak(const Wave *wave) {
    double peak = 0;
    for (size_t i = 0; i < (size_t)wave->frames * wave->layout->channels; ++i) {
        require(isfinite(wave->samples[i]), "non-finite output sample");
        peak = fmax(peak, fabs(wave->samples[i]));
    }
    return peak;
}

static void put_le(uint8_t *bytes, uint32_t value, unsigned width) {
    for (unsigned i = 0; i < width; ++i) bytes[i] = (uint8_t)(value >> (8 * i));
}

static void wave_write(const Wave *wave, const char *path, double master) {
    unsigned channels = wave->layout->channels, align = channels * 3;
    uint32_t data_bytes = (uint32_t)wave->frames * align;
    // WAVEFORMATEXTENSIBLE, integer PCM subtype. Channel order is ascending mask bit order.
    const uint8_t pcm_guid[] = {1,0,0,0, 0,0,0x10,0, 0x80,0,0,0xaa,0,0x38,0x9b,0x71};
    uint8_t riff[68] = {0};
    memcpy(riff, "RIFF", 4);
    put_le(riff + 4, data_bytes + sizeof riff - 8, 4);
    memcpy(riff + 8, "WAVEfmt ", 8);
    put_le(riff + 16, 40, 4);
    put_le(riff + 20, 0xfffe, 2);
    put_le(riff + 22, channels, 2);
    put_le(riff + 24, WAVE_RATE, 4);
    put_le(riff + 28, WAVE_RATE * align, 4);
    put_le(riff + 32, align, 2);
    put_le(riff + 34, 24, 2);
    put_le(riff + 36, 22, 2);
    put_le(riff + 38, 24, 2);
    put_le(riff + 40, wave->layout->mask, 4);
    memcpy(riff + 44, pcm_guid, sizeof pcm_guid);
    memcpy(riff + 60, "data", 4);
    put_le(riff + 64, data_bytes, 4);
    FILE *output = fopen(path, "wb");
    require(output && fwrite(riff, sizeof riff, 1, output) == 1, "could not write WAV header");
    for (size_t offset = 0, samples = (size_t)wave->frames * channels; offset < samples;) {
        uint8_t pcm[CHUNK * CHANNELS * 3];
        size_t count = samples - offset;
        if (count > sizeof pcm / 3) count = sizeof pcm / 3;
        for (size_t i = 0; i < count; ++i) {
            size_t index = offset + i;
            uint32_t sample = (uint32_t)(int32_t)lrint(wave->samples[index] * master * 8388608);
            put_le(pcm + i * 3, sample, 3);
        }
        require(fwrite(pcm, 3, count, output) == count, "could not write WAV samples");
        offset += count;
    }
    require(!fclose(output), "could not close WAV");
}

static Wave render_trace(const char *path, const Layout *layout, uint64_t start, uint64_t frames,
                         const CollisionMesh *mesh, FILE *log, Binaural *binaural, ObjectExport *objects) {
    FILE *input = fopen(path, "rb");
    require(input != NULL, "could not open trace");
    char magic[8];
    read_payload(input, magic, sizeof magic);
    require(!memcmp(magic, "G4NULL01", sizeof magic), "expected a G4NULL01 trace");

    Wave wave = wave_begin(binaural ? &stereo : layout, frames);
    if (binaural) {
        binaural->output_frames = (unsigned)wave.frames;
        binaural->output = calloc((size_t)wave.frames * 2, sizeof *binaural->output);
        require(binaural->output != NULL, "could not allocate binaural direct mix");
        if (mesh) {
            binaural->early_output = calloc((size_t)wave.frames * 2, sizeof *binaural->early_output);
            binaural->early = calloc(SLOTS, sizeof *binaural->early);
            require(binaural->early_output && binaural->early, "could not allocate binaural reflections");
            binaural->warmup = start > WET_RING + HEAD_TAIL ? start - WET_RING - HEAD_TAIL : 0;
        }
    }
    Renderer renderer = {.layout = layout, .binaural = binaural, .objects = objects};
    if (mesh) {
        renderer.acoustics = calloc(1, sizeof *renderer.acoustics);
        require(renderer.acoustics != NULL, "could not allocate acoustic voices");
        renderer.acoustics->mesh = mesh;
        renderer.acoustics->log = log;
    }
    Mix mix = {0};
    Identity active[SLOTS] = {0};
    size_t chunks = 0;
    uint64_t *timing = calloc((size_t)(frames / CHUNK) + 1, sizeof *timing);
    require(timing != NULL, "could not allocate timings");
    uint64_t cursor = 0, rendered = 0, chunk_ns = 0, total = 0;
    while (rendered < frames && read_mix(input, &mix, active, cursor)) {
#ifdef JOC_OBJECT_EXPORT
        if (objects) objects_observe(objects, &mix);
#endif
        unsigned offset = 0;
        while (offset < mix.start.frames && rendered < frames) {
            unsigned count = mix.start.frames - offset;
            uint64_t frame = cursor + offset;
            bool score = frame >= start;
            uint64_t limit = score ? frames - rendered : start - frame;
            if (score && limit > CHUNK - rendered % CHUNK) limit = CHUNK - rendered % CHUNK;
#ifdef JOC_OBJECT_EXPORT
            if (objects && score) {
                if (frame == objects->next) objects_select(objects, active, mesh != NULL);
                if (limit > objects->next - frame) limit = objects->next - frame;
            }
#endif
            if (count > limit) count = (unsigned)limit;

            Planes planes;
            float samples[CHUNK * CHANNELS];
            float headphones[CHUNK * 2];
            uint64_t begin = score ? cpu_ns() : 0;
            render_slice(&renderer, &mix, offset, count, score, &planes, samples);
            if (binaural && frame + count > binaural->warmup)
                binaural_stereo(binaural, frame, count, samples, headphones);
            if (score) {
                chunk_ns += cpu_ns() - begin;
                check_reference(&renderer, &mix, &planes, offset, count);
                wave_resample(&wave, binaural ? headphones : samples, count);
#ifdef JOC_OBJECT_EXPORT
                if (objects) objects_samples(objects, samples, count);
#endif
                rendered += count;
                if (!(rendered % CHUNK)) {
                    timing[chunks++] = chunk_ns;
                    total += chunk_ns;
                    chunk_ns = 0;
                }
            }
            offset += count;
        }
        cursor += mix.start.frames;
    }
    require(rendered == frames, "requested output extends past capture");
    require(!fclose(input), "could not close trace");
    require(renderer.reference_max_error <= 1, "EA dry and wet replay differs by more than one 16-bit LSB");
    while (wave_resample(&wave, NULL, 0)) {}
    // The filter flush can round up by one frame. Keep the requested sample-clock extent.
    require(wave.written >= wave.frames && wave.written <= wave.frames + 1, "wrong resampled frame count");
    swr_free(&wave.resampler);
    if (binaural) {
        for (size_t i = 0; i < (size_t)wave.frames * 2; ++i) {
            wave.samples[i] += binaural->output[i];
            if (binaural->early_output) wave.samples[i] += binaural->early_output[i];
        }
        free(binaural->early_output);
        free(binaural->early);
        free(binaural->output);
    }
    print_stats(&renderer, frames, start, timing, chunks, total + chunk_ns);
    free(timing);
    free(mix.blocks);
    free(renderer.energy);
    free(renderer.acoustics);
    return wave;
}

static double limited_energy(const Wave *wave, const double *limit, double gain) {
    double energy = 0;
    for (int i = 0; i < wave->frames; ++i) {
        double left = wave->samples[i * 2], right = wave->samples[i * 2 + 1];
        double g = fmin(gain, limit[i]);
        energy += (left * left + right * right) * g * g;
    }
    return energy;
}

static void write_binaural(Wave *wave, const Wave *reference, double reference_gain, const char *path) {
    double energy = 0, reference_energy = 0;
    for (int i = 0; i < wave->frames; ++i) {
        for (unsigned ear = 0; ear < 2; ++ear) {
            double s = wave->samples[i * 2 + ear];
            double r = reference_gain * loro(reference->samples + i * NATIVE, ear);
            energy += s * s;
            reference_energy += r * r;
        }
    }
    // Use a whole-file trim unless peak limiting is needed. The limiter's
    // envelope is shared by both ears so it preserves instantaneous ILD.
    double gain = energy > 0 && reference_energy > 0 ? sqrt(reference_energy / energy) : 1;
    double peak = wave_peak(wave);
    double output_energy = energy * gain * gain;
    bool limited = peak * gain > wave_ceiling;
    if (limited) {
        double *limit = malloc((size_t)wave->frames * sizeof *limit);
        require(limit != NULL, "could not allocate binaural peak envelope");
        const double attack = exp(-1.0 / (.001 * WAVE_RATE));
        const double release = exp(-1.0 / (.020 * WAVE_RATE));
        double envelope = 0;
        for (int i = wave->frames; i-- > 0;) {
            double sample = fmax(fabs(wave->samples[i * 2]), fabs(wave->samples[i * 2 + 1]));
            limit[i] = envelope = fmax(sample, envelope * attack);
        }
        envelope = 0;
        double high = gain;
        for (int i = 0; i < wave->frames; ++i) {
            envelope = fmax(limit[i], envelope * release);
            limit[i] = envelope > 0 ? wave_ceiling / envelope : 0;
            if (wave->samples[i * 2] || wave->samples[i * 2 + 1])
                high = fmax(high, limit[i]);
        }
        if (reference_energy > 0) {
            double low = gain;
            if (limited_energy(wave, limit, high) >= reference_energy) {
                double maximum = high;
                high = fmin(low * 2, maximum);
                while (high < maximum && limited_energy(wave, limit, high) < reference_energy)
                    high = fmin(high * 2, maximum);
                for (unsigned step = 0; step < 32; ++step) {
                    double mid = (low + high) * .5;
                    if (limited_energy(wave, limit, mid) < reference_energy) low = mid;
                    else high = mid;
                }
            }
            gain = high;
        }
        output_energy = limited_energy(wave, limit, gain);
        for (int i = 0; i < wave->frames; ++i) {
            double g = fmin(gain, limit[i]);
            for (unsigned ear = 0; ear < 2; ++ear)
                wave->samples[i * 2 + ear] = (float)(wave->samples[i * 2 + ear] * g);
        }
        free(limit);
    }
    wave_write(wave, path, limited ? 1 : gain);
    printf("binaural_frames=%d rate=%d bits=24 gain_db=%+.4f peak_limited=%s", wave->frames, WAVE_RATE,
           20 * log10(gain), limited ? "yes" : "no");
    if (energy > 0 && reference_energy > 0)
        printf(" raw_delta_db=%+.4f delta_db=%+.4f", 10 * log10(energy / reference_energy),
               10 * log10(output_energy / reference_energy));
    puts("");
}

static uint64_t frames_arg(const char *text) {
    char *end;
    errno = 0;
    uint64_t value = strtoull(text, &end, 10);
    require(*text >= '0' && *text <= '9' && !*end && !errno, "invalid frame argument");
    return value;
}

int main(int argc, char **argv) {
    require(argc >= 6 && !(argc % 2),
            "usage: g4_dry TRACE START_FRAME FRAMES OUTPUT_51.wav OUTPUT_71.wav"
            " [--acoustics MESH [--acoustic-log TSV]]"
#ifdef JOC_OBJECT_EXPORT
            " [--objects-out SCENE]"
#endif
            " [--binaural STEREO.wav | --binaural-raw STEREO.f32le] [--hrtf SUBSET [--yaw-sweep DEGREES]]");
    uint64_t start = frames_arg(argv[2]), frames = frames_arg(argv[3]);
    require(frames >= CHUNK && frames <= INT_MAX && start <= UINT64_MAX - frames, "invalid output extent");
    const char *mesh_path = NULL, *log_path = NULL, *binaural_path = NULL, *yaw_arg = NULL, *hrtf_path = NULL;
    const char *objects_path = NULL;
    bool raw = false;
    for (int i = 6; i < argc; i += 2) {
        if (!strcmp(argv[i], "--acoustics") && !mesh_path) mesh_path = argv[i + 1];
        else if (!strcmp(argv[i], "--acoustic-log") && !log_path) log_path = argv[i + 1];
        else if ((!strcmp(argv[i], "--binaural") || !strcmp(argv[i], "--binaural-raw")) && !binaural_path) {
            binaural_path = argv[i + 1];
            raw = !strcmp(argv[i], "--binaural-raw");
        }
        else if (!strcmp(argv[i], "--hrtf") && !hrtf_path) hrtf_path = argv[i + 1];
        else if (!strcmp(argv[i], "--yaw-sweep") && !yaw_arg) yaw_arg = argv[i + 1];
#ifdef JOC_OBJECT_EXPORT
        else if (!strcmp(argv[i], "--objects-out") && !objects_path) objects_path = argv[i + 1];
#endif
        else require(false, "unknown or repeated option");
    }
    require(!log_path || mesh_path, "--acoustic-log requires --acoustics");
    require(!yaw_arg || binaural_path, "--yaw-sweep requires --binaural");
    const char *enabled = binaural_path ? getenv("NFS_G4_BINAURAL") : NULL;
    require(!binaural_path || (enabled && !strcmp(enabled, "on")), "--binaural requires NFS_G4_BINAURAL=on");
    require((binaural_path != NULL) == (hrtf_path != NULL), "--binaural and --hrtf must be supplied together");
    double sweep = 0;
    if (yaw_arg) {
        char *end;
        sweep = strtod(yaw_arg, &end);
        require(end != yaw_arg && !*end && sweep >= 0 && sweep <= 180, "--yaw-sweep must be in [0, 180] degrees");
    }
    const char *paths[] = {argv[1], argv[4], argv[5], mesh_path, log_path, binaural_path, hrtf_path, objects_path};
    for (unsigned i = 0; i < sizeof paths / sizeof *paths; ++i)
        for (unsigned j = 0; paths[i] && j < i; ++j)
            require(!paths[j] || strcmp(paths[i], paths[j]), "input and output paths must be distinct");
    Binaural *binaural = NULL;
    if (hrtf_path) {
        binaural = calloc(1, sizeof *binaural);
        require(binaural != NULL, "could not allocate binaural renderer");
        binaural_init(binaural, hrtf_path, start, frames);
        binaural->sweep = sweep;
    }
    CollisionMesh mesh = mesh_path ? collision_load(mesh_path) : (CollisionMesh){0};
    require(!mesh_path || mesh.used, "could not load G4MESH01 collision mesh");
    FILE *log = log_path ? fopen(log_path, "w") : NULL;
    require(!log_path || log, "could not open acoustic log");
    if (log) fputs("frame\temitter\tslot\tgeneration\tfamily\tcovered\tenclosed\tsource_covered\tzone\tsource_zone\tea_portal\tblocked\tocclusion\twet_before\twet_gain\tdelay_ms\tsurface\troof_m\tx\ty\tz\n", log);
    const CollisionMesh *acoustics = mesh_path ? &mesh : NULL;
    ObjectExport *objects = NULL;
#ifdef JOC_OBJECT_EXPORT
    if (objects_path) objects = objects_open(objects_path, start, frames);
#endif
    Wave a = render_trace(argv[1], &surround51, start, frames, acoustics, log, NULL, objects);
    if (log) require(!fclose(log), "could not write acoustic log");
    Wave b = render_trace(argv[1], &surround71, start, frames, acoustics, NULL, NULL, NULL);
    double peak = fmax(wave_peak(&a), wave_peak(&b));
    double master = peak > wave_ceiling ? wave_ceiling / peak : 1;
#ifdef JOC_OBJECT_EXPORT
    if (objects) objects_close(objects, master);
#endif
    wave_write(&a, argv[4], master);
    wave_write(&b, argv[5], master);
    printf("wav_frames=%d wav_rate=%d wav_bits=24 peak_before_gain=%.9f shared_gain_db=%.4f\n",
           a.frames, WAVE_RATE, peak, 20 * log10(master));
    if (binaural) {
        Wave headphones = render_trace(argv[1], &surround51, start, frames, acoustics, NULL, binaural, NULL);
        if (raw) {
            FILE *file = fopen(binaural_path, "wb");
            size_t samples = (size_t)headphones.frames * 2;
            require(file && fwrite(headphones.samples, sizeof(float), samples, file) == samples && !fclose(file),
                    "could not write raw binaural mix");
        } else write_binaural(&headphones, &a, master, binaural_path);
        free(headphones.samples);
        hrir_free(&binaural->mesh);
        free(binaural);
    }
    free(a.samples);
    free(b.samples);
    collision_free(&mesh);
    return 0;
}

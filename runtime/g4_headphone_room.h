// Optional stage 2b scene for the same admitted objects. Directional early
// taps write to an air-delay ring. The unbound and late EA returns stay in the bed.
enum { HEAD_WET_RING = 16384, HEAD_WET_FADE = 512 };
_Static_assert(HEAD_WET_RING > WET_RING * HEAD_UP / HEAD_DOWN + HEAD_FFT, "air-delay ring");

typedef struct {
    float gain, fraction[DELAY_TAPS], ear_history[2][DELAY_TAPS - 1];
    unsigned delay, silent;
    HeadKernel filter;
    float history[HEAD_FFT], src[RESAMPLE_TAPS - 1];
    double bearing, elevation;
    uint64_t pose_revision;
    unsigned fade;
    HeadKernel from;
} HeadEarly;

typedef struct {
    uint32_t generation;
    unsigned slot, current, transition;
    uint64_t next_query;
    AcousticPath path;
    AcousticShadow shadow;
    HeadEarly early[2];
} HeadRoomVoice;

struct HeadRoom {
    CollisionMesh mesh;
    AcousticScene scene;
    Vector player;
    unsigned player_zone;
    uint64_t next_scene, player_frame;
    HeadRoomVoice voices[HEAD_OBJECTS];
    float output[2][HEAD_WET_RING];
    uint64_t reflections, shadowed;
};

static void head_room_clear(HeadRoom *room) {
    if (!room) return;
    memset(room->voices, 0, sizeof room->voices);
    memset(room->output, 0, sizeof room->output);
}

static void head_room_scene(Headphones *mix, Vector listener, uint64_t frame) {
    HeadRoom *room = mix->room;
    if (frame >= room->next_scene) {
        room->next_scene = (frame / ACOUSTIC_PERIOD + 1) * ACOUSTIC_PERIOD;
        // The player car centre supplies the horizontal camera basis, as in
        // the offline scene. Keep its last good value across sparse voices.
        for (unsigned i = 0; i < mix->count; ++i) {
            const HeadStem *stem = &mix->stems[mix->slots[i]];
            if (!stem->player || !world_position(stem->position)) continue;
            room->player = stem->position;
            room->player_frame = frame;
            break;
        }
        bool have_player = world_position(room->player) && frame - room->player_frame <= ACOUSTIC_RATE / 5;
        if (!world_position(listener)) room->scene.valid = false;
        else if (update_acoustic_scene(&room->mesh, &room->scene, listener, room->player,
                                       have_player, &room->player_zone)) head_room_clear(room);
    }
    if (!listener.z && room->scene.valid) {
        Vector at = room->scene.listener;
        for (unsigned i = 0; i < mix->count; ++i) {
            HeadStem *stem = &mix->stems[mix->slots[i]];
            Vector delta = minus(stem->position, at);
            double distance2 = dot(delta, delta);
            if (distance2 > 0 && distance2 < 1.2 * 1.2) {
                stem->distance = (float)sqrt(distance2);
                stem->lateral = (float)(hypot(delta.x, delta.y) / stem->distance);
            }
        }
    }
}

static void head_room_filter(const Headphones *mix, HeadEarly *tap, bool fresh) {
    uint64_t revision = mix->tracking ? mix->tracking->revision : 0;
    if (!fresh && revision == tap->pose_revision) return;
    if (!fresh) head_kernel_lerp(&tap->from, &tap->filter, (float)tap->fade / HEAD_FADE, &tap->from);
    double bearing = tap->bearing, elevation = tap->elevation;
    if (head_tracking_rotated(mix->tracking)) head_tracking_angles(mix->tracking, &bearing, &elevation, NULL);
    head_grid_filter(mix, bearing, elevation, false, &tap->filter, NULL);
    tap->pose_revision = revision;
    tap->fade = fresh ? HEAD_FADE : 0;
}

static void head_room_query(Headphones *mix, uint64_t frame) {
    HeadRoom *room = mix->room;
    for (unsigned i = 0; i < HEAD_OBJECTS; ++i) {
        HeadLane *lane = &mix->lanes[i];
        if (!lane->generation || !lane->wanted) continue;
        const HeadStem *stem = &mix->stems[lane->slot];
        if (stem->generation != lane->generation) continue;
        HeadRoomVoice *voice = &room->voices[i];
        bool fresh = voice->generation != lane->generation || voice->slot != lane->slot;
        if (fresh) *voice = (HeadRoomVoice){.generation = lane->generation, .slot = lane->slot};
        if (frame < voice->next_query) continue;
        unsigned phase = lane->slot * 421 % ACOUSTIC_PERIOD;
        unsigned wait = (phase + ACOUSTIC_PERIOD - frame % ACOUSTIC_PERIOD) % ACOUSTIC_PERIOD;
        voice->next_query = frame + (wait ? wait : ACOUSTIC_PERIOD) + (fresh ? ACOUSTIC_PERIOD : 0);

        Vector source = stem->position;
        if (stem->contact) source.z += .45;
        AcousticArrival result = acoustic_arrival(&room->mesh, &room->scene, &voice->path, source,
                                                  room->player_zone, stem->ea_barrier, frame);
        if (!result.reflection.gain && !voice->early[voice->current].gain) continue;
        voice->current ^= 1;
        HeadEarly *tap = &voice->early[voice->current];
        *tap = (HeadEarly){0};
        voice->transition = HEAD_WET_FADE;
        Reflection reflection = result.reflection;
        if (!reflection.gain) continue;
        reflection_angles(&room->scene, source, reflection.arrival, stem->bearing * (360.0 / 65536),
                          &tap->bearing, &tap->elevation);
        head_room_filter(mix, tap, true);
        double delay = reflection.delay * HEAD_UP / HEAD_DOWN;
        unsigned whole = (unsigned)delay;
        double fractional = (delay - whole) * DELAY_PHASES;
        unsigned low = (unsigned)fractional;
        head_lerp(mix->fractional[low], mix->fractional[low + 1], (float)(fractional - low),
                  tap->fraction, DELAY_TAPS);
        // The fractional FIR has a seven-frame causal centre. At the smallest
        // air delay it can use one extra sample of history.
        tap->delay = whole > DELAY_TAPS / 2 - 1 ? whole - (DELAY_TAPS / 2 - 1) : 0;
        tap->gain = (float)reflection.gain;
        ++room->reflections;
    }
}

static void head_room_tap(Headphones *mix, HeadEarly *tap, const float *input, const HeadPoint *up,
                          uint64_t first, unsigned count, unsigned frames) {
    if (mix->tracking) head_room_filter(mix, tap, false);
    memmove(tap->history, tap->history + count, (HEAD_FFT - count) * sizeof(float));
    head_src(tap->history + HEAD_FFT - count, count, up, input, frames, tap->src, mix->up);
    HeadSpectrum signal;
    head_fft(mix->fft, tap->history, &signal);
    for (unsigned ear = 0; ear < 2; ++ear) {
        float output[HEAD_QUANTUM], history[HEAD_QUANTUM + DELAY_TAPS - 1];
        float *ring = mix->room->output[ear];
        memcpy(history, tap->ear_history[ear], (DELAY_TAPS - 1) * sizeof(float));
        float *filtered = history + DELAY_TAPS - 1;
        head_convolve(mix, tap->history, &signal, &tap->filter, ear, filtered, count);
        if (tap->fade < HEAD_FADE) {
            float old[HEAD_QUANTUM];
            head_convolve(mix, tap->history, &signal, &tap->from, ear, old, count);
            head_filter_fade(filtered, old, tap->fade, count);
        }
        vDSP_conv(history, 1, tap->fraction + DELAY_TAPS - 1, -1, output, 1, count, DELAY_TAPS);
        memcpy(tap->ear_history[ear], history + count, (DELAY_TAPS - 1) * sizeof(float));
        unsigned at = (unsigned)(first + tap->delay) % HEAD_WET_RING;
        for (unsigned i = 0; i < count; ++i, at = (at + 1) % HEAD_WET_RING) ring[at] += output[i];
    }
    tap->fade = tap->fade + count < HEAD_FADE ? tap->fade + count : HEAD_FADE;
}

static const float *head_room_voice(Headphones *mix, unsigned index, const HeadLane *lane, const float *mono,
                                    uint64_t first, unsigned count, unsigned frames, const HeadPoint *up,
                                    const HeadPoint *down, float shadowed[HEAD_QUANTUM]) {
    HeadRoomVoice *voice = &mix->room->voices[index];
    if (voice->generation != lane->generation || voice->slot != lane->slot) return mono;
    if (voice->path.obstruction || voice->shadow.amount || voice->shadow.ready) {
        bool audible = mono && mix->stems[lane->slot].power > 0;
        for (unsigned i = 0; i < frames; ++i)
            shadowed[i] = (float)acoustic_shadow(&voice->shadow, voice->path.obstruction, mono ? mono[i] : 0, audible);
        if (voice->shadow.amount) mix->room->shadowed += frames;
    } else {
        // Seed the pole when obstruction first becomes audible.
        voice->shadow.lowpass = mono ? mono[frames - 1] : 0;
    }
    for (unsigned i = 0; i < 2; ++i) {
        HeadEarly *tap = &voice->early[i];
        if (!tap->gain) continue;
        bool arrived = i == voice->current;
        bool sending = mono && (arrived || voice->transition);
        if (!sending) {
            tap->silent += count;
            if (tap->silent >= HEAD_FFT + RESAMPLE_TAPS) {
                if (!arrived) tap->gain = 0;
                continue;
            }
        } else tap->silent = 0;
        float input[HEAD_QUANTUM];
        for (unsigned j = 0; sending && j < frames; ++j) {
            float old = (j < voice->transition ? voice->transition - j : 0) * (1.f / HEAD_WET_FADE);
            input[j] = mono[j] * tap->gain * (arrived ? 1 - old : old) * head_weight(lane, down[j].index);
        }
        head_room_tap(mix, tap, sending ? input : NULL, up, first, count, frames);
    }
    voice->transition -= frames < voice->transition ? frames : voice->transition;
    return voice->shadow.ready || voice->shadow.amount || voice->path.obstruction ? shadowed : mono;
}

static void head_room_output(HeadRoom *room, uint64_t first, unsigned count, float output[2][HEAD_QUANTUM]) {
    for (unsigned ear = 0; ear < 2; ++ear) {
        unsigned at = (unsigned)first % HEAD_WET_RING;
        for (unsigned i = 0; i < count; ++i, at = (at + 1) % HEAD_WET_RING) {
            output[ear][i] += room->output[ear][at];
            room->output[ear][at] = 0;
        }
    }
}

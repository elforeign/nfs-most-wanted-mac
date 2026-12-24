// Street flares use car-local space and leave the shipped three-light rig intact.
#include "host.h"
#include "night_lamps.h"
#include "car_locallight.h"
#include "daynight.h"
#include "daynight_lamps.h"
#include "headlights.h"
#include <math.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
int car_locallight_on;
int car_lamp_reflections_on, car_light_sum_on;

int postfx_look_variant(const char *);
int car_lamp_reflections_active(void) {
    return car_lamp_reflections_on && !(diag_on && postfx_look_variant("lampreflold"));
}

uint64_t diag_current_frame(void);
void car_locallight_diag(unsigned entry, int work) {
    static uint64_t frame = UINT64_MAX;
    static unsigned calls[CAR_LOCAL_DIAG_COUNT], works[CAR_LOCAL_DIAG_COUNT];
    uint64_t now = diag_current_frame() + 1;
    if (now != frame) {
        if (frame != UINT64_MAX && frame % 60 == 0)
            diag_event("car_locallight_work: frame=%llu enabled=%d rotate=%u/%u select=%u/%u material=%u/%u "
                       "refresh=%u/%u lookup=%u/%u apply=%u/%u clone=%u/%u",
                       (unsigned long long)frame, car_locallight_on,
                       calls[0], works[0], calls[1], works[1], calls[2], works[2], calls[3], works[3],
                       calls[4], works[4], calls[5], works[5], calls[6], works[6]);
        frame = now;
        memset(calls, 0, sizeof calls);
        memset(works, 0, sizeof works);
    }
    ++calls[entry];
    works[entry] += work;
}

#define LIGHT_GAIN .75f
#define TOTAL_LUMINANCE .8f

static float luma(const float *c) { return .2126f * c[0] + .7152f * c[1] + .0722f * c[2]; }

static void gather(const float position[3], const float (*rows)[3], float pool_scale, CarLocalLight *out) {
    if (!car_locallight_on) return;
    memset(out, 0, sizeof *out);
    out->pool_scale = pool_scale;
    if (diag_on) car_locallight_diag(CAR_LOCAL_REFRESH, 1);
    unsigned lamp_count;
    const NightLamp *lamps = night_lamps_current(&lamp_count);
    float total = 0;
    for (unsigned i = 0; i < lamp_count; ++i) {
        const NightLamp *l = &lamps[i];
        float d[3], d2 = 0;
        for (int k = 0; k < 3; ++k) { d[k] = l->position[k] - position[k]; d2 += d[k] * d[k]; }
        float radius2 = l->radius * l->radius;
        if (!(d2 < radius2)) continue;
        // Stable scenery-list order at the cap; distance ordering would swap
        // lights at midpoints. Each retained light fades to zero at its radius.
        if (out->lamps == CAR_LOCAL_LIGHT_MAX) continue;
        float distance = sqrtf(d2);
        if (!out->lamps || distance < out->nearest) out->nearest = distance;
        CarLocalLamp *lamp = &out->lights[out->lamps++];
        for (int k = 0; k < 3; ++k) {
            lamp->position[k] = rows ? d[0] * rows[k][0] + d[1] * rows[k][1] + d[2] * rows[k][2] : d[k];
            lamp->world[k] = l->position[k];
        }
        if (pool_scale > 0) {
            lamp->pool.numerator = luma(l->rgb) * night_lamp_gain(l);
            lamp->pool.soft = night_lamp_soft(l);
            // Low tunnel points can face the rear panel squarely while grazing
            // the lane. Weight by upward road incidence at the car, using the
            // lamp's soft core to keep the direction smooth through a point.
            if (l->gain > 0)
                lamp->pool.numerator *= fmaxf(d[2], 0) / fmaxf(distance, sqrtf(.5f * lamp->pool.soft));
            lamp->pool.radius2 = radius2;
            continue;
        }
        float w = 1 - d2 / radius2;
        for (int k = 0; k < 3; ++k) lamp->rgb[k] = l->rgb[k] * w;
        total += luma(lamp->rgb);
    }
    if (pool_scale > 0) return;
    float gain = LIGHT_GAIN;
    if (total * gain > TOTAL_LUMINANCE) gain = TOTAL_LUMINANCE / total;
    for (unsigned i = 0; i < out->lamps; ++i)
        for (int k = 0; k < 3; ++k) out->lights[i].rgb[k] *= gain;
}

void car_locallight_gather(const float position[3], const float (*rows)[3], CarLocalLight *out) {
    gather(position, rows, 0, out);
}

static float light_luma(const CarLocalLight *light) {
    float sum = 0;
    if (light->pool_scale > 0) {
        for (unsigned i = 0; i < light->lamps; ++i) {
            const CarLocalLamp *lamp = &light->lights[i];
            float d2 = 0;
            for (int k = 0; k < 3; ++k) d2 += lamp->position[k] * lamp->position[k];
            float t = fminf(1, fmaxf(0, (d2 / lamp->pool.radius2 - .25f) / .75f));
            sum += lamp->pool.numerator * (1 - t*t*(3 - 2*t)) / (2*d2 + lamp->pool.soft);
        }
        return light->pool_scale * NIGHT_LIMIT(sum, NIGHT_LIGHT_KNEE);
    }
    for (unsigned i = 0; i < light->lamps; ++i) sum += luma(light->lights[i].rgb);
    return sum;
}

// BOOT_DIAG: per captured frame and once a second, what the cars of that frame received.
uint64_t diag_current_frame(void);
static uint64_t counted_frame = UINT64_MAX;
static unsigned calls, lit, most;
static float nearest, added, level_seen, first[3];
static void count(const CarLocalLight *g, const float *p, float level, float sum) {
    uint64_t frame = diag_current_frame() + 1;   // present counts the frame before capturing it
    if (frame != counted_frame) {
        if (counted_frame != UINT64_MAX && (counted_frame % 60 == 0 || diag_shot_due(counted_frame))) {
            // Where the frame's first car was, and the loaded light closest to it (to find and check lit places).
            unsigned lamp_count;
            const NightLamp *lamps = night_lamps_current(&lamp_count);
            const NightLamp *close = NULL;
            float best = 0;
            for (unsigned i = 0; i < lamp_count; ++i) {
                float d = 0;
                for (int k = 0; k < 3; ++k) d += (lamps[i].position[k] - first[k]) * (lamps[i].position[k] - first[k]);
                if (!close || d < best) { close = &lamps[i]; best = d; }
            }
            diag_event("car_locallight: frame=%llu cars=%u lit=%u lamps=%u nearest=%.2f added=%.4f level=%.4f "
                       "car=%.1f,%.1f,%.1f closest=%.1f,%.1f,%.1f at=%.1f loaded=%u",
                       (unsigned long long)counted_frame, calls, lit, most, (double)nearest, (double)added,
                       (double)level_seen, (double)first[0], (double)first[1], (double)first[2],
                       close ? (double)close->position[0] : 0, close ? (double)close->position[1] : 0,
                       close ? (double)close->position[2] : 0, close ? sqrt(best) : -1, lamp_count);
        }
        counted_frame = frame;
        calls = lit = most = 0;
        nearest = added = 0;
        memcpy(first, p, sizeof first);
    }
    ++calls;
    level_seen = level;
    if (!g->lamps) return;
    if (!lit || g->nearest < nearest) nearest = g->nearest;
    ++lit;
    if (g->lamps > most) most = g->lamps;
    if (sum > added) added = sum;
}

// Light contexts survive until the queued car is drawn. Keep the lamp beside the
// context, never inside guest rig storage. A frame stamp rejects recycled contexts.
typedef struct { uint32_t context; uint64_t frame; CarLocalLight light; } CarLampContext;
static CarLampContext initial_contexts[1024];
static CarLampContext *contexts = initial_contexts;
static unsigned context_room = 1024, context_used;
static uint64_t context_frame = UINT64_MAX;
static CarLocalLight selected;


static unsigned context_hash(uint32_t context) {
    // Guest contexts are aligned; mix both low and high address bits.
    context ^= context >> 16;
    context *= 0x7feb352du;
    context ^= context >> 15;
    return context;
}
static int grow_contexts(uint64_t frame) {
    unsigned room = context_room * 2;
    if (room <= context_room) return 0;
    CarLampContext *grown = calloc(room, sizeof *grown);
    if (!grown) return 0;   // retain every already queued part on allocation failure
    for (unsigned i = 0; i < context_room; ++i) {
        CarLampContext *old = &contexts[i];
        if (!old->context || old->frame != frame) continue;
        unsigned bucket = context_hash(old->context) & (room - 1);
        while (grown[bucket].context) bucket = (bucket + 1) & (room - 1);
        grown[bucket] = *old;
    }
    if (contexts != initial_contexts) free(contexts);
    contexts = grown;
    context_room = room;
    return 1;
}
// One hash lookup per source/target/select, never a linear table scan per part.
// A stale bucket terminates a probe: this frame only inserts, never deletes.
static CarLampContext *lookup_context(uint32_t context, int write) {
    if (diag_on) car_locallight_diag(CAR_LOCAL_LOOKUP, 1);
    if (!context) return NULL;
    uint64_t frame = diag_current_frame();
    if (context_frame != frame) { context_frame = frame; context_used = 0; }
    if (write && context_used >= context_room / 2 && !grow_contexts(frame)) return NULL;
    unsigned bucket = context_hash(context) & (context_room - 1);
    for (;;) {
        CarLampContext *slot = &contexts[bucket];
        if (!slot->context || slot->frame != frame) {
            if (!write) return NULL;
            ++context_used;
            *slot = (CarLampContext){.context = context, .frame = frame};
            return slot;
        }
        if (slot->context == context) {
            if (write) memset(&slot->light, 0, sizeof slot->light);
            return slot;
        }
        bucket = (bucket + 1) & (context_room - 1);
    }
}
void car_locallight_select(uint32_t context) {
    if (diag_on) car_locallight_diag(CAR_LOCAL_SELECT, car_locallight_on);
    if (!car_locallight_on) return;
    memset(&selected, 0, sizeof selected);
    CarLampContext *slot = lookup_context(context, 0);
    if (slot && slot->frame == diag_current_frame()) selected = slot->light;
}

// elRotateLightContext clones the car's world rig for every body/wheel part.
// Translate the lamp as a point, using the same inverse rotation as the rig's
// directions. Retaining its world position also handles nested part clones.
void car_locallight_clone(uint32_t target, uint32_t source, uint32_t local_world) {
    if (diag_on) car_locallight_diag(CAR_LOCAL_CLONE, car_locallight_on && target != 0);
    if (!car_locallight_on || !target) return;
    CarLampContext *from = lookup_context(source, 0);
    CarLocalLight light = {0};
    if (from && from->frame == diag_current_frame()) light = from->light;
    CarLampContext *to = lookup_context(target, 1);
    if (!to) return;
    to->light = light;
    if (!local_world || !light.lamps) return;
    for (unsigned i = 0; i < light.lamps; ++i) {
        float d[3];
        for (int k = 0; k < 3; ++k) d[k] = light.lights[i].world[k] - MF32(local_world + 48 + 4 * k);
        for (int r = 0; r < 3; ++r) {
            to->light.lights[i].position[r] = 0;
            for (int k = 0; k < 3; ++k) to->light.lights[i].position[r] += d[k] * MF32(local_world + 16 * r + 4 * k);
        }
    }
}

void f_00502030_orig(Cpu *c);
// Keep argument preservation and its register spills entirely on the On path.
__attribute__((noinline)) static void rotate_lit(Cpu *c) {
    uint32_t target = arg(c, 0), source = arg(c, 1), matrix = arg(c, 2);
    f_00502030_orig(c);
    car_locallight_clone(target, source, matrix);
}
__attribute__((noinline)) static void rotate_diag(Cpu *c) {
    car_locallight_diag(CAR_LOCAL_ROTATE, car_locallight_on);
    if (car_locallight_on) rotate_lit(c);
    else f_00502030_orig(c);
}
void f_00502030(Cpu *c) {
    if (diag_on) { rotate_diag(c); return; }
    if (!car_locallight_on) { f_00502030_orig(c); return; }
    rotate_lit(c);
}

void car_locallight_constants(float out[CAR_LOCAL_LIGHT_CONSTANTS][4]) {
    if (!car_locallight_on) return;
    memset(out[12], 0, 2 * sizeof out[0]);
    memset(out[16], 0, (CAR_LOCAL_LIGHT_CONSTANTS - 16) * sizeof out[0]);
    if (car_lamp_reflections_on) {
        out[14][3] = selected.pool_scale;
        out[15][3] = !(diag_on && postfx_look_variant("lampreflnolobe"));
    }
    // Pool records use only xy for emission. z holds exposure before lamp level.
    if (car_light_sum_on && selected.pool_scale > 0 && !(diag_on && postfx_look_variant("carsumoff")))
        out[13][2] = daynight_headlight_scale() / NIGHT_LIGHT_DIFFUSE;
    else if (diag_on && selected.pool_scale > 0 && postfx_look_variant("rolloffold"))
        out[13][2] = -1.f; // Held default-path comparison, distinct from positive summed exposure.
    for (unsigned i = 0; i < selected.lamps; ++i) {
        const CarLocalLamp *lamp = &selected.lights[i];
        if (selected.pool_scale > 0 ? !(lamp->pool.numerator > 0) : !(luma(lamp->rgb) > 0)) continue;
        unsigned index = i ? 14 + 2 * i : 12;
        memcpy(out[index], lamp->position, sizeof lamp->position);
        if (selected.pool_scale > 0) {
            out[index][3] = lamp->pool.radius2;
            out[index + 1][0] = lamp->pool.numerator;
            out[index + 1][1] = lamp->pool.soft;
        } else {
            memcpy(out[index + 1], lamp->rgb, sizeof lamp->rgb);
        }
        // First alpha gates the term; its value also bounds the shader loop.
        out[index + 1][3] = 1;
    }
    if (selected.pool_scale > 0 || light_luma(&selected) > 0) out[13][3] = selected.lamps;
}

void car_locallight_apply(uint32_t context, uint32_t position, uint32_t local_world, float level) {
    if (diag_on) car_locallight_diag(CAR_LOCAL_APPLY, car_locallight_on && context != 0);
    if (!car_locallight_on || !context) return;
    CarLampContext *slot = lookup_context(context, 1);
    if (!slot) return;
    if (!position || (diag_on && postfx_look_variant("carlightoff"))) return;
    if (!(level > 0) && !diag_on) return;
    float p[3], rows[3][3];
    for (int k = 0; k < 3; ++k) p[k] = MF32(position + 4 * k);
    if (!(level > 0)) { count(&slot->light, p, level, 0); return; }
    if (local_world)
        for (int r = 0; r < 3; ++r) for (int k = 0; k < 3; ++k) rows[r][k] = MF32(local_world + 16 * r + 4 * k);
    CarLocalLight *g = &slot->light;
    level = fminf(level, 1);
    float pool_scale = car_lamp_reflections_active() && daynight_lamps_active && headlights_night_enabled()
        ? night_light_scale(daynight_headlight_scale(), level).pool : 0;
    gather(p, local_world ? rows : NULL, pool_scale, g);
    if (!pool_scale)
        for (unsigned i = 0; i < g->lamps; ++i)
            for (int k = 0; k < 3; ++k) g->lights[i].rgb[k] *= level;
#ifdef CAR_LOCALLIGHT_BROKEN
    g->lamps = 0;
#endif
    if (diag_on && postfx_look_variant("carlightzero")) g->lamps = 0;
    if (diag_on && !postfx_look_variant("carlightzero")) count(g, p, level, light_luma(g));
}

void car_locallight_configure(void);
__attribute__((constructor)) void car_locallight_configure(void) {
    const char *e = getenv("NFS_CAR_LOCALLIGHT");
    car_locallight_on = !(e && !strcmp(e, "0"));
    e = getenv("NFS_LAMP_REFLECTIONS");
#if NFS_GAME == NFS_GAME_MW
    car_lamp_reflections_on = !(e && (!strcmp(e, "0") || !strcasecmp(e, "off")));
    e = getenv("NFS_CAR_LIGHT_SUM");
    car_light_sum_on = e && (!strcmp(e, "1") || !strcasecmp(e, "on"));
#endif
    daynight_register_car_light(car_locallight_on ? car_locallight_apply : NULL);
}

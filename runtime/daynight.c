// An optional full orbit; the original advance and blend run unchanged when Off.
#include "daynight.h"
#include "game_select.h"
#include "lighting_colour.h"
#include <math.h>

// Optional private palette; the exported tree builds with its own chosen sky.
#if __has_include("daynight_private.inc")
#include "daynight_private.inc"
#else
#define DN_SKY_R 0.025f
#define DN_SKY_G 0.045f
#define DN_SKY_B 0.075f
#define DN_SKY_BRIGHTNESS 0.0f
#define DN_ENVIRONMENT 0.15f
#endif

// Night record scale over the PC retail values (Most Wanted only): light, ambient and specular; sky and haze.
#define DN_NIGHT_LIGHT_SCALE 6.0f
#define DN_NIGHT_SKY_SCALE 1.5f
// Rain streaks keep the owner's 11-29 dim night rain: their light follows the night record at the earlier scale 3.
#define DN_RAIN_LIGHT_SCALE 3.0f

#define PI 3.14159265358979323846

double daynight_wrap(double hour) {
    if (!isfinite(hour)) return 12;
    hour = fmod(hour, 24);
    return hour < 0 ? hour + 24 : hour;
}

static float smooth(float x) {
    x = fmaxf(0, fminf(1, x));
    return x * x * (3 - 2 * x);
}

// NFS_DUSK_LOOK=0/off: one 05–07 / 17–19 ramp for sky and world, no warm twilight ambient.
static int dusk_look = 1;

// Keep the original 05–07 and 17–19 ramps for bulbs and headlight exposure.
static float lamp_night(double hour) {
    return hour < 12 ? 1 - smooth((float)((hour - 5) / 2))
                     : smooth((float)((hour - 17) / 2));
}

void daynight_sample(double hour, float azimuth, float tilt, DaynightSample *out) {
    hour = daynight_wrap(hour);
    out->phase = 0.05f + 0.9f * fmaxf(0, fminf(1, (float)((hour - 6) / 12)));
#if NFS_GAME == NFS_GAME_PRIVATE
    out->night = lamp_night(hour);
#else
    out->night = dusk_look ? smooth((float)((fabs(hour - 12) - 5) / 2.25)) : lamp_night(hour);
#endif
    double a = (hour - 12) * PI / 12;
    double s = sin(a), z = cos(a), ca = cos(azimuth), sa = sin(azimuth);
    // Rotate a unit orbit about Z, then tilt: sunrise and sunset oppose.
    out->sun[0] = (float)(ca * s - sa * sin(tilt) * z);
    out->sun[1] = (float)(sa * s + ca * sin(tilt) * z);
    out->sun[2] = (float)(cos(tilt) * z);
    out->moon = hour < 6 || hour > 18;
    for (int i = 0; i < 3; ++i) out->light[i] = out->sun[i] * (out->moon ? -1 : 1);
}

void daynight_night_record(DaynightRecord *out) {
    *out = (DaynightRecord){
        .diffuse = {0.025f, 0.035f, 0.055f},
        .ambient = {0.012f, 0.018f, 0.035f, 4},
        .specular = {0.025f, 0.035f, 0.055f},
        .environment = DN_ENVIRONMENT, .sky_brightness = DN_SKY_BRIGHTNESS,
        .sky = {DN_SKY_R, DN_SKY_G, DN_SKY_B},
        .haze = {0.012f, 0.020f, 0.045f},
        .sky_scale = 1, .haze_scale = 0.15f, .scatter = 0.05f,
        .sun_falloff = 8, .distance_scale = 1
    };
#if NFS_GAME != NFS_GAME_PRIVATE
    // Night balance: the headlight pool is 15-18x the unlit road in shown light (real 6-50x).
    for (int i = 0; i < 3; ++i) {
        out->diffuse[i] *= DN_NIGHT_LIGHT_SCALE; out->specular[i] *= DN_NIGHT_LIGHT_SCALE;
        out->ambient[i] *= DN_NIGHT_LIGHT_SCALE;
        out->sky[i] *= DN_NIGHT_SKY_SCALE; out->haze[i] *= DN_NIGHT_SKY_SCALE;
    }
#endif
}

static float mix(float day, float night, float n) {
    // Explicit endpoints avoid cancellation and preserve the unmodified block.
    return n <= 0 ? day : n >= 1 ? night : day + n * (night - day);
}

void daynight_mix(DaynightRecord *day, const DaynightRecord *night, float n) {
    for (int i = 0; i < 3; ++i) {
        day->diffuse[i] = mix(day->diffuse[i], night->diffuse[i], n);
        day->specular[i] = mix(day->specular[i], night->specular[i], n);
        day->sky[i] = mix(day->sky[i], night->sky[i], n);
        day->haze[i] = mix(day->haze[i], night->haze[i], n);
    }
    for (int i = 0; i < 4; ++i)
        day->ambient[i] = mix(day->ambient[i], night->ambient[i], n);
#define FIELD(f) day->f = mix(day->f, night->f, n)
    FIELD(environment); FIELD(sky_brightness); FIELD(sky_scale); FIELD(haze_scale);
    FIELD(scatter); FIELD(sun_falloff); FIELD(distance_scale);
#undef FIELD
}

#if NFS_GAME == NFS_GAME_MW
#include "host.h"
#include <stdlib.h>
#include <strings.h>

#define TOD_POINTER 0x009B392Cu
#define FLOW 0x00925E90u
#define REAL_DT 0x009259BCu
#define SECONDS_PER_GAME_HOUR 150.0 // 60 real minutes per full day

#define CAR_RIG 0x008F2E70u // ShaperLightsCarsInGame: the fixed rig of every in-game car

static int enabled, fixed, cars_enabled, directional_fills;
static double fixed_hour;
// Car rig scale from the last blend: sun light 0 by the sun's, fills 1-2 by the sky's luminance change.
static struct { float sun, sky, hue[3]; int ready; } car_light = {1, 1, {1, 1, 1}, 0}; // hue: the hour's ambient light, luminance 1
// Rain streak level from the last blend: the luminance change of sky + sun together (1 at the authored record).
static float rain_level = 1;
static DaynightClockDriver clock_driver;
static float clock_weight = 1;
static int lighting_refresh;
void daynight_register_clock(DaynightClockDriver driver) { clock_driver = driver; }
static DaynightCarLight car_local_light;
void daynight_register_car_light(DaynightCarLight light) { car_local_light = light; }
static struct {
    uint32_t object;
    double hour;
    float phase;
    int ready;
} clock_state;

void daynight_configure(void);
__attribute__((constructor)) void daynight_configure(void) {
    fixed = 0;
    const char *e = getenv("NFS_DAYNIGHT");
    int d65 = lighting_env_d65();
    enabled = d65 || !(e && (!strcmp(e, "0") || !strcasecmp(e, "off")));
    e = getenv("NFS_DUSK_LOOK");
    dusk_look = !(e && (!strcmp(e, "0") || !strcasecmp(e, "off")));
    e = getenv("NFS_DAYNIGHT_CARS");
    cars_enabled = enabled && !(e && (!strcmp(e, "0") || !strcasecmp(e, "off")));
    directional_fills = e && !strcasecmp(e, "directional");
    e = getenv("NFS_TEST_DAYNIGHT_HOUR");
    if (enabled && e && *e) {
        char *end;
        double h = strtod(e, &end);
        if (!*end && isfinite(h) && h >= 0 && h <= 24) {
            fixed = 1;
            fixed_hour = daynight_wrap(h);
        }
    }
}

// Car lamp level L = min(1, 2n): full from 18:00 to 06:00, 0 from 07:00 to 17:00. 1 while the clock is
// off or not driving (front end, Off), so retail lamps are unchanged.
float daynight_lamp_level(void) {
    if (!enabled || !clock_state.ready) return 1;
    return fminf(1, 2 * lamp_night(clock_state.hour));
}

// Authored world radiance has no SI calibration. Map the photometric lamps to
// its night exposure, retaining their candela, aim, inverse-square and shadows.
// This is a renderer conversion, not an increase in the physical lamp output.
// Rain streaks have authored (daytime) vertex colour and no lighting term in either platform's shader; they
// follow the scene's sky + sun luminance change, never brighter than authored. 1 while the clock is off.
float daynight_rain_level(void) {
    if (!enabled || !clock_state.ready || M32(FLOW) != 6) return 1;
    return isfinite(rain_level) ? fmaxf(0, fminf(1, rain_level)) : 1;
}

float daynight_headlight_scale(void) {
    if (!enabled || !clock_state.ready) return 1;
    return 1 + (NIGHT_LIGHT_UNIT - 1) * lamp_night(clock_state.hour);
}

static float read_float(uint32_t a) { float f; memcpy(&f, G + a, 4); return f; }
static void write_float(uint32_t a, float f) { memcpy(G + a, &f, 4); }

// Only fields actually filled by 00769580; padding and other object state survive.
static void record_io(uint32_t tod, DaynightRecord *r, int write) {
#define FIELD(offset, field) do { if (write) memcpy(G + tod + offset, &r->field, sizeof(r->field)); \
                                else memcpy(&r->field, G + tod + offset, sizeof(r->field)); } while (0)
    FIELD(0x20, diffuse); FIELD(0x30, ambient); FIELD(0x40, specular);
    FIELD(0x60, environment); FIELD(0x64, sky_brightness);
    FIELD(0x70, sky); FIELD(0x80, haze); FIELD(0x90, sky_scale);
    FIELD(0x94, haze_scale); FIELD(0x98, scatter); FIELD(0x9c, sun_falloff);
    FIELD(0xa0, distance_scale);
#undef FIELD
}

static void sample_object(uint32_t tod, DaynightSample *s) {
    daynight_sample(clock_state.hour, read_float(tod + 0xc), read_float(tod + 0x10), s);
}

int daynight_bounce_live(void) {
    return enabled && M32(FLOW) == 6 && clock_state.ready && clock_state.object;
}

static void drive(uint32_t tod) {
    float phase = read_float(tod + 8);
    int postfx_look_variant(const char *);
    int noon = diag_on && (postfx_look_variant("rtsunnoon") || postfx_look_variant("rtsunnoonmap") ||
        postfx_look_variant("rtsunnoonopen") || postfx_look_variant("rtsunnoonpan"));
    if (clock_driver) {
        uint32_t race = M32(0x0091E000u), sim = M32(0x009885E0u);
        DaynightClockInput input = {.phase = phase, .dt = lighting_refresh ? 0 : read_float(REAL_DT),
            .tilt = read_float(tod + 0x10), .azimuth = read_float(tod + 0xc), .active = 1,
            .race = race && M32(race + 0x1968) != 0,
            .race_id = race ? M32(race + 0x1968) : 0,
            .career = race ? (int)M32(race + 0x1964) : 0,
            .paused = lighting_refresh || (sim && M32(sim + 0x2c) == 4),
            .override = fixed || noon, .override_hour = noon ? 12 : fixed_hour};
        DaynightClockOutput output = {0};
        clock_driver(&input, &output);
        clock_state.hour = output.hour;
        clock_weight = output.weight;
        clock_state.object = tod;
        clock_state.ready = 1;
    } else {
        if (!clock_state.ready || clock_state.object != tod || phase != clock_state.phase) {
            // Standalone fallback when no clock provider is linked.
            clock_state.hour = 6 + 12 * (fmaxf(0.05f, fminf(0.95f, phase)) - 0.05f) / 0.9;
            clock_state.object = tod;
            clock_state.ready = 1;
        }
        float dt = read_float(REAL_DT);
        if (fixed || noon) clock_state.hour = noon ? 12 : fixed_hour;
        else if (isfinite(dt) && dt > 0)
            clock_state.hour = daynight_wrap(clock_state.hour + dt / SECONDS_PER_GAME_HOUR);
    }
    DaynightSample s;
    sample_object(tod, &s);
    clock_state.phase = s.phase;
    write_float(tod + 8, s.phase);
    M32(tod + 4) = 1; // Integer direction, never the retail endpoint reversal.
    memcpy(G + tod + 0x180, s.light, sizeof(s.light));
    write_float(tod + 0x18c, 0);
    for (int i = 0; i < 3; ++i) write_float(tod + 0x170 + 4 * i, s.light[i] * 100000);
    write_float(tod + 0x17c, 1);
}

void f_00769360_orig(Cpu *c);
void f_00769360(Cpu *c) {
    if (!enabled) { f_00769360_orig(c); return; }
    uint32_t tod = c->ecx;
    if (!tod || M32(FLOW) != 6) {
        if (clock_driver) {
            DaynightClockInput input = {0};
            DaynightClockOutput output = {0};
            clock_driver(&input, &output);
        }
        clock_state.ready = 0;
        f_00769360_orig(c);
        return;
    }
    drive(tod);
    c->esp += 4; // thiscall, no stack arguments; preserve nonvolatile registers.
}

uint32_t daynight_lighting_world(void) {
    uint32_t world = M32(TOD_POINTER);
    return enabled && clock_state.ready && clock_state.object == world &&
        M32(FLOW) == 6 ? world : 0;
}

void daynight_lighting_sample(uint32_t world, float phase) {
    if (!world) return;
    write_float(world + 8, phase);
    lighting_refresh = 1;
    drive(world);
    lighting_refresh = 0;
}

static float rgb_luma(const float *v) { return 0.2126f * v[0] + 0.7152f * v[1] + 0.0722f * v[2]; }
// Rec. 709 luminance ratio; noon (unchanged block) gives exactly 1, a dark source keeps the rig.
static float luma_ratio(const float *after, const float *before, float after_scale, float before_scale) {
    float a = (0.2126f * after[0] + 0.7152f * after[1] + 0.0722f * after[2]) * after_scale;
    float b = (0.2126f * before[0] + 0.7152f * before[1] + 0.0722f * before[2]) * before_scale;
    float r = a == b ? 1 : a / b;
    return b > 0 && isfinite(r) && r >= 0 ? r : 1;
}

// BOOT_DIAG_LOOK_AB `nightdim` (or `nightlookold`): the same frame with the earlier night light scale 3.0.
static void night_look_variant(DaynightRecord *night) {
    int postfx_look_variant(const char *);
    if (!postfx_look_variant("nightdim") && !postfx_look_variant("nightlookold")) return;
    for (int i = 0; i < 3; ++i) {
        night->diffuse[i] *= 3.0f / DN_NIGHT_LIGHT_SCALE; night->specular[i] *= 3.0f / DN_NIGHT_LIGHT_SCALE;
        night->ambient[i] *= 3.0f / DN_NIGHT_LIGHT_SCALE;
    }
}

void f_00769580_orig(Cpu *c);
void f_00769580(Cpu *c) {
    if (!enabled) { f_00769580_orig(c); return; }
    uint32_t tod = c->ecx;
    f_00769580_orig(c); // Fresh weather/low-sun mix on EVERY view, never accumulated.
    if (!tod || M32(FLOW) != 6 || !clock_state.ready || clock_state.object != tod) {
        car_light.ready = 0;
        return;
    }
    DaynightRecord before, night, after;
    record_io(tod, &before, 0);
    daynight_night_record(&night);
    if (diag_on) night_look_variant(&night);
    // Warm skylight fills the existing ambient term as the key goes below
    // the horizon. Apply to the daylight endpoint so it fades with the sky.
    after = before;
    DaynightSample s;
    sample_object(tod, &s);
    if (dusk_look && s.night > 0 && s.night < 1 && !lighting_mode_d65()) {
        float twilight = 1.4f * s.night * (2 - s.night);
        after.ambient[0] += .52f * twilight;
        after.ambient[1] += .36f * twilight;
        after.ambient[2] += .22f * twilight;
    }
    daynight_mix(&after, &night, s.night);
    for (int i = 0; i < 3; ++i) {
        after.diffuse[i] *= clock_weight;
        after.specular[i] *= clock_weight;
    }
    if (lighting_mode_d65()) {
        lighting_colour_d65(after.diffuse);
        lighting_colour_d65(after.ambient);
        lighting_colour_d65(after.specular);
    }
    record_io(tod, &after, 1);
    {
        float sa[3], sb[3];
        for (int i = 0; i < 3; ++i) {
            sa[i] = after.diffuse[i] + after.ambient[i] * after.ambient[3];
            sb[i] = before.diffuse[i] + before.ambient[i] * before.ambient[3];
        }
        rain_level = luma_ratio(sa, sb, 1, 1);
#if NFS_GAME != NFS_GAME_PRIVATE
        // Light that scales with the night record is the nightward part of the mix; take it back to scale 3.
        DaynightRecord rain_night, rain = before;
        daynight_night_record(&rain_night);
        for (int i = 0; i < 3; ++i) {
            rain_night.diffuse[i] *= DN_RAIN_LIGHT_SCALE / DN_NIGHT_LIGHT_SCALE;
            rain_night.ambient[i] *= DN_RAIN_LIGHT_SCALE / DN_NIGHT_LIGHT_SCALE;
        }
        daynight_mix(&rain, &rain_night, s.night);
        for (int i = 0; i < 3; ++i) {
            rain.diffuse[i] *= clock_weight;
            sa[i] = rain.diffuse[i] + rain.ambient[i] * rain.ambient[3];
        }
        if (lighting_mode_d65()) { lighting_colour_d65(rain.diffuse); lighting_colour_d65(rain.ambient);
            for (int i = 0; i < 3; ++i) sa[i] = rain.diffuse[i] + rain.ambient[i] * rain.ambient[3]; }
        rain_level = luma_ratio(sa, sb, 1, 1);
#endif
    }
    if (cars_enabled) {
        DaynightRecord day = before, lit = after;
        // The fixed rig sees no weather. Rebuild just its clear RGB inputs as
        // 00769580 does at zero cloud, retaining the high/low sun blend.
        if (read_float(tod + 0x160) != 0) {
            uint32_t base = tod + (M32(0x00901828u) ? 0xc0 : 0x110);
            uint32_t high = M32(base + 8), low = M32(base + 0x14 + 8);
            float t = read_float(tod + 0x164);
            for (int i = 0; i < 3; ++i) {
                uint32_t d = 0x10 + 4 * i, a = 0x20 + 4 * i;
                day.diffuse[i] = mix(read_float(high + d), read_float(low + d), t);
                day.ambient[i] = mix(read_float(high + a), read_float(low + a), t);
                lit.diffuse[i] = mix(day.diffuse[i], night.diffuse[i], s.night) * clock_weight;
                lit.ambient[i] = mix(day.ambient[i], night.ambient[i], s.night);
            }
            if (lighting_mode_d65()) {
                lighting_colour_d65(lit.diffuse);
                lighting_colour_d65(lit.ambient);
            }
        }
        car_light.sun = luma_ratio(lit.diffuse, day.diffuse, 1, 1);
        car_light.sky = luma_ratio(lit.ambient, day.ambient, lit.ambient[3], day.ambient[3]);
        float y = rgb_luma(after.ambient);
        for (int i = 0; i < 3; ++i) car_light.hue[i] = y > 0 ? after.ambient[i] / y : 1;
        car_light.ready = 1;
    }
    if (diag_on) {
        static uint64_t last;
        uint64_t now = host_ticks();
        if (!last || now - last >= 5000000000ull) {
            last = now;
            diag_event("daynight: T=%.6f phase=%.6f n=%.6f moon=%d sunZ=%.6f lightZ=%.6f "
                       "sun=%.6f,%.6f,%.6f ambient=%.6f,%.6f,%.6f*%.6f "
                       "sky=%.6f,%.6f,%.6f env=%.6f skyBrightness=%.6f "
                       "beforeSun=%.6f,%.6f,%.6f beforeAmbient=%.6f,%.6f,%.6f*%.6f",
                       clock_state.hour, s.phase, s.night, s.moon, s.sun[2], s.light[2],
                       after.diffuse[0], after.diffuse[1], after.diffuse[2],
                       after.ambient[0], after.ambient[1], after.ambient[2], after.ambient[3],
                       after.sky[0], after.sky[1], after.sky[2], after.environment, after.sky_brightness,
                       before.diffuse[0], before.diffuse[1], before.diffuse[2],
                       before.ambient[0], before.ambient[1], before.ambient[2], before.ambient[3]);
            diag_event("daynight: rest spec=%.6f,%.6f,%.6f haze=%.6f,%.6f,%.6f "
                       "scales=%.6f,%.6f,%.6f,%.6f,%.6f "
                       "beforeSpec=%.6f,%.6f,%.6f beforeSky=%.6f,%.6f,%.6f "
                       "beforeHaze=%.6f,%.6f,%.6f beforeScales=%.6f,%.6f,%.6f,%.6f,%.6f "
                       "beforeEnv=%.6f beforeSkyBrightness=%.6f",
                       after.specular[0], after.specular[1], after.specular[2],
                       after.haze[0], after.haze[1], after.haze[2],
                       after.sky_scale, after.haze_scale, after.scatter, after.sun_falloff, after.distance_scale,
                       before.specular[0], before.specular[1], before.specular[2],
                       before.sky[0], before.sky[1], before.sky[2],
                       before.haze[0], before.haze[1], before.haze[2],
                       before.sky_scale, before.haze_scale, before.scatter, before.sun_falloff, before.distance_scale,
                       before.environment, before.sky_brightness);
            if (cars_enabled)
                diag_event("daynight: cars sun=%.6f sky=%.6f", car_light.sun, car_light.sky);
        }
    }
}

// elSetupLights (cdecl: light context, rig, ...): the in-game car rig takes the hour's light strength;
// its key keeps its shipped hue. The two sky fills are blue, which the sun balances by day. At the horizon they are
// the only light on faces turned from the sky's glow, so they take the hue of the light the road gets. Context +0x10/+0x20/+0x30: light 0-2 RGB.
void f_00502130_orig(Cpu *c);
static void rig_by_hour(Cpu *c) {
    if (!cars_enabled) { f_00502130_orig(c); return; }
    uint32_t context = arg(c, 0), rig = arg(c, 1), local_world = arg(c, 3);
    f_00502130_orig(c);
    if (!context || rig != CAR_RIG || (int32_t)c->eax != 1 || !car_light.ready || !clock_state.ready ||
        M32(FLOW) != 6)
        return;
    int postfx_look_variant(const char *v);   // x360_post.m: BOOT_DIAG_LOOK_AB `carsoff`, the same frame Off
    if (diag_on && (postfx_look_variant("carsoff") || postfx_look_variant("nightold"))) return;
    // Cars build a world-space rig, then elRotateLightContext rotates it into
    // each part. Scenery can request the same rig already in local space.
    // At the horizon the sun-relative fills flip with the key. Replace their
    // directional response with uniform sky irradiance proportional to 1+N.z.
    // The VS uses sat(N.L + .1), whose spherical mean is .3. L=.1*up
    // with triple colour gives .3*(1+N.z), preserving that mean. Blend the
    // coefficients before the clamp, leaving the sun and specular alone.
    float directional = clock_weight * clock_weight;
    if (local_world || directional_fills || (diag_on && postfx_look_variant("rigold"))) directional = 1;
    float gain = 3.0f - 2.0f * directional;
    if (directional < 1.0f) {
        float scale = directional / gain;
        float up = .3f * (1.0f - directional) / gain;
        for (int light = 1; light <= 2; ++light) {
            uint32_t d = context + 0x50 + 4 * light;
            write_float(d, read_float(d) * scale);
            write_float(d + 16, read_float(d + 16) * scale);
            write_float(d + 32, read_float(d + 32) * scale + up);
        }
    }
    for (int light = 0; light < 3; ++light) {
        float f = light ? car_light.sky * gain : car_light.sun;
        int d65 = lighting_mode_d65();
        float own = light && !(diag_on && postfx_look_variant("fillblue")) ? directional : 1;
        if (f == 1 && !d65 && own == 1) continue;
        float rgb[3];
        uint32_t a = context + 0x10 + 0x10 * light;
        memcpy(rgb, G + a, sizeof rgb);
        if (d65) lighting_colour_d65(rgb);
        float y = rgb_luma(rgb);
        for (int i = 0; i < 3; ++i) write_float(a + 4 * i, mix(car_light.hue[i] * y, rgb[i], own) * f);
    }
}
__attribute__((noinline)) static void setup_local_light(Cpu *c) {
    uint32_t context = arg(c, 0), rig = arg(c, 1), position = arg(c, 2), local_world = arg(c, 3);
    rig_by_hour(c);
    // Nearby scenery lights: only while the clock drives, at its night level.
    if (enabled && clock_state.ready && rig == CAR_RIG && (int32_t)c->eax == 1 && M32(FLOW) == 6)
        car_local_light(context, position, local_world, daynight_lamp_level());
}
__attribute__((noinline)) static void setup_local_diag(Cpu *c) {
    // Count only in diagnostic runs; the rig's existing work is excluded.
    {
        uint64_t diag_current_frame(void);
        static uint64_t frame = UINT64_MAX;
        static unsigned calls, work;
        uint64_t now = diag_current_frame() + 1;
        if (now != frame) {
            if (frame != UINT64_MAX && frame % 60 == 0)
                diag_event("car_locallight_setup: frame=%llu calls=%u work=%u",
                           (unsigned long long)frame, calls, work);
            frame = now;
            calls = work = 0;
        }
        ++calls;
        work += car_local_light != NULL;
    }
    if (car_local_light) setup_local_light(c);
    else rig_by_hour(c);
}
void f_00502130(Cpu *c) {
    if (diag_on) { setup_local_diag(c); return; }
    if (!car_local_light) { rig_by_hour(c); return; }
    setup_local_light(c);
}
#endif

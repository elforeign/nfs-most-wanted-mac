// Car lamps follow the time-of-day clock. Retail lights headlights during racing; with the clock on,
// lamp level L (daynight.c) scales the car flares. L is 1 while the clock is off, so retail is untouched.
// The headlight lamp textures stay _ON: no retail car pack carries the _OFF/_GLASS_OFF textures the game
// would swap in (UpdateLightStateTextures 00737E30 never does).
#include "host.h"
#include "daynight.h"
#include <math.h>
#include <stdlib.h>
#include <strings.h>

enum {
    FLARE_RET = 0x0074323Au,            // RenderFlaresOnCar 00742950's eRenderLightFlare call
    LEFT_HEAD = 0x9DB90133u, RIGHT_HEAD = 0xD09091C6u,
    LEFT_BRAKE = 0x31A66786u, RIGHT_BRAKE = 0xBF700A79u,
};

// BOOT_DIAG: headlight flare strengths on each captured frame, before (in) and after (out) the scale.
uint64_t diag_current_frame(void);
int postfx_look_variant(const char *);
static uint64_t counted_frame = UINT64_MAX;
static int counted_shot;
static double head_in, head_out;
static unsigned head_skipped;
static void count_frame(void) {
    uint64_t frame = diag_current_frame() + 1;   // present counts the frame before capturing it
    if (frame == counted_frame) return;
    if (counted_shot)
        diag_event("daynight_carlamps: frame=%llu L=%.4f head_in=%.4f head_out=%.4f head_skipped=%u",
                   (unsigned long long)counted_frame, (double)daynight_lamp_level(), head_in, head_out,
                   head_skipped);
    counted_frame = frame;
    counted_shot = diag_shot_due(frame) != 0;
    head_in = head_out = 0;
    head_skipped = 0;
}

// eRenderLightFlare 00505380 entry (cdecl; strength is argument 4). Returns 1 when the flare is not drawn:
// the caller then returns eax 0, as retail does for a strength <= 0.
int daynight_carlamps_flare(Cpu *c) {
    if (M32(c->esp) != FLARE_RET || !arg(c, 1)) return 0;
    uint32_t hash = M32(arg(c, 1) + 8);
    if (diag_on && (hash == LEFT_BRAKE || hash == RIGHT_BRAKE) && postfx_look_variant("tailoff")) return 1;
    float level = daynight_lamp_level(), in = MF32(c->esp + 16);
    int head = hash == LEFT_HEAD || hash == RIGHT_HEAD;
    // Brake markers only while unbraked (exactly 0.5); a braked or broken lamp stays retail.
    if (!head && !((hash == LEFT_BRAKE || hash == RIGHT_BRAKE) && in == 0.5f)) return 0;
    if (diag_on && head) { count_frame(); head_in += in; head_out += in * level; head_skipped += level <= 0; }
    if (level >= 1) return 0;
    if (level <= 0) return 1;
    MF32(c->esp + 16) = in * level;
    return 0;
}

static int head_glow_enabled(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *s = getenv("NFS_HEAD_GLOW");
        enabled = !s || (strcmp(s, "0") && strcasecmp(s, "off"));
    }
    return enabled && !(diag_on && postfx_look_variant("headglowoff"));
}

// NISActivity::Load stores the scene hash at INIS+34c. Use the game's
// IntroNis01..10 table, excluding flythroughs, arrests and ending scenes.
static int grid_view(void) {
    uint32_t nis = M32(0x9885c8);
    if (!nis || M32(0x925e90) != 6 || !(daynight_headlight_scale() > 1) ||
        !head_glow_enabled() || (diag_on && postfx_look_variant("gridold"))) return 0;
    uint32_t hash = M32(nis + 0x34c);
    for (unsigned i = 0; hash && i < 10; ++i)
        if (hash == M32(0x913f3c + 12*i)) return 1;
    return 0;
}

// Retail tests ForceHeadlightsOn before it decides whether to call
// eRenderLightFlare. Scope it to the main scene through RenderVehicleFlares.
// Releasing first also covers a skipped flare pass on the preceding frame.
static int grid_forced;
int daynight_grid_lamps(int begin) {
    if (grid_forced) {
        M32(0x9b092c) = 0;
        grid_forced = 0;
    }
    if (!begin || !grid_view()) return 0;
    if (!M32(0x9b092c)) {
        M32(0x9b092c) = 1;
        grid_forced = 1;
    }
    return 1;
}

// Direct car flares only. Change the two existing depth-tested billboards at
// submission, after retail's broken-lamp, visibility and distance tests.
void daynight_head_poly(Cpu *c) {
    uint32_t view = c->ecx, marker = M32(c->ebp + 12), pose = M32(c->ebp + 16);
    uint32_t hash = M32(marker + 8), id = M32(view + 4);
    if ((hash != LEFT_HEAD && hash != RIGHT_HEAD) || (id != 1 && id != 3) ||
        M32(0x925e90) != 6 || !(daynight_headlight_scale() > 1) || !head_glow_enabled()) return;

    uint32_t cam = M32(view + 64), poly = arg(c, 0);
    float centre[3], ray[3], dot = 0, dist2 = 0, depth = 0;
    for (int j = 0; j < 3; ++j) {
        float pos = MF32(pose + 48 + 4*j), dir = 0;
        for (int k = 0; k < 3; ++k) {
            float r = MF32(pose + 16*k + 4*j);
            pos += r * MF32(marker + 16 + 4*k);
            dir += r * MF32(marker + 32 + 4*k);
        }
        centre[j] = pos;
        ray[j] = MF32(cam + 64 + 4*j) - pos;
        dist2 += ray[j] * ray[j];
        dot += ray[j] * dir;
        depth -= ray[j] * MF32(cam + 16*j + 8);
    }
    float dist = sqrtf(dist2), focal = MF32(view + 12);
    if (!(dist > .1f && depth > 0 && focal > 0 && dot > 0)) return;
    float t = fminf(1, fmaxf(0, (dot / dist - .5f) / .4f));
    int grid = id == 1 && grid_view();
    if (grid) t = fminf(1, dot / dist / .70f);
    float gain = t*t*(3 - 2*t) * MF32(c->ebp + 20);
    // The type-zero inner sprite has zero alpha. Use it for the bulb,
    // leaving the wider second sprite for glare.
    int core = !(M32(poly + 128) >> 24);
    // World-space half width with a screen-space floor. The original
    // 1.5 m camera bias can put a bulb in front of intervening geometry.
    float radius = fmaxf(.075f, 1.3f * depth / focal) * (core ? 1 : 5);
    // Close grid shots resolve the quad edges. Keep the soft edge of
    // the flare texture and narrow the halo around the lens.
    if (grid) radius = core ? .065f : .17f;
    uint32_t colour = ((uint32_t)lroundf(gain * 255) << 24) | 0xfff9ef;
    float old[3] = {0}, uv[2] = {0};
    for (int i = 0; i < 4; ++i) {
        for (int j = 0; j < 3; ++j) old[j] += .25f * MF32(poly + 16*i + 4*j);
        for (int j = 0; j < 2; ++j) uv[j] += .25f * MF32(poly + 64 + 8*i + 4*j);
    }
    float r2 = 0;
    for (int j = 0; j < 3; ++j) {
        float d = MF32(poly + 4*j) - old[j];
        r2 += d*d;
    }
    if (!(r2 > 0)) return;
    float scale = radius * sqrtf(2 / r2);
    for (int i = 0; i < 4; ++i) {
        for (int j = 0; j < 3; ++j) {
            uint32_t a = poly + 16*i + 4*j;
            MF32(a) = centre[j] + (grid ? .14f : .08f) * ray[j] / dist + (MF32(a) - old[j]) * scale;
        }
        // Sample the centre of the flare texture for the bright filament.
        if (core && !grid) for (int j = 0; j < 2; ++j) {
            uint32_t a = poly + 64 + 8*i + 4*j;
            MF32(a) = uv[j] + .08f * (MF32(a) - uv[j]);
        }
        M32(poly + 128 + 4*i) = colour;
    }
}

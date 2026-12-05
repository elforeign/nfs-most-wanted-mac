// car_shadow_defer_test.c - the waiting ray contact strips give the game-order picture with fewer shaded samples.
// One sample is rasterized through D3D9 depth, stencil and colour-mask rules, once in the game's order and once
// with car_shadow_defer.h deciding. Each case must end with the same colour, and a strip sample that a car part
// covers must never be shaded (it would trace three rays).
// Broken controls (exit 1): -DCAR_DEFER_TEST_GAME_ORDER keeps the game's order: 5 covered strip samples shaded
// instead of 0. -DCAR_DEFER_TEST_NO_STENCIL drops the stencil states: the tyre-bottom case ends 39 instead of 9.
#include "car_shadow_defer.h"
#include <stdio.h>
#include <string.h>

typedef struct { float depth; unsigned colour, stencil; } Sample;
typedef struct { int strip, blend; float depth; unsigned colour; uint32_t stencil_on, write; } Draw;

static void states(uint32_t *rs, const Draw *d) {
    memset(rs, 0, 256 * sizeof *rs);
    rs[7] = 1; rs[14] = !d->blend; rs[23] = 4; rs[52] = d->stencil_on; rs[168] = d->write;
    if (d->stencil_on) { rs[53] = rs[54] = rs[55] = 1; rs[56] = 8; rs[58] = rs[59] = 255; }
}

// Returns 1 when the sample was shaded.
static int raster(Sample *s, const Draw *d, const uint32_t *rs) {
    if (rs[52]) {
        unsigned ref = rs[57] & rs[58], held = s->stencil & rs[58];
        if (!(rs[56] == 8 || (rs[56] == 6 && ref != held))) return 0;
    }
    if (d->depth > s->depth) return 0;
    if (rs[52] && rs[55] == 3) s->stencil = (s->stencil & ~rs[59]) | (rs[57] & rs[59]);
    if (rs[14]) s->depth = d->depth;
    if (d->blend) s->colour = s->colour * 4 + d->colour;       // order-dependent
    else if (rs[168] & 7) s->colour = d->colour;
    return 1;
}

static unsigned run(const Draw *draws, int count, int defer, unsigned *strip_shaded) {
    Sample s = {.52f, 1, 0};                                   // the road
    const Draw *waiting[8];
    int pending = 0;
    uint32_t rs[256], strip_write = 0;
    for (int i = 0; i <= count; ++i) {
        int role = CAR_DEFER_FLUSH;
        if (i < count) {
            states(rs, &draws[i]);
            if (defer) role = car_shadow_defer_step(draws[i].strip, rs, draws[i].blend, pending ? strip_write : rs[168]);
            if (role == CAR_DEFER_COVER && !pending) role = 0;
        }
        if (role == CAR_DEFER_FLUSH) {
            for (int k = 0; k < pending; ++k) {
                uint32_t held[256];
                states(held, waiting[k]);
#ifndef CAR_DEFER_TEST_NO_STENCIL
                car_shadow_defer_states(held, CAR_DEFER_STRIP);
#endif
                *strip_shaded += raster(&s, waiting[k], held);
            }
            pending = 0;
            role = 0;
            if (i == count) break;
        }
        if (role == CAR_DEFER_STRIP) { if (!pending) strip_write = rs[168]; waiting[pending++] = &draws[i]; continue; }
#ifndef CAR_DEFER_TEST_NO_STENCIL
        if (role == CAR_DEFER_COVER) car_shadow_defer_states(rs, role);
#endif
        int shaded = raster(&s, &draws[i], rs);
        if (draws[i].strip) *strip_shaded += shaded;
    }
    return s.colour;
}

int main(void) {
    const Draw strip = {1, 1, .50f, 3, 0, 7}, body = {0, 0, .30f, 9, 0, 7}, tyre = {0, 0, .51f, 9, 0, 7};
    const Draw glass = {0, 1, .20f, 2, 0, 7}, depth_only = {0, 0, .30f, 9, 0, 0}, game_stencil = {0, 0, .30f, 9, 1, 7};
    const struct { const char *name; Draw draws[4]; int count, covered; } cases[] = {
        {"road", {strip, strip, strip}, 3, 0},
        {"car body over the strips", {strip, strip, strip, body}, 4, 1},
        {"tyre bottom between strip and road", {strip, tyre}, 2, 1},
        {"glass over the strip", {strip, glass}, 2, 0},
        {"body then glass", {strip, body, glass}, 3, 1},
        {"depth-only draw", {strip, depth_only}, 2, 0},
        {"the game's own stencil draw", {strip, game_stencil}, 2, 0},
    };
    int failed = 0;
    unsigned covered_shaded = 0;
    for (unsigned i = 0; i < sizeof cases / sizeof *cases; ++i) {
        unsigned game_shaded = 0, shaded = 0;
        unsigned game = run(cases[i].draws, cases[i].count, 0, &game_shaded);
#ifdef CAR_DEFER_TEST_GAME_ORDER
        unsigned waited = run(cases[i].draws, cases[i].count, 0, &shaded);
#else
        unsigned waited = run(cases[i].draws, cases[i].count, 1, &shaded);
#endif
        if (cases[i].covered) covered_shaded += shaded;
        if (game != waited || shaded > game_shaded) {
            printf("FAIL %s: colour %u vs game order %u, strip samples shaded %u vs %u\n", cases[i].name, waited, game, shaded, game_shaded);
            failed = 1;
        }
    }
    if (covered_shaded) { printf("FAIL: %u covered strip samples shaded (want 0)\n", covered_shaded); failed = 1; }
    if (!failed) printf("car_shadow_defer_test: PASS (7 cases, covered strip samples shaded 0)\n");
    return failed;
}

// MW screen sun. The test fan and first SunInfo layer share a centre.
// Keep the retail test's projected axes, trimming its corners to a disc.
#pragma once
#include <math.h>
#include <stdint.h>
#include <string.h>

enum { SUN_SIDES = 16 };
typedef struct { float x, y, z; uint32_t attrib[5]; } SunVertex;

// Screen-space quads are axis-aligned. Keep a small guard at clip edges.
static inline int sun_clipped(const SunVertex *q) {
    return (q[0].x > 1.001f && q[2].x > 1.001f) || (q[0].x < -1.001f && q[2].x < -1.001f) ||
           (q[0].y > 1.001f && q[2].y > 1.001f) || (q[0].y < -1.001f && q[2].y < -1.001f);
}

static inline uint32_t sun_disc_fan(void *dst, const void *src, uint32_t width, uint32_t height) {
    static const float cosine[SUN_SIDES] = {
        1, .92387953f, .70710678f, .38268343f, 0, -.38268343f, -.70710678f, -.92387953f,
        -1, -.92387953f, -.70710678f, -.38268343f, 0, .38268343f, .70710678f, .92387953f
    };
    SunVertex quad[4], *out = dst;
    memcpy(quad, src, sizeof quad);
    float rx = (quad[2].x - quad[0].x) * .5f, ry = (quad[2].y - quad[0].y) * .5f;
    for (unsigned i = 0; i < SUN_SIDES; ++i) {
        out[i] = quad[0]; // WHITE16X16_NOALPHA
        out[i].x += rx * (1 + cosine[i]);
        out[i].y += ry * (1 + cosine[(i + 12) % SUN_SIDES]);
        out[i].z = 1;
    }
    // N/2 * sin(2pi/N) times the two radii in framebuffer pixels.
    return (uint32_t)lroundf(2 * cosine[3] * fabsf(rx * ry) * width * height);
}

// Integrate the same coverage for the additive core and the visibility query.
// Each fan is one equal share of visibility. Place it where the world shader
// reaches that haze fraction. Clear depth passes every fan, including any
// beyond the fog clamp. 15 divides the full byte alpha exactly.
enum { SUN_LAYERS = 15 };
typedef struct { float z[SUN_LAYERS]; } SunDepths;

static inline SunDepths sun_depths(const float *projection, float x, float y,
                                  float extinction, float scale, float limit) {
    SunDepths result;
    float ray = 1;
    if (projection && projection[0] && projection[5])
        ray = sqrtf(1 + powf(x / projection[0], 2) + powf(y / projection[5], 2));
    for (int i = 0; i < SUN_LAYERS; ++i) {
        result.z[i] = 1;
        if (!projection || !(projection[14] < 0 && projection[10] >= 1 && extinction > 0 && scale > 0)) continue;
        // WORLD vs_1_1: transmission = exp(-BrBm * min(distance * FogValue, limit)).
        float optical = -log1pf(-(i + .5f) / SUN_LAYERS);
        if (optical > extinction * limit) continue;
        float distance = optical / (extinction * scale);
        // Keep foreground silhouettes opaque. Ease into the world curve
        // over the following 60 m, without a visibility jump at the cutoff.
        if (distance < 120) distance = 60 + .5f * distance;
        result.z[i] = fminf(1, projection[10] + projection[14] * ray / distance);
    }
    return result;
}

// Beyond the world fog clamp the remaining planes coincide. Combine at
// most four equal shares (two bytes of rounding on an 8-bit target).
// Keep dimmed cores separate: those smaller per-pass increments are
// sensitive to rounding in the visual treatment pass.
static inline unsigned sun_core_layers(const SunDepths *depths, const SunVertex *quad) {
    for (unsigned i = 0; i < 4; ++i)
        if ((quad[i].attrib[0] >> 24) != 255) return SUN_LAYERS;
    unsigned n = SUN_LAYERS;
    while (n > SUN_LAYERS - 3 && depths->z[n-1] == depths->z[n-2]) --n;
    return n;
}

static inline void sun_layers(SunVertex *vertices, unsigned sides, const SunDepths *depths, int n) {
    for (int i = n - 1; i >= 0; --i) {
        SunVertex *layer = vertices + i * sides;
        if (i) memcpy(layer, vertices, sides * sizeof *vertices);
        for (unsigned j = 0; j < sides; ++j) {
            layer[j].z = depths->z[i];
            if (sides == 4) {
                uint32_t colour = layer[j].attrib[0];
                unsigned shares = i == n - 1 ? SUN_LAYERS - i : 1;
                layer[j].attrib[0] = (colour & 0xffffff) | ((colour >> 24) / SUN_LAYERS * shares << 24);
            }
        }
    }
}

static inline void sun_indices(uint32_t *out, unsigned sides, unsigned layers) {
    for (unsigned i = 0; i < layers; ++i)
        for (unsigned j = 1; j + 1 < sides; ++j) {
            unsigned base = i * sides;
            *out++ = base;
            *out++ = base + j;
            *out++ = base + j + 1;
        }
}

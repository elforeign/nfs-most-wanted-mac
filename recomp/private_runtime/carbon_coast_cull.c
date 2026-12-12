/* Extend Carbon's native precull onto the Palmont approach of the coast link.
 * The bridge crosses cells with empty masks. Every sightline to a culled
 * instance must pass through the covered shoreline strip where Carbon's
 * native precull already hides that instance. */
#include "host.h"
#include <math.h>
#include <stdlib.h>
#include <strings.h>

enum {
    VIEW_COUNT = 0x3c0, VIEW_STRIDE = 0x50, CAMERA_EYE = 0x20, CAMERA_CELL = 0x44,
    LIST_BEGIN = 8, LIST_END = 12, LIST_STRIDE = 12, MAX_LIST = 5000,
    SCENERY_TABLE = 0xb69d3c, PRECULL_EXCEPTIONS = 0xb690c8, COAST_DECK = 1900,
    INSTANCE_STRIDE = 96, MASK_STRIDE = 128, CELL_SHIFT = 5,
};

static const unsigned shore_scenes[] = {911, 912, 913, 924, 925, 927, 928, 934, 935, 938, 1405, 1406, 1423};
#define SHORE_SCENE_COUNT (sizeof shore_scenes / sizeof *shore_scenes)

static const float shore_x = 3140.f;
static const float box_margin = .3f;
typedef struct { float x, y, z; } Point;
typedef struct { uint32_t begin, end, masks, mask_count; } Scenery;

static Point point_at(uint32_t address) {
    return (Point){MF32(address), MF32(address + 4), MF32(address + 8)};
}

static uint32_t loaded_scenery(unsigned number) {
    uint32_t slot = M32(SCENERY_TABLE + 4 * number);
    uint32_t scenery = slot ? M32(slot + 4) : 0;
    return scenery && M32(scenery + 12) == number ? scenery : 0;
}

static unsigned loaded_shore_scenery(Scenery out[SHORE_SCENE_COUNT]) {
    unsigned count = 0;
    for (unsigned i = 0; i < SHORE_SCENE_COUNT; ++i) {
        uint32_t scene = loaded_scenery(shore_scenes[i]);
        if (!scene) continue;
        uint32_t begin = M32(scene + 0x20), instances = M32(scene + 0x24);
        uint32_t masks = M32(scene + 0x34), mask_count = M32(scene + 0x38);
        if (begin && instances && instances <= (UINT32_MAX - begin) / INSTANCE_STRIDE &&
            masks && mask_count <= (UINT32_MAX - masks) / MASK_STRIDE)
            out[count++] = (Scenery){begin, begin + instances * INSTANCE_STRIDE, masks, mask_count};
    }
    return count;
}

/* The minimum and maximum X of the box bound the two perspective scales.
 * Project both Y and Z extrema with both scales, including a silhouette margin. */
static int shore_footprint(Point eye, Point lo, Point hi, int *first_cell, int *last_cell) {
    if (!(lo.x > shore_x + box_margin && lo.x <= hi.x && lo.y <= hi.y && lo.z <= hi.z))
        return 0;
    const float near = (shore_x - eye.x) / (lo.x - box_margin - eye.x);
    const float far = (shore_x - eye.x) / (hi.x + box_margin - eye.x);
    float y0 = eye.y + fminf(near * (lo.y - box_margin - eye.y), far * (lo.y - box_margin - eye.y));
    float y1 = eye.y + fmaxf(near * (hi.y + box_margin - eye.y), far * (hi.y + box_margin - eye.y));
    float z0 = eye.z + fminf(near * (lo.z - box_margin - eye.z), far * (lo.z - box_margin - eye.z));
    float z1 = eye.z + fmaxf(near * (hi.z + box_margin - eye.z), far * (hi.z + box_margin - eye.z));
    /* Keep the sightlines at native chase-camera height within the shore strip. */
    if (!(y0 >= -1726.f && y1 <= -1636.f && z0 >= 9.f && z1 <= 17.f))
        return 0;
    *first_cell = (int)(y0 - 1.f) >> CELL_SHIFT;
    *last_cell = (int)(y1 + 1.f) >> CELL_SHIFT;
    return 1;
}

static int hidden_at_shore(uint32_t instance, Point eye, const Scenery *scenes, unsigned count) {
    if (!instance || (M32(instance + 12) & (0x100u | 0x400u | 0x4000u | 0x800000u)))
        return 0;
    int first, last;
    if (!shore_footprint(eye, point_at(instance), point_at(instance + 16), &first, &last))
        return 0;
    for (unsigned i = 0; i < count; ++i) {
        Scenery scene = scenes[i];
        if (instance < scene.begin || instance >= scene.end) continue;
        unsigned selector = M16(instance + 0x1c);
        if (selector >= scene.mask_count) return 0;
        uint32_t mask = scene.masks + selector * MASK_STRIDE;
        const unsigned x = (unsigned)shore_x >> CELL_SHIFT;
        for (int y = first; y <= last; ++y) {
            unsigned cell = ((unsigned)y & 31u) * 32 + (x & 31u);
            unsigned exception = ((unsigned)y & 127u) * 128 + (x & 127u);
            if ((M8(PRECULL_EXCEPTIONS + (exception >> 3)) & (1u << (exception & 7u))) ||
                !(M8(mask + (cell >> 3)) & (1u << (cell & 7u))))
                return 0;
        }
        return 1;
    }
    return 0;
}

static void cull_at_shore(uint32_t view) {
    Point eye = point_at(view + CAMERA_EYE);
    /* In the seaward bridge strip, short of the first covered native cell. */
    if (!(eye.x >= 3010.f && eye.x < 3136.f && eye.z > 0.f && eye.z < 36.f &&
          fabsf(eye.y - (-1735.2f + (eye.x - 2984.8f) * .367f)) < 22.f))
        return;
    if ((int32_t)M32(view + CAMERA_CELL) < 0) return;
    uint32_t begin = M32(view + LIST_BEGIN), end = M32(view + LIST_END);
    if (!begin || end <= begin || (end - begin) % LIST_STRIDE || (end - begin) / LIST_STRIDE > MAX_LIST)
        return;
    Scenery scenes[SHORE_SCENE_COUNT];
    unsigned count = loaded_shore_scenery(scenes);
    if (!count) return;
    uint32_t dst = begin;
    for (uint32_t src = begin; src < end; src += LIST_STRIDE) {
        if (hidden_at_shore(M32(src + 8), eye, scenes, count)) continue;
        if (dst != src) memcpy(G + dst, G + src, LIST_STRIDE);
        dst += LIST_STRIDE;
    }
    M32(view + LIST_END) = dst;
}

static int coast_cull_enabled(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *value = getenv("NFS_CARBON_COAST_CULL");
        const char *overlay = getenv("NFS_CARBON_TRACK_OVERLAY");
        enabled = overlay && *overlay && !(value && (!strcmp(value, "0") || !strcasecmp(value, "off")));
    }
    return enabled;
}

void carbon_coast_cull(Cpu *c, void (*original)(Cpu *)) {
    uint32_t context = c->ecx;
    original(c);
    if (!coast_cull_enabled() || !loaded_scenery(COAST_DECK)) return;
    unsigned count = M32(context + VIEW_COUNT);
    if (count > 12) return;
    for (unsigned i = 0; i < count; ++i) {
        uint32_t view = context + i * VIEW_STRIDE;
        uint32_t descriptor = M32(view);
        if (descriptor && M32(descriptor + 8) == 1) {
            cull_at_shore(view);
            return;
        }
    }
}

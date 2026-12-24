// Streamed MW point lights and street-flare placement from the retail track.
#include "host.h"
#include "auxlights.h"
#include "daynight_lamps.h"
#include "night_lamps.h"
#include "x360audio.h"
#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef X360LC_09C0DE10_C255
#if __has_include("gen/x360_shader_lits.inc")
#include "gen/x360_shader_lits.inc"   // the scenery light shader's constants, from the player's files
#endif
#endif

unsigned materials_aux_serial(void);
int materials_aux_section(unsigned slot, uint32_t *id, uint32_t *instances, uint32_t *count);

static NightLamp *lamps;
static unsigned lamp_count, lamp_room, misplaced, serial_seen, street_count;
static uint32_t packs_seen;

#define FLARE_PACKS 0x0091757Cu   // list of loaded flare packs (LoaderLights 00501A10 links, 00501BF0 unlinks)
#define STREET_RADIUS 22.f
static const float street_rgb[3] = {182 / 255.f, 215 / 255.f, 240 / 255.f};
static int built, aux_seen;

// AssignOverrides (00728850) mirrors the override flags into each loaded
// instance. The bulb's section and ordinal identify that exact placement.
typedef struct {
    uint32_t instances;
    unsigned bytes;
    uint8_t *down;
} LampSection;
static LampSection lamp_sections[4096];
void night_lamps_bind(uint32_t section, uint32_t instances) {
    free(lamp_sections[section].down);
    lamp_sections[section] = (LampSection){.instances = instances};
    built = 0;
}

// The static scenery override can clear just 20 ticks after a hit, with
// the fallen pole still on the road. Keep the bulb off through this pass.
// Test the instance bounds against the pool selection range, including
// behind the camera (the mirror and car paint use the same fixtures).
static int in_lamp_range(uint32_t instance) {
    for (uint32_t view = 0x919650; view <= 0x9196c0; view += 0x70) {
        uint32_t camera = M32(view + 0x40);
        if (!camera) continue;
        float d2 = 0;
        for (int k = 0; k < 3; ++k) {
            float eye = MF32(camera + 0x40 + 4*k);
            float d = fmaxf(0, fmaxf(MF32(instance + 4*k) - eye, eye - MF32(instance + 12 + 4*k)));
            d2 += d*d;
        }
        if (d2 < 40000.f) return 1;
    }
    return 0;
}

int night_lamps_disabled(uint32_t fixture) {
    unsigned ordinal = fixture & 0xffff;
    LampSection *section = &lamp_sections[fixture >> 16];
    if (!section->instances || !ordinal) return 0;
    uint32_t instance = section->instances + (ordinal - 1) * 64;
    unsigned byte = ordinal / 8, bit = 1u << (ordinal % 8);
    int hit = M16(instance + 0x18) & 0x10;
    if (byte < section->bytes && (section->down[byte] & bit)) {
        if (hit || in_lamp_range(instance)) return 1;
        section->down[byte] &= ~bit;
    } else if (hit) {
        if (byte >= section->bytes) {
            uint8_t *grown = realloc(section->down, byte + 1);
            if (!grown) return 1;
            memset(grown + section->bytes, 0, byte + 1 - section->bytes);
            section->down = grown;
            section->bytes = byte + 1;
        }
        section->down[byte] |= bit;
    }
    return hit != 0;
}

static void add(const NightLamp *lamp) {
    // The same world light is listed by every scenery instance it lights: keep one of each.
    for (unsigned k = 0; k < lamp_count; ++k) {
        NightLamp *o = &lamps[k];
        if (fabsf(o->position[0] - lamp->position[0]) < .05f && fabsf(o->position[1] - lamp->position[1]) < .05f &&
            fabsf(o->position[2] - lamp->position[2]) < .05f && o->radius == lamp->radius &&
            o->gain == lamp->gain && o->soft == lamp->soft && !memcmp(o->rgb, lamp->rgb, sizeof o->rgb)) {
            if (!o->fixture) o->fixture = lamp->fixture;
            return;
        }
    }
    if (lamp_count == lamp_room) {
        NightLamp *grown = realloc(lamps, (lamp_room ? lamp_room * 2 : 256) * sizeof *lamps);
        if (!grown) return;
        lamps = grown;
        lamp_room = lamp_room ? lamp_room * 2 : 256;
    }
    lamps[lamp_count++] = *lamp;
}

// One 64-byte scenery instance: bounds +0, flags +0x18, position +0x20, 3x3 basis (int16 / 8192) +0x2c; flag
// 0x200 = no transform (SceneryInstance::GetMatrix 006BEEB0, as materials.m reads it for the scenery draw).
static void instance_lights(uint32_t id, uint32_t instance) {
    const AuxLightContext *context = auxlights_find(id, G + instance);
    if (!context) return;
    float m[4][3] = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {0, 0, 0}}, bounds[6];
    if (!(M32(instance + 0x18) & 0x200)) {
        int16_t basis[9];
        memcpy(basis, G + instance + 0x2c, sizeof basis);
        for (int r = 0; r < 3; ++r) for (int k = 0; k < 3; ++k) m[r][k] = basis[r * 3 + k] / 8192.f;
        memcpy(m[3], G + instance + 0x20, 12);
    }
    memcpy(bounds, G + instance, sizeof bounds);
    // The shader weights a light's green and blue by its constant's x and y (red by 1).
    static float tint[3] = {1, 1, 1};
    static int tint_read;
    if (!tint_read) {
        tint_read = 1;
#ifdef X360LC_09C0DE10_C255
        float g, b;
        if (sscanf(X360LC_09C0DE10_C255, "float4(%f,%f", &g, &b) == 2 && g >= 0 && g <= 1 && b >= 0 && b <= 1) {
            tint[1] = g;
            tint[2] = b;
        }
#endif
    }
    for (unsigned j = 0; j < context->count; ++j) {
        const AuxLight *l = &context->lights[j];
        NightLamp lamp = {.radius = l->radius, .rgb = {l->rgb[0] * tint[0], l->rgb[1] * tint[1], l->rgb[2] * tint[2]},
                     .gain = 3 * context->lights[0].intensity, .soft = l->intensity};
        int ok = isfinite(lamp.radius) && lamp.radius > 0 && isfinite(lamp.gain) && lamp.gain > 0 &&
                 isfinite(lamp.soft) && lamp.soft > 0;
        float gap = 0;
        for (int k = 0; k < 3; ++k) {
            lamp.position[k] = m[3][k] + l->position[0] * m[0][k] + l->position[1] * m[1][k] + l->position[2] * m[2][k];
            ok &= isfinite(lamp.position[k]) && isfinite(lamp.rgb[k]) && lamp.rgb[k] >= 0;
            float d = fmaxf(bounds[k] - lamp.position[k], fmaxf(0, lamp.position[k] - bounds[k + 3]));
            gap += d * d;
        }
        // A light further than four radii from its own instance is in the wrong space (auxlights_local's bound).
        if (ok && !(gap <= 16 * lamp.radius * lamp.radius)) { ++misplaced; ok = 0; }
        if (ok) add(&lamp);
    }
}

// Changes whenever a flare pack is linked or unlinked.
static uint32_t pack_signature(void) {
    uint32_t signature = 0, n = 0;
    for (uint32_t pack = M32(FLARE_PACKS); pack && pack != FLARE_PACKS && n < 1024; pack = M32(pack), ++n)
        signature = signature * 31 + pack;
    return signature + n;
}

// Pack header: flare count +0x50, flare list head +0x58; flare: position +0x10, type +0x2c (13 = lamp post).
static void street_lamps(void) {
    unsigned packs = 0;
    for (uint32_t pack = M32(FLARE_PACKS); pack && pack != FLARE_PACKS && packs < 1024; pack = M32(pack), ++packs) {
        uint32_t head = pack + 0x58, left = M16(pack + 0x50);
        for (uint32_t flare = M32(head); flare && flare != head && left; flare = M32(flare), --left) {
            if (M8(flare + 0x2c) != 13) continue;
            NightLamp lamp = {.radius = STREET_RADIUS, .rgb = {street_rgb[0], street_rgb[1], street_rgb[2]}};
            int ok = 1;
            for (int k = 0; k < 3; ++k) ok &= isfinite(lamp.position[k] = MF32(flare + 0x10 + 4 * k));
            if (!ok) continue;
            lamp.fixture = daynight_lamps_fixture(pack, flare);
            unsigned before = lamp_count;
            add(&lamp);
            street_count += lamp_count - before;
        }
    }
}

static int refresh(void) {
    uint32_t packs = pack_signature();
    int aux = auxlights_enabled();
    if (built && serial_seen == materials_aux_serial() && packs_seen == packs && aux_seen == aux) return 0;
    aux_seen = aux;
    serial_seen = materials_aux_serial();
    packs_seen = packs;
    built = 1;
    lamp_count = misplaced = street_count = 0;
    unsigned sections = 0;
    for (unsigned slot = 0; slot < 1024; ++slot) {
        uint32_t id, instances, count;
        if (!aux || !materials_aux_section(slot, &id, &instances, &count) || count > 65536) continue;
        ++sections;
        for (uint32_t i = 0; i < count; ++i) instance_lights(id, instances + i * 64);
    }
    street_lamps();
    static unsigned reported = UINT32_MAX;
    if (diag_on && lamp_count != reported)
        diag_event("night_lamps: sections=%u lamps=%u street=%u misplaced=%u", sections, reported = lamp_count,
                   street_count, misplaced);
    return 1;
}

const NightLamp *night_lamps_current(unsigned *count) {
    static unsigned active;
    static uint64_t frame = UINT64_MAX;
    static NightLamp *visible;
    static unsigned capacity;
    int changed = refresh();
    if (!street_count) { *count = lamp_count; return lamps; }
    if (changed || frame != perf_nframes) {
        frame = perf_nframes;
        // Preserve selection order at the car light cap. Only copy the
        // list when a loaded fixture is actually disabled.
        unsigned i = lamp_count - street_count;
        while (i < lamp_count && !night_lamps_disabled(lamps[i].fixture)) ++i;
        active = lamp_count;
        if (i < lamp_count) {
            if (capacity < lamp_count) {
                NightLamp *grown = realloc(visible, lamp_room * sizeof *visible);
                if (!grown) { *count = lamp_count; return lamps; }
                visible = grown;
                capacity = lamp_room;
            }
            memcpy(visible, lamps, i * sizeof *visible);
            active = i;
            while (++i < lamp_count)
                if (!night_lamps_disabled(lamps[i].fixture)) visible[active++] = lamps[i];
        }
    }
    *count = active;
    return active == lamp_count ? lamps : visible;
}

// The PC stream stores solid and mesh chunks uncompressed. Keep only lamp
// heads after reading them; the mapped archive and all vertex data are released.
typedef struct { uint32_t key; float point[3]; } LampHead;
static LampHead *heads;
static size_t head_count, head_capacity;

typedef struct { const uint8_t *data, *end; } Bytes;

static uint32_t read_u32(const uint8_t *p) {
    uint32_t value;
    memcpy(&value, p, sizeof value);
    return value;
}

static int next_chunk(Bytes *range, uint32_t *type, Bytes *body) {
    if (range->end - range->data < 8) return 0;
    uint32_t size = read_u32(range->data + 4);
    if (size > (size_t)(range->end - range->data - 8)) return 0;
    *type = read_u32(range->data);
    *body = (Bytes){range->data + 8, range->data + 8 + size};
    range->data = body->end;
    return 1;
}

static Bytes aligned_bytes(Bytes body, unsigned alignment) {
    size_t padding = -(uintptr_t)body.data & (alignment - 1);
    if (padding > (size_t)(body.end - body.data)) return (Bytes){0};
    body.data += padding;
    return body;
}

static int name_has(Bytes name, const char *term) {
    const uint8_t *end = memchr(name.data, 0, name.end - name.data);
    if (!end) end = name.end;
    size_t n = strlen(term);
    for (const uint8_t *p = name.data; (size_t)(end - p) >= n; ++p)
        if (!strncasecmp((const char *)p, term, n)) return 1;
    return 0;
}

int night_lamps_fixture_name(const void *data, size_t size) {
    const uint8_t *start = data;
    Bytes name = {start, start + size};
    return name_has(name, "streetlight") || name_has(name, "lightpost") ||
           name_has(name, "lightpole") || name_has(name, "parklamp") ||
           name_has(name, "ironlampstanding");
}

static int bulb_name(Bytes name) {
    return name_has(name, "bright") || name_has(name, "storelit")
        || name_has(name, "obj_light_") || name_has(name, "obj_lightglobe_")
        || name_has(name, "obj_lgt_");
}

typedef struct { float lo[3], hi[3]; } Bounds;

static void expand(Bounds *b, const float p[3]) {
    for (int k = 0; k < 3; ++k) {
        b->lo[k] = fminf(b->lo[k], p[k]);
        b->hi[k] = fmaxf(b->hi[k], p[k]);
    }
}

static void centre(const Bounds *b, float p[3]) {
    for (int k = 0; k < 3; ++k) p[k] = .5f * b->lo[k] + .5f * b->hi[k];
}

static const Bounds empty_bounds = {{INFINITY, INFINITY, INFINITY}, {-INFINITY, -INFINITY, -INFINITY}};
enum { WORLD_VERTEX = 36, WORLD_MATERIAL = 104 };

static void vertex_at(Bytes vertices, unsigned i, float p[3]) {
    memcpy(p, vertices.data + i * WORLD_VERTEX, 3 * sizeof *p);
}

static int compare_float(const void *a, const void *b) {
    float x = *(const float *)a, y = *(const float *)b;
    return (x > y) - (x < y);
}

// c1_world --street-lamps: upper half, outermost 25 cm around the pole's
// median XY measured from the lowest fifth of the vertices.
static int arm_end(Bytes vertices, unsigned count, const Bounds *bounds, float point[3]) {
    float *base = malloc(2 * count * sizeof *base);
    if (!base) return 0;
    float cutoff = bounds->lo[2] + .2f * (bounds->hi[2] - bounds->lo[2]);
    float middle = .5f * (bounds->lo[2] + bounds->hi[2]);
    unsigned n = 0;
    for (unsigned i = 0; i < count; ++i) {
        float p[3];
        vertex_at(vertices, i, p);
        if (p[2] <= cutoff) { base[n] = p[0]; base[count + n++] = p[1]; }
    }
    float pole[2];
    for (unsigned k = 0; k < 2; ++k) {
        float *axis = base + k * count;
        qsort(axis, n, sizeof *axis, compare_float);
        pole[k] = .5f * (axis[(n - 1) / 2] + axis[n / 2]);
    }
    free(base);
    float radius = 0;
    for (unsigned i = 0; i < count; ++i) {
        float p[3];
        vertex_at(vertices, i, p);
        if (p[2] >= middle) radius = fmaxf(radius, hypotf(p[0] - pole[0], p[1] - pole[1]));
    }
    Bounds tip = empty_bounds;
    for (unsigned i = 0; i < count; ++i) {
        float p[3];
        vertex_at(vertices, i, p);
        if (p[2] >= middle && hypotf(p[0] - pole[0], p[1] - pole[1]) >= radius - .25f) expand(&tip, p);
    }
    centre(&tip, point);
    return isfinite(point[0]) && isfinite(point[1]) && isfinite(point[2]);
}

static int mesh_head(Bytes mesh, float point[3]) {
    Bytes info = {0}, materials = {0}, vertices = {0}, body, children = mesh;
    uint32_t type;
    while (next_chunk(&children, &type, &body)) {
        if (type == 0x134900) info = aligned_bytes(body, 16);
        if (type == 0x134b02) materials = aligned_bytes(body, 16);
        if (type == 0x134b01) {
            if (vertices.data) return 0;
            vertices = aligned_bytes(body, 128);
        }
    }
    // Rockport lamp solids use a single world vertex group (effect 0).
    if (children.data != children.end || !info.data || info.end - info.data != 48 ||
        !materials.data || !vertices.data || read_u32(info.data + 24) != 1) return 0;
    uint32_t draws = read_u32(info.data + 16);
    size_t bytes = vertices.end - vertices.data;
    if ((size_t)(materials.end - materials.data) != (uint64_t)draws * WORLD_MATERIAL ||
        bytes % WORLD_VERTEX || bytes / WORLD_VERTEX > UINT16_MAX) return 0;
    unsigned count = (unsigned)(bytes / WORLD_VERTEX), used = 0, draw = 0;
    Bounds whole = empty_bounds, glass = empty_bounds;
    while (next_chunk(&mesh, &type, &body)) {
        if (type != 0x134c02) continue;
        if (draw == draws) return 0;
        const uint8_t *material = materials.data + draw++ * WORLD_MATERIAL;
        uint32_t n = read_u32(material + 60);
        if (read_u32(material + 48) != 0 || !n || n > count - used) return 0;
        int luminous = bulb_name(body);
        for (unsigned i = 0; i < n; ++i) {
            float p[3];
            vertex_at(vertices, used++, p);
            for (int k = 0; k < 3; ++k) if (!isfinite(p[k]) || fabsf(p[k]) > 100000.f) return 0;
            expand(&whole, p);
            if (luminous) expand(&glass, p);
        }
    }
    if (!used || used != count || draw != draws) return 0;
    if (!isfinite(glass.lo[0])) return arm_end(vertices, count, &whole, point);
    centre(&glass, point);
    return 1;
}

static const LampHead *find_head(uint32_t key) {
    if (key)
        for (size_t i = 0; i < head_count; ++i) if (heads[i].key == key) return &heads[i];
    return NULL;
}

static void read_solid(Bytes solid) {
    Bytes header = {0}, mesh = {0}, body;
    uint32_t type;
    while (next_chunk(&solid, &type, &body)) {
        if (type == 0x134011) header = aligned_bytes(body, 16);
        if (type == 0x80134100u) mesh = body;
    }
    if (solid.data != solid.end || !header.data || header.end - header.data <= 160 || !mesh.data ||
        (read_u32(header.data + 12) & 0xffff) != 22 ||
        !night_lamps_fixture_name(header.data + 160, header.end - header.data - 160)) return;
    LampHead head = {.key = read_u32(header.data + 16)};
    if (!head.key || find_head(head.key) || !mesh_head(mesh, head.point)) return;
    if (head_count == head_capacity) {
        size_t capacity = head_capacity ? 2 * head_capacity : 64;
        LampHead *grown = realloc(heads, capacity * sizeof *heads);
        if (!grown) return;
        heads = grown;
        head_capacity = capacity;
    }
    heads[head_count++] = head;
}

size_t night_lamps_load_heads(void) {
    char path[4096];
    if (!game_dir || !x360audio_case_find(game_dir, "TRACKS/STREAML2RA.BUN", path, sizeof path)) return 0;
    int fd = open(path, O_RDONLY);
    if (fd < 0) return 0;
    struct stat info;
    size_t size = fstat(fd, &info) == 0 && S_ISREG(info.st_mode) && info.st_size > 0 &&
                  info.st_size <= UINT32_MAX ? (size_t)info.st_size : 0;
    const uint8_t *data = size ? mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0) : MAP_FAILED;
    close(fd);
    if (data == MAP_FAILED) return 0;

    Bytes file = {data, data + size}, body;
    uint32_t type;
    while (next_chunk(&file, &type, &body)) {
        if (type != 0x80134000u) continue;
        Bytes solid;
        while (next_chunk(&body, &type, &solid))
            if (type == 0x80134010u) read_solid(solid);
    }
    munmap((void *)data, size);
    return head_count;
}

static int place_head(uint32_t model, uint32_t instance, float point[3]) {
    const LampHead *head = NULL;
    for (unsigned lod = 0; lod < 4 && !head; ++lod) head = find_head(M32(model + 24 + lod * 4));
    if (!head) return 0;
    // In MW the mesh positions are already relative to the solid pivot.
    // The combined-world recipe adds the pivot only for Carbon's marker reader.
    if (M32(instance + 0x18) & 0x200) {
        memcpy(point, head->point, sizeof head->point);
    } else {
        int16_t basis[9];
        memcpy(basis, G + instance + 0x2c, sizeof basis);
        for (int k = 0; k < 3; ++k) {
            point[k] = MF32(instance + 32 + 4 * k);
            for (int r = 0; r < 3; ++r) point[k] += head->point[r] * (basis[3 * r + k] / 8192.f);
        }
    }
    return isfinite(point[0]) && isfinite(point[1]) && isfinite(point[2]);
}

uint32_t night_lamps_scenery_pack(uint32_t header, uint32_t *size, uint16_t **ordinals) {
    uint32_t models = M32(header + 0x18), model_count = M32(header + 0x1c);
    uint32_t instances = M32(header + 0x20), count = M32(header + 0x24);
    if (!models || !instances || !count || count > UINT16_MAX || model_count > UINT16_MAX) return 0;

    uint64_t start = diag_on ? host_ticks() : 0;
    typedef struct { float point[3]; uint16_t ordinal; } BulbPlacement;
    BulbPlacement *bulbs = NULL;
    unsigned n = 0;
    Bounds extent = empty_bounds;
    for (unsigned i = 0; i < count; ++i) {
        uint32_t instance = instances + 64 * i, index = M16(instance + 62);
        if (index >= model_count) continue;
        uint32_t model = models + 72 * index;
        if (!night_lamps_fixture_name(G + model, 24)) continue;
        float point[3];
        if (!place_head(model, instance, point)) continue;
        if (!bulbs) {
            bulbs = malloc(count * sizeof *bulbs);
            if (!bulbs) return 0;
        }
        memcpy(bulbs[n].point, point, sizeof point);
        bulbs[n++].ordinal = (uint16_t)i;
        expand(&extent, point);
        for (int k = 0; k < 2; ++k) {
            float bound[3];
            memcpy(bound, G + instance + k * 12, sizeof bound);
            expand(&extent, bound);
        }
    }
    if (!n) return 0;

    // LoaderLights initializes the list links and the section user-info binding.
    // Each subchunk begins at a 16-byte boundary after alignment padding.
    uint32_t bytes = NIGHT_LAMP_FIRST_FLARE + NIGHT_LAMP_FLARE_STRIDE * n;
    uint32_t guest = gmalloc_try(bytes);
    if (guest) {
        uint16_t *owners = malloc(n * sizeof *owners);
        memset(G + guest, 0, bytes);
        M32(guest) = 0x80135100u; M32(guest + 4) = bytes - 8;
        M32(guest + 8) = 0x135101; M32(guest + 12) = 96;
        M32(guest + 16 + 8) = 3;
        memcpy(G + guest + 16 + 0x30, extent.lo, sizeof extent.lo);
        memcpy(G + guest + 16 + 0x40, extent.hi, sizeof extent.hi);
        M16(guest + 16 + 0x50) = n;
        M32(guest + 16 + 0x54) = M32(header + 0xc);
        M32(guest + 112) = 0x135102; M32(guest + 116) = 8 + NIGHT_LAMP_FLARE_STRIDE * n;
        memset(G + guest + 120, 0x11, 8);
        for (unsigned i = 0; i < n; ++i) {
            uint32_t flare = guest + NIGHT_LAMP_FIRST_FLARE + NIGHT_LAMP_FLARE_STRIDE * i;
            memcpy(G + flare + 0x10, bulbs[i].point, sizeof bulbs[i].point);
            if (owners) owners[i] = bulbs[i].ordinal;
            MF32(flare + 0x1c) = 999.f;
            M8(flare + 0x2c) = 13;
        }
        *size = bytes;
        *ordinals = owners;
        if (diag_on) diag_event("night_lamps: section=%u bulbs=%u placement_ms=%.3f",
                               M32(header + 0xc), n, (host_ticks() - start) / 1e6);
    }
    free(bulbs);
    return guest;
}

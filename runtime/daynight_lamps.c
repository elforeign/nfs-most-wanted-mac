// Native section flare links and submission for the streamed night lights.
#include "daynight_lamps.h"
#include "daynight.h"
#include "night_lamps.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct { uint32_t section, offset, size; } LampPack;
#if !defined(NFS_PUBLIC) && __has_include("daynight_lamps_private.inc")
#include "daynight_lamps_private.inc"
#else
static const unsigned char lamp_bytes[] = {0};
static const LampPack lamp_packs[] = {{0,0,0}};
#define LAMP_PACK_COUNT 0
#endif

// AllocateUserInfo 007299e0 shares the scenery slot, adding one reference.
// LoaderLights 00501a10 owns the list links and +8 user-info binding; its
// UnloaderLights 00501bf0 clears them before the scenery slot is released.
enum { SECTION_LIMIT = 2800 };
typedef struct {
    uint32_t guest, owner, size, section;
    uint64_t seen;
    uint16_t *ordinals;
} LoadedPack;
void night_lamps_bind(uint32_t section, uint32_t instances);
int night_lamps_disabled(uint32_t fixture);

static LoadedPack loaded[SECTION_LIMIT];
static uint32_t scenery_load, scenery_unload, load_wrapper, unload_wrapper;
static unsigned loaded_count, held, loads;
int daynight_lamps_active;

static pthread_t lamp_scan_thread;
static int lamp_scan_started;
static size_t lamp_meshes;
static uint64_t lamp_scan_ns;

static void *scan_lamp_heads(void *unused) {
    (void)unused;
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    lamp_meshes = night_lamps_load_heads();
    lamp_scan_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
    return NULL;
}

void daynight_lamps_prewarm(void) {
    const char *value = getenv("NFS_DAYNIGHT_LAMPS");
    daynight_lamps_active = !value || (strcmp(value, "0") && strcasecmp(value, "off"));
    if (daynight_lamps_active)
        lamp_scan_started = pthread_create(&lamp_scan_thread, NULL, scan_lamp_heads, NULL) == 0;
}

void daynight_lamps_wait(void) {
    if (!daynight_lamps_active) return;
    if (lamp_scan_started) pthread_join(lamp_scan_thread, NULL);
    else scan_lamp_heads(NULL);                                                             
    if (diag_on) diag_event("night_lamps: meshes=%zu scan_ms=%.3f phase=startup", lamp_meshes, lamp_scan_ns / 1e6);
}

static uint32_t scenery_header(uint32_t chunk) {
    if (M32(chunk) != 0x80034100u) return 0;
    uint32_t size = M32(chunk + 4), end = chunk + 8 + size;
    if (size > 0x1000000u || end < chunk) return 0;
    for (uint32_t p = chunk + 8; end - p >= 8;) {
        uint32_t n = M32(p + 4);
        if (n > end - p - 8) break;
        uint32_t next = p + 8 + n, h = (p + 23) & ~15u;
        if (M32(p) == 0x34101u && h <= next && next - h >= 0x28) return h;
        p = next;
    }
    return 0;
}

static uint32_t fallback_pack(uint32_t section, uint32_t *size) {
    for (unsigned i = 0; i < LAMP_PACK_COUNT; ++i) {
        const LampPack *p = &lamp_packs[i];
        if (p->section != section) continue;
        uint32_t guest = gmalloc_try(p->size);
        if (!guest) return 0;
        memcpy(G + guest, lamp_bytes + p->offset, p->size);
        *size = p->size;
        return guest;
    }
    return 0;
}

static void pack_load(Cpu *c, uint32_t chunk, uint32_t header) {
    uint32_t section = M32(header + 0xc);
    if (section >= SECTION_LIMIT || loaded_count == SECTION_LIMIT) return;
    for (unsigned i = 0; i < loaded_count; ++i)
        if (loaded[i].section == section) return;
    uint32_t info = M32(0x009A3B50u + 0x60 + section * 4);
    if (!info || M32(info + 8)) return;   // keep authored flares on this section
    uint32_t size;
    uint16_t *ordinals = NULL;
    uint32_t guest = night_lamps_scenery_pack(header, &size, &ordinals);
    int derived = guest != 0;
    if (!guest) guest = fallback_pack(section, &size);
    if (!guest) return;

    call_guest(c, 0x00501A10u, 1, &guest);
    loaded[loaded_count++] = (LoadedPack){guest, chunk, size, section, UINT64_MAX, ordinals};
    if (ordinals) night_lamps_bind(section, M32(header + 0x20));
    held += size;
    ++loads;
    if (diag_on) diag_event("daynight_lamps: load section=%u lamps=%u bytes=%u held=%u loads=%u derived=%d",
                           section, M16(guest + 16 + 0x50), size, held, loads, derived);
}

static int load_scenery(Cpu *c) {
    uint32_t chunk = arg(c, 0), header = scenery_header(chunk);
    dispatch(c, scenery_load);
    Cpu saved = *c;
    if (c->eax && header) pack_load(c, chunk, header);
    *c = saved;
    return 1;
}

static int unload_scenery(Cpu *c) {
    uint32_t chunk = arg(c, 0);
    Cpu saved = *c;
    for (unsigned i = 0; i < loaded_count; ++i) {
        if (loaded[i].owner != chunk) continue;
        uint32_t guest = loaded[i].guest;
        call_guest(c, 0x00501BF0u, 1, &guest);
        gfree(guest);
        if (loaded[i].ordinals) night_lamps_bind(loaded[i].section, 0);
        free(loaded[i].ordinals);
        held -= loaded[i].size;
        loaded[i] = loaded[--loaded_count];
        break;
    }
    *c = saved;
    dispatch(c, scenery_unload);
    return 1;
}

// CallChunkLoader 0064a8b0 and both unload paths ask FindLoader for the
// registered entry. Wrap only the scenery callbacks (+8/+c), keeping their
// existing material observers. One hook covers both streaming directions.
void f_0045D650_orig(Cpu *c);
void f_0045D650(Cpu *c) {
    uint32_t id = arg(c, 0);
    f_0045D650_orig(c);
    if (id != 0x80034100u || !c->eax || !daynight_lamps_active) return;
    uint32_t entry = c->eax;
    if (!load_wrapper) {
        scenery_load = M32(entry + 8);
        scenery_unload = M32(entry + 12);
        load_wrapper = host_fn(load_scenery, "daynight lamps load");
        unload_wrapper = host_fn(unload_scenery, "daynight lamps unload");
    }
    M32(entry + 8) = load_wrapper;
    M32(entry + 12) = unload_wrapper;
}

static uint64_t counted_frame = UINT64_MAX;
static unsigned world_queued, world_drawn, lamp_queued, lamp_drawn, packs_in_view;

void daynight_lamps_frame(uint64_t frame) {
    if (!diag_on || frame == counted_frame) return;
    if (counted_frame != UINT64_MAX && (counted_frame % 60 == 0 || diag_shot_due(counted_frame)))
        diag_event("daynight_lamps: frame=%llu world_queued=%u world_drawn=%u lamp_queued=%u lamp_drawn=%u packs_in_view=%u held=%u loads=%u level=%.4f",
                   (unsigned long long)counted_frame, world_queued, world_drawn, lamp_queued, lamp_drawn,
                   packs_in_view, held, loads, (double)daynight_lamp_level());
    counted_frame = frame;
    world_queued = world_drawn = lamp_queued = lamp_drawn = packs_in_view = 0;
}

static int contains(const LoadedPack *pack, uint32_t flare) {
    return flare >= pack->guest && flare - pack->guest < pack->size;
}

static uint32_t pack_fixture(const LoadedPack *p, uint32_t flare) {
    uint32_t offset = flare - (p->guest + NIGHT_LAMP_FIRST_FLARE);
    if (p->ordinals && offset < p->size - NIGHT_LAMP_FIRST_FLARE && offset % NIGHT_LAMP_FLARE_STRIDE == 0)
        return (p->section << 16) | (p->ordinals[offset / NIGHT_LAMP_FLARE_STRIDE] + 1u);
    return 0;
}

uint32_t daynight_lamps_fixture(uint32_t pack, uint32_t flare) {
    for (unsigned i = 0; i < loaded_count; ++i)
        if (pack == loaded[i].guest + NIGHT_LAMP_PACK_HEADER) return pack_fixture(&loaded[i], flare);
    return 0;
}

void daynight_lamps_render(Cpu *c, void (*render)(Cpu *)) {
    uint32_t flare = arg(c, 1), view = arg(c, 0);
    // Return address identifies the world loop. Count only the main view in diagnostics.
    int world = diag_on && M32(c->esp) == 0x00505F3Du && view && M32(view + 4) == 1;
    LoadedPack *pack = NULL;
    if (loaded_count && flare && M8(flare + 0x2c) == 13) {
        static unsigned last;
        if (last < loaded_count && contains(&loaded[last], flare)) pack = &loaded[last];
        else for (unsigned i = 0; i < loaded_count; ++i) {
            if (contains(&loaded[i], flare)) { pack = &loaded[i]; last = i; break; }
        }
    }
    if (world) {
        daynight_lamps_frame(perf_nframes + 1);
        ++world_queued;
        if (pack) {
            ++lamp_queued;
            if (pack->seen != counted_frame) { pack->seen = counted_frame; ++packs_in_view; }
        }
    }
    float level = pack ? daynight_lamp_level() : 1.f;
    if (pack && night_lamps_disabled(pack_fixture(pack, flare)))
        level = 0;
    if (!(level > 0)) { c->eax = 0; c->esp += 4; return; }  // cdecl
    if (level < 1.f) {
        uint32_t intensity = c->esp + 16, saved = M32(intensity);
        MF32(intensity) *= level;
        render(c);
        M32(intensity) = saved;
    } else {
        render(c);
    }
    if (world && c->eax) { ++world_drawn; if (pack) ++lamp_drawn; }
}

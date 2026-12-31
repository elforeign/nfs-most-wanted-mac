// Asset-backed, camera-independent world scene. Guest addresses stay on the
// game thread; each native operation owns immutable host data.
#include "game_select.h"
#include "d3d9_internal.h"
#include "rt_scene.h"
#include "rt_world.h"
#include "old_kit.h"
#include "rt_bounce.h"
#if NFS_GAME == NFS_GAME_MW
#include "rt_raycost.h"
#include "rt_gi.h"
#endif
#include "rt_path.h"
#include <simd/simd.h>
#include "rt_shadow.h"
#include "rt_sun.h"
#include "rt_quality.h"
#include "rt_paint.h"
#include "rt_opacity_msl.h"
#include "rt_native.h"
#if NFS_GAME == NFS_GAME_MW
#include "night_lamps.h"
#endif
#include "jdlz.h"
#include "huff.h"
#import <CommonCrypto/CommonDigest.h>
#include <fcntl.h>
#include <math.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#if NFS_GAME == NFS_GAME_PRIVATE
#define RT_WORLD_IMPLEMENTATION
#include "game_rt_scene.h"
#undef RT_WORLD_IMPLEMENTATION
#else
enum { RTW_LATER = 0, RTW_INSTANCE_WIDTH = 64, RTW_FLAGS = 24, RTW_INFO = 62, RTW_MIRROR = 0x400 };
#endif

enum { RTW_DISABLED = 0x10, RTW_OPAQUE = 1, RTW_CUTOUT, RTW_GLASS };
enum { RTW_MAX_SECTIONS = 4096, RTW_BATCH_BYTES = 24 << 20 };

typedef struct { const uint8_t *data; size_t length, offset; } RTWSpan;
typedef struct { uint32_t id; RTWSpan body; } RTWChunk;
typedef struct {
    uint32_t section, ordinal, flags, model[4], hierarchy, override, provider;
    float world[12];
    char name[24];
} RTWPlacement;
typedef struct {
    uint32_t section, ordinal, submesh, material, texture, primitive_count;
    uint64_t source;
} RTWCaster;
typedef struct {
    uint32_t key, format, width, height;
    uint8_t alpha, blend, address_u, address_v;
    RTWSpan pixels;
} RTWTexture;
typedef RTSceneOpacity RTWOpacity;
typedef struct {
    uint32_t section, count, first;
} RTWSection;
typedef struct {
    uint16_t section, ordinal, flags;
} RTWOverride;
_Static_assert(sizeof(RTWOverride) == 6, "scenery override row");
_Static_assert(sizeof(RTWOpacity) == 44, "Metal opacity record");

static uint32_t rtw_u32(const void *bytes) {
    uint32_t value;
    memcpy(&value, bytes, sizeof value);
    return value;
}
static uint16_t rtw_u16(const void *bytes) {
    uint16_t value;
    memcpy(&value, bytes, sizeof value);
    return value;
}
static BOOL rtw_next(RTWSpan *span, RTWChunk *out) {
    if (span->length < 8) return NO;
    size_t size = rtw_u32(span->data + 4);
    if (size > span->length - 8) return NO;
    *out = (RTWChunk){rtw_u32(span->data), {span->data+8, size, span->offset+8}};
    size += 8;
    span->data += size; span->offset += size; span->length -= size;
    return YES;
}
static RTWSpan rtw_child(RTWSpan parent, uint32_t id) {
    RTWChunk child;
    while (rtw_next(&parent, &child)) if (child.id == id) return child.body;
    return (RTWSpan){0};
}
static RTWSpan rtw_align(RTWSpan span, unsigned alignment) {
    size_t padding = -span.offset & (alignment - 1);
    if (padding > span.length) return (RTWSpan){0};
    for (size_t i = 0; i < padding; ++i) if (span.data[i] != 0x11) return (RTWSpan){0};
    return (RTWSpan){span.data + padding, span.length - padding, span.offset + padding};
}
static NSData *rtw_map(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat st;
    void *mapping = MAP_FAILED;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size < UINT32_MAX)
        mapping = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (mapping == MAP_FAILED) return nil;
    return [[NSData alloc] initWithBytesNoCopy:mapping length:(size_t)st.st_size
                          deallocator:^(void *ptr, NSUInteger size) { munmap(ptr, size); }];
}
static NSData *rtw_unpack(NSData *data) {
    if (data.length < 16) return data;
    uint32_t magic = rtw_u32(data.bytes);
    if (magic != 0x5a4c444a && magic != 0x46465548) return data; // JDLZ/HUFF
    uint32_t size = rtw_u32((const uint8_t *)data.bytes+8);
    if (!size || size > 128u<<20) return nil;
    NSMutableData *unpacked = [NSMutableData dataWithLength:size];
    uint32_t decoded = magic == 0x5a4c444a
        ? jdlz_native(data.bytes,(uint32_t)data.length,unpacked.mutableBytes,size)
        : huff_native(data.bytes,(uint32_t)data.length,unpacked.mutableBytes,size);
    return decoded == size ? unpacked : nil;
}
static RTWSpan rtw_span(NSData *data) { return (RTWSpan){data.bytes, data.length, 0}; }

@interface RTWUnit : NSObject {
@public
    id<MTLAccelerationStructure> blas;
    NSMutableData *casters;             // indexed by Metal geometry_id
    uint32_t section, bounce_geometry;
    BOOL directional_proxy;
    NSMutableArray *geometry;
    NSMutableData *bounce_rows;
    NSMutableData *path_rows;
}
@end
@implementation RTWUnit
@end

@interface RTWCatalog : NSObject {
@public
    NSString *region, *digest, *error;
    NSMutableArray<NSData *> *archives;
    NSMutableDictionary<NSNumber *, NSValue *> *meshes, *textures, *hierarchies;
    NSMutableSet<NSNumber *> *empty_models;
    NSMutableData *placements, *sections, *overrides;
    NSMutableData *opacity;
    NSMutableDictionary<NSNumber *, NSValue *> *opacity_offsets;
    NSMutableDictionary<NSData *, NSValue *> *opacity_contents;
    NSMutableArray<RTWUnit *> *units;
    NSMutableData *unit_by_placement;
    id<MTLCommandQueue> build_queue;
    id<MTLBuffer> opacity_buffer;
    NSMutableData *bounce_normals, *bounce_geometry;
    NSMutableDictionary<NSNumber *, NSNumber *> *bounce_colors;
    id<MTLBuffer> bounce_normal_buffer, bounce_geometry_buffer;
    NSMutableData *path_uv, *path_rows;
    NSMutableDictionary<NSNumber *, id> *path_textures;
    NSArray *path_materials;
    unsigned lod_offset;
    int section_index[RTW_MAX_SECTIONS];
    NSUInteger input_bytes, scratch_bytes, blas_bytes, build_as_bytes, missing;
    NSUInteger omitted, noncasters, geometries, triangles, billboards;
    NSUInteger uncompacted_blas_bytes, overlap_bytes;
    NSMutableData *unresolved;
    float probe_rays[2][8];         // packed origin.xyz, direction.xyz, start/end
    BOOL probe_found[2];
    uint32_t probe_material;
    double load_ms, build_gpu_ms;
}
@end
@implementation RTWCatalog
@end

static uint64_t rtw_key(uint32_t section, uint32_t key) {
    return ((uint64_t)section << 32) | key;
}
static void rtw_add_span(NSMutableDictionary *dict, uint64_t key, RTWSpan span) {
    NSNumber *boxed = @(key);
    if (!dict[boxed]) dict[boxed] = [NSValue valueWithBytes:&span objCType:@encode(RTWSpan)];
}
static RTWSpan rtw_lookup(NSDictionary *dict, uint32_t section, uint32_t key) {
    RTWSpan value = {0};
    NSValue *row = dict[@(rtw_key(section, key))] ?: dict[@(key)];
    [row getValue:&value size:sizeof value];
    return value;
}

static BOOL rtw_transform(const uint8_t *row, float world[12]) {
    for (unsigned i = 0; i < 9; ++i)
        if (RTW_LATER) memcpy(world+i, row+44+4*i, 4);
        else world[i] = (int16_t)rtw_u16(row+44+2*i) / 8192.f;
    memcpy(world+9, row+32, 12);
    for (unsigned i = 0; i < 12; ++i) if (!isfinite(world[i])) return NO;
    return YES;
}

static BOOL rtw_add_scenery(RTWCatalog *catalog, RTWSpan scenery, unsigned provider) {
    RTWSpan header = rtw_align(rtw_child(scenery, 0x34101), 16);
    RTWSpan infos = rtw_child(scenery, 0x34102);
    RTWSpan records = rtw_align(rtw_child(scenery, 0x34103), 16);
    if (header.length != (RTW_LATER ? 68 : 60) || infos.length % 72 ||
        records.length % RTW_INSTANCE_WIDTH) return NO;
    RTWSection section = {.section=rtw_u32(header.data+12),
                          .count=(uint32_t)(records.length/RTW_INSTANCE_WIDTH),
                          .first=(uint32_t)(catalog->placements.length/sizeof(RTWPlacement))};
    if (section.section >= RTW_MAX_SECTIONS) return NO;
    for (unsigned i = 0; i < section.count; ++i) {
        const uint8_t *row = records.data + i*RTW_INSTANCE_WIDTH;
        unsigned model = rtw_u16(row+RTW_INFO);
        if (model >= infos.length/72) return NO;
        const uint8_t *info = infos.data + model*72;
        RTWPlacement p = {.section=section.section, .ordinal=i, .flags=rtw_u32(row+RTW_FLAGS),
                          .hierarchy=rtw_u32(info+64), .override=UINT32_MAX, .provider=provider};
        memcpy(p.model, info+24, sizeof p.model);
        memcpy(p.name, info, sizeof p.name);
        if (!rtw_transform(row, p.world)) return NO;
        [catalog->placements appendBytes:&p length:sizeof p];
    }
    RTWChunk binding;
    while (rtw_next(&scenery, &binding)) {
        if (binding.id != 0x34106) continue;
        if (binding.body.length % 4) return NO;
        for (size_t i = 0; i < binding.body.length; i += 4) {
            const uint8_t *row = binding.body.data+i;
            unsigned index = rtw_u16(row), placement = rtw_u16(row+2);
            if (placement >= section.count) return NO;
            RTWPlacement *list = catalog->placements.mutableBytes;
            list[section.first+placement].override = index;
        }
    }
    if (catalog->section_index[section.section] != -1) return NO;
    catalog->section_index[section.section] = (int)(catalog->sections.length/sizeof section);
    [catalog->sections appendBytes:&section length:sizeof section];
    return !scenery.length;
}

static BOOL rtw_add_meshes(RTWCatalog *catalog, RTWSpan pack, unsigned section) {
    RTWChunk chunk;
    while (rtw_next(&pack, &chunk)) {
        if (chunk.id != 0x80134010) continue;
        RTWSpan head = rtw_align(rtw_child(chunk.body, 0x134011), 16);
        if (head.length < 160) return NO;
        uint32_t key = rtw_u32(head.data+16);
        RTWSpan mesh = rtw_child(chunk.body, 0x80134100);
        RTWSpan mesh_header = rtw_align(rtw_child(mesh,0x134900),16);
        if (mesh_header.length >= 48 && rtw_u32(mesh_header.data+16)) {
            rtw_add_span(catalog->meshes, rtw_key(section, key), chunk.body);
            rtw_add_span(catalog->meshes, key, chunk.body);
        } else if (mesh_header.length >= 48 && !rtw_u32(mesh_header.data+44)) {
            [catalog->empty_models addObject:@(key)];
        }
    }
    return !pack.length;
}

static void rtw_add_textures(RTWCatalog *catalog, RTWSpan pack, unsigned section) {
    RTWSpan table = rtw_child(pack, 0xb3310000), data = rtw_child(pack, 0xb3320000);
    RTWSpan header = rtw_child(table, 0x33310001);
    RTWSpan info = rtw_child(table, 0x33310004), platform = rtw_child(table, 0x33310005);
    RTWSpan pixels = rtw_align(rtw_child(data, 0x33320002), 128);
    if (header.length < 4 || !pixels.data) return;
    unsigned version = rtw_u32(header.data);
    if (version != 5 && version != 8) return;
    BOOL modern = version == 8;
    size_t plat_width = modern ? 24 : 32;
    for (size_t i = 0; i+plat_width <= platform.length; i += plat_width) {
        if (info.length < (modern ? 89 : 124)) return;
        const uint8_t *r = info.data;
        size_t width = modern ? (89u+r[88]+3u)&~3u : 124;
        if (width > info.length) return;
        size_t off = rtw_u32(r+(modern ? 20 : 48)), size = rtw_u32(r+(modern ? 28 : 56));
        if (off <= pixels.length && size <= pixels.length-off) {
            uint32_t key = rtw_u32(r+(modern ? 12 : 36));
            RTWTexture tex = {.key=key, .format=rtw_u32(platform.data+i+(modern ? 12 : 20)),
                .width=rtw_u16(r+(modern ? 40 : 68)), .height=rtw_u16(r+(modern ? 42 : 70)),
                .alpha=r[modern ? 57 : 85], .blend=r[modern ? 58 : 86],
                .address_u=(r[modern ? 51 : 79]&1) ? 1 : 2,
                .address_v=(r[modern ? 51 : 79]&2) ? 1 : 2,
                .pixels={pixels.data+off, size, pixels.offset+off}};
            NSNumber *k = @(rtw_key(section, key));
            NSValue *value = [NSValue valueWithBytes:&tex objCType:@encode(RTWTexture)];
            if (!catalog->textures[k]) catalog->textures[k] = value;
            if (!catalog->textures[@(key)]) catalog->textures[@(key)] = value;
        }
        info.data += width; info.length -= width;
    }
}

static BOOL rtw_scan(RTWCatalog *catalog, RTWSpan span, unsigned section) {
    RTWChunk chunk;
    while (rtw_next(&span, &chunk)) {
        switch (chunk.id) {
        case 0x80034100:
            if (!rtw_add_scenery(catalog, chunk.body, section)) return NO;
            break;
        case 0x80134000:
            if (!rtw_add_meshes(catalog, chunk.body, section)) return NO;
            break;
        case 0xb3300000:
            rtw_add_textures(catalog, chunk.body, section);
            break;
        case 0x8003410b: {
            RTWChunk collection;
            while (rtw_next(&chunk.body, &collection)) {
                if (collection.id == 0x3410c && collection.body.length >= 8)
                    rtw_add_span(catalog->hierarchies, rtw_u32(collection.body.data), collection.body);
            }
            if (chunk.body.length) return NO;
            break;
        }
        case 0x80034150: {
            RTWSpan drivable = rtw_child(chunk.body,0x34151);
            if (drivable.length >= 8 && rtw_u32(drivable.data) < 50)
                catalog->lod_offset = rtw_u32(drivable.data);
            break;
        }
        case 0x34108:
            catalog->overrides = [NSMutableData dataWithBytes:chunk.body.data
                                                     length:chunk.body.length/6*6];
            break;
        }
    }
    return !span.length;
}

static RTWCatalog *rtw_read(NSString *region, NSArray<NSString *> *paths, RTWCatalog *cached) {
    RTWCatalog *c = [RTWCatalog new];
    c->region = region;
    memset(c->section_index,0xff,sizeof c->section_index);
    c->archives = [NSMutableArray new];
    c->meshes = [NSMutableDictionary new];
    c->empty_models = [NSMutableSet new];
    c->textures = [NSMutableDictionary new];
    c->hierarchies = [NSMutableDictionary new];
    c->sections = [NSMutableData new];
    c->placements = [NSMutableData new];
    c->unresolved = [NSMutableData new];
    c->opacity = [NSMutableData new];
    c->opacity_offsets = [NSMutableDictionary new];
    c->opacity_contents = [NSMutableDictionary new];
    c->units = [NSMutableArray new];
    c->unit_by_placement = [NSMutableData new];
    NSMutableData *digests = [NSMutableData new];
    for (NSUInteger i = 0; i < paths.count; ++i) {
        NSData *data = rtw_map(paths[i]);
        if (!data && i < 2) { c->error = @"could not open index and stream"; return c; }

        NSData *unpacked = i >= 2 ? rtw_unpack(data) : data;
        if (data && !unpacked) { c->error = @"invalid compressed global pack"; return c; }
        unsigned char sha[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(unpacked.bytes, (CC_LONG)unpacked.length, sha);
        [digests appendBytes:sha length:sizeof sha];
        [c->archives addObject:unpacked ?: [NSData data]];
    }
    unsigned char sha[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(digests.bytes, (CC_LONG)digests.length, sha);
    NSMutableString *key = [NSMutableString new];
    for (unsigned i = 0; i < sizeof sha; ++i) [key appendFormat:@"%02x", sha[i]];
    c->digest = key;
    if (cached && !cached->error && [cached->digest isEqualToString:key] &&
        [cached->region isEqualToString:region]) return cached;
    RTWSpan index = rtw_span(c->archives[0]), stream = rtw_span(c->archives[1]);
    RTWSpan entries = rtw_child(index, 0x34110);
    if (!entries.length || entries.length % 92 || !rtw_scan(c, index, 0)) {
        c->error = @"invalid track index"; return c;
    }
    for (size_t i = 0; i < entries.length; i += 92) @autoreleasepool {
        const uint8_t *r = entries.data+i;
        unsigned section = rtw_u16(r+8);
        size_t off = rtw_u32(r+20), size = rtw_u32(r+24);
        if (off > stream.length || size > stream.length-off ||
            !rtw_scan(c, (RTWSpan){stream.data+off, size, 0}, section)) {
            c->error = [NSString stringWithFormat:@"invalid stream section %u", section]; return c;
        }
    }
    // These are the plain global/render packs. Other guest archives such as
    // memory-file manifests are not geometry or texture containers.
    for (NSUInteger i = 2; i < c->archives.count; ++i)
        if (!rtw_scan(c, rtw_span(c->archives[i]), 0)) {
            c->error = [NSString stringWithFormat:@"invalid global pack %lu", (unsigned long)i]; return c;
        }
    RTWPlacement *list = c->placements.mutableBytes;
    // Streams can carry a scenery header in the scenery section's high/low
    // companion bundle. Scope lookup by physical provider, identity by header.
    const RTWOverride *flags = c->overrides.bytes;
    for (size_t i = 0; i < c->placements.length/sizeof *list; ++i) {
        RTWPlacement *p = list+i;
        if (p->override == UINT32_MAX) continue;
        if (p->override >= c->overrides.length/6 || flags[p->override].section != p->section ||
            flags[p->override].ordinal != p->ordinal) { p->override = UINT32_MAX; continue; }
    }
    return c;
}

typedef struct {
    uint32_t section, placement, submesh;
    BOOL probe, active;
} RTWOmission;
static RTWOmission rtw_omission;
static int rtw_enabled = -1;
static BOOL rtw_uncached;

int rt_world_enabled(void) {
    if (rtw_enabled < 0) {
        const char *value = getenv("NFS_RT_WORLD");
        rtw_enabled = value ? (!strcmp(value, "1") || !strcmp(value, "on")) :
            rt_shadow_requested() || rt_sun_requested() || rt_paint_requested() ||
            (rt_quality_requested() && rt_bounce_enabled());
        if (!value) rtw_enabled |= rt_path_requested();
#if NFS_GAME == NFS_GAME_MW
        if (!value) rtw_enabled |= rt_gi_requested();
#endif
        if (value && !strcmp(value,"uncached")) {
            rtw_enabled = 1;
            rtw_uncached = YES;
        }
        BOOL omit = value && !strncmp(value,"omit:",5);
        BOOL probe = value && !strncmp(value,"probe:",6);
        if (omit || probe) {
            value += omit ? 5 : 6;
            int end = 0;
            if (sscanf(value,"%u:%u:%u%n",&rtw_omission.section,&rtw_omission.placement,
                       &rtw_omission.submesh,&end) == 3 && !value[end]) {
                rtw_enabled = 1;
                rtw_omission.probe = YES;
                rtw_omission.active = omit;
            }
        }
    }
    return rtw_enabled;
}

static RTWTexture rtw_texture(RTWCatalog *catalog, uint32_t section, uint32_t key) {
    RTWTexture tex = {0};
    NSValue *row = catalog->textures[@(rtw_key(section,key))] ?: catalog->textures[@(key)];
    [row getValue:&tex size:sizeof tex];
    return tex;
}

int rt_scene_decode_alpha(uint32_t format, uint32_t w, uint32_t h, size_t pitch,
                         const void *data, size_t size, uint8_t *dst) {
    if (!w || !h || w > 8192 || h > 8192 || !data || !dst) return NO;
    const uint8_t *src = data;
    if (format == 21 || format == 28 || format == 22 || format == 25 || format == 26) {
        size_t stride = format == 28 ? 1 : (format == 25 || format == 26) ? 2 : 4;
        if (!pitch) pitch = w*stride;
        if (pitch < w*stride || h > size/pitch) return NO;
        for (size_t y = 0; y < h; ++y) for (size_t x = 0; x < w; ++x) {
            const uint8_t *texel = src+y*pitch+x*stride;
            dst[y*w+x] = format == 22 ? 255 : format == 25 ? (texel[1] >> 7)*255 :
                         format == 26 ? (texel[1] >> 4)*17 : texel[stride-1];
        }
        return YES;
    }
    BOOL bc1 = format == 0x31545844, bc2 = format == 0x32545844 || format == 0x33545844;
    if (!bc1 && !bc2 && format != 0x34545844 && format != 0x35545844) return NO;
    size_t block = bc1 ? 8 : 16;
    size_t row = ((w+3)/4)*block;
    if (!pitch) pitch = row;
    if (pitch < row || (h+3)/4 > size/pitch) return NO;
    for (unsigned y = 0; y < h; y += 4) for (unsigned x = 0; x < w; x += 4) {
        src = (const uint8_t *)data+(y/4)*pitch+(x/4)*block;
        uint8_t alpha[8] = {src[0],src[1]};
        uint64_t selectors = 0;
        if (!bc1 && !bc2) {
            unsigned a = alpha[0], b = alpha[1];
            if (a > b) {
                for (unsigned i = 1; i <= 6; ++i) alpha[i+1] = ((7-i)*a+i*b)/7;
            } else {
                for (unsigned i = 1; i <= 4; ++i) alpha[i+1] = ((5-i)*a+i*b)/5;
                alpha[6] = 0; alpha[7] = 255;
            }
            for (unsigned i = 0; i < 6; ++i) selectors |= (uint64_t)src[i+2] << (8*i);
        } else if (bc2) {
            memcpy(&selectors,src,8);
        } else if (rtw_u16(src) <= rtw_u16(src+2)) {
            selectors = rtw_u32(src+4);
        }
        for (unsigned j = 0; j < 4 && y+j < h; ++j) for (unsigned i = 0; i < 4 && x+i < w; ++i) {
            unsigned pixel = 4*j+i;
            unsigned value = bc1 ? (((selectors >> (2*pixel)) & 3) == 3 ? 0 : 255)
                : bc2 ? ((selectors >> (4*pixel)) & 15)*17 : alpha[(selectors >> (3*pixel)) & 7];
            dst[(y+j)*w+x+i] = (uint8_t)value;
        }
    }
    return YES;
}

static BOOL rtw_texture_opacity(RTWCatalog *c, RTWTexture tex, RTWOpacity *result) {
    NSUInteger pixels = (NSUInteger)tex.width*tex.height;
    if (!pixels || tex.width > 4096 || tex.height > 4096) return NO;
    NSNumber *key = @((uintptr_t)tex.pixels.data);
    NSValue *value = c->opacity_offsets[key];
    if (value) {
        [value getValue:result size:sizeof *result];
        return YES;
    }
    uint8_t bytes[CC_SHA256_DIGEST_LENGTH+16];
    CC_SHA256(tex.pixels.data,(CC_LONG)tex.pixels.length,bytes);
    uint32_t layout[] = {tex.format,tex.width,tex.height,tex.address_u | tex.address_v<<2};
    memcpy(bytes+CC_SHA256_DIGEST_LENGTH,layout,sizeof layout);
    NSData *content = [NSData dataWithBytes:bytes length:sizeof bytes];
    value = c->opacity_contents[content];
    if (value) {
        c->opacity_offsets[key] = value;
        [value getValue:result size:sizeof *result];
        return YES;
    }
    NSUInteger offset = c->opacity.length;
    if (offset > UINT32_MAX-pixels) return NO;
    [c->opacity increaseLengthBy:pixels];
    if (!rt_scene_decode_alpha(tex.format,tex.width,tex.height,0,tex.pixels.data,tex.pixels.length,
                              (uint8_t *)c->opacity.mutableBytes+offset)) {
        c->opacity.length = offset;
        return NO;
    }
    *result = (RTWOpacity){.offset=(uint32_t)offset,.width=tex.width,.height=tex.height,
                           .state=tex.address_u | (tex.address_v << 2),.reference=RTW_LATER ? 176.f : 95.f};
    value = [NSValue valueWithBytes:result objCType:@encode(RTWOpacity)];
    c->opacity_contents[content] = value;
    c->opacity_offsets[key] = value;
    return YES;
}

typedef struct {
    uint32_t vertices, indices, triangles, primitives;
    BOOL cutout, has_primitive_data;
} RTWGeometry;
@interface RTWBatch : NSObject {
@public
    NSMutableData *vertices, *indices, *primitives;
    NSMutableArray<RTWUnit *> *units;
}
@end
@implementation RTWBatch
- (instancetype)init {
    if ((self = [super init])) {
        vertices = [NSMutableData new]; indices = [NSMutableData new];
        primitives = [NSMutableData new]; units = [NSMutableArray new];
    }
    return self;
}
@end

static RTWUnit *rtw_unit(RTWCatalog *c, RTWBatch *batch, uint32_t section) {
    RTWUnit *unit = [RTWUnit new];
    unit->casters = [NSMutableData new];
    unit->geometry = [NSMutableArray new];
    unit->section = section;
    [c->units addObject:unit];
    [batch->units addObject:unit];
    return unit;
}

static uint32_t rtw_stride(uint32_t effect) {
    if (!RTW_LATER) {
        switch (effect) {
        case 0: case 5: case 6: return 36;
        case 1: case 3: return 60;
        case 19: return 44;
        }
    } else {
        switch (effect) {
        case 0: case 25: case 0x00050019: case 0x00060000: return 36;
        case 1: case 3: case 0x00010001: return 52;
        case 4: case 5: return 48;
        case 6: return 24;
        case 15: return 44;
        case 26: return 36;
        }
    }
    return 0;
}

static BOOL rtw_named(RTWSpan name, const char *prefix) {
    size_t n = strlen(prefix);
    return name.length >= n && !strncasecmp((const char *)name.data, prefix, n);
}

static id<MTLTexture> rtw_path_texture(id<MTLDevice> device, RTWTexture t) {
    if (!t.pixels.data || !t.width || !t.height || t.width > 8192 || t.height > 8192) return nil;
    MTLPixelFormat format;
    unsigned block = 0, bytes = 4;
    switch (t.format) {
        case 0x31545844: format = MTLPixelFormatBC1_RGBA; block = 8; break;
        case 0x32545844: case 0x33545844: format = MTLPixelFormatBC2_RGBA; block = 16; break;
        case 0x34545844: case 0x35545844: format = MTLPixelFormatBC3_RGBA; block = 16; break;
        case 21: case 22: format = MTLPixelFormatBGRA8Unorm; break;
        case 32: case 33: format = MTLPixelFormatRGBA8Unorm; break;
        case 50: format = MTLPixelFormatR8Unorm; bytes = 1; break;
        default: return nil;
    }
    if (block && (!device.supportsBCTextureCompression || t.width%4 || t.height%4)) return nil;
    NSUInteger pitch = block ? t.width/4*block : t.width*bytes, rows = block ? t.height/4 : t.height;
    if (pitch*rows > t.pixels.length) return nil;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
        width:t.width height:t.height mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    d.usage = MTLTextureUsageShaderRead;
    if (bytes == 1) d.swizzle = MTLTextureSwizzleChannelsMake(MTLTextureSwizzleRed,MTLTextureSwizzleRed,
        MTLTextureSwizzleRed,MTLTextureSwizzleOne);
    id<MTLTexture> image = [device newTextureWithDescriptor:d];
    [image replaceRegion:MTLRegionMake2D(0,0,t.width,t.height) mipmapLevel:0 withBytes:t.pixels.data bytesPerRow:pitch];
    return image;
}

static RTPathMaterial rtw_path_material(RTWCatalog *c, RTWTexture texture, unsigned flags) {
    NSNumber *key = @((uintptr_t)texture.pixels.data);
    id entry = c->path_textures[key];
    if (!entry) {
        entry = rtw_path_texture(c->build_queue.device,texture) ?: (id)NSNull.null;
        c->path_textures[key] = entry;
    }
    if (texture.address_u == 1) flags |= RT_PATH_WRAP_U;
    if (texture.address_v == 1) flags |= RT_PATH_WRAP_V;
    return rt_path_material(entry == NSNull.null ? nil : entry,flags);
}

static void rtw_world_vertex(const float affine[12], const float in[3], float out[3]) {
    if (!affine) { memcpy(out, in, 12); return; }
    for (unsigned j = 0; j < 3; ++j)
        out[j] = affine[9+j]+in[0]*affine[j]+in[1]*affine[3+j]+in[2]*affine[6+j];
}

static BOOL rtw_billboard(const uint8_t *data, uint32_t count, uint32_t stride,
                          float center[2]) {
    // Test vertical coplanarity before deriving a perpendicular card. The
    // rotation keeps the shipped per-vertex height, width and UV coordinates.
    float origin[3], line[2] = {0,0}, total[2] = {0,0};
    memcpy(origin, data, sizeof origin);
    for (uint32_t i = 0; i < count; ++i) {
        float pos[3]; memcpy(pos, data+i*stride, sizeof pos);
        for (unsigned j = 0; j < 2; ++j) total[j] += pos[j];
        float x = pos[0]-origin[0], y = pos[1]-origin[1];
        if (x*x+y*y > line[0]*line[0]+line[1]*line[1]) { line[0]=x; line[1]=y; }
    }
    float length = hypotf(line[0],line[1]);
    if (length < 1e-4f) return NO;
    for (uint32_t i = 0; i < count; ++i) {
        float pos[2]; memcpy(pos, data+i*stride, sizeof pos);
        if (fabsf((pos[1]-origin[1])*line[0]-(pos[0]-origin[0])*line[1]) > .002f*length)
            return NO;
    }
    center[0] = total[0]/count; center[1] = total[1]/count;
    return YES;
}

// Leaf shadows go through the foliage filter (rt_sun_msl.h). MW's redwoods and
// some other tree models (XT_) draw their leaves with the plain world effect
// and an alpha test, so the tree effect (6) alone misses them.
static BOOL rtw_leaves(const char *model, unsigned effect, unsigned material) {
    return material == RTW_CUTOUT && (!strncasecmp(model,"XT",2) || (!RTW_LATER && effect == 6));
}

static BOOL rtw_append_draw(RTWCatalog *c, RTWBatch *batch, RTWUnit *unit, RTWCaster caster, RTWTexture texture,
                            const float world[12], const uint8_t *vertices, uint32_t stride,
                            unsigned count, RTWSpan indices, unsigned first, unsigned size,
                            unsigned base, unsigned uv_offset, RTWOpacity opacity, BOOL billboard,
                            const float center[2], unsigned path_class) {
    if (count > UINT16_MAX/(billboard ? 2 : 1) || !count || size%3 ||
        first > indices.length/2 || size > indices.length/2-first) return NO;
    const uint8_t *ib = indices.data+2*first;
    for (unsigned i = 0; i < count; ++i) {
        const uint8_t *src = vertices+i*stride;
        float xyz[3];
        memcpy(xyz,src,sizeof xyz);
        if (!isfinite(xyz[0]) || !isfinite(xyz[1]) || !isfinite(xyz[2])) return NO;
        if (opacity.width) {
            float uv[2];
            memcpy(uv,src+uv_offset,sizeof uv);
            if (!isfinite(uv[0]) || !isfinite(uv[1])) return NO;
        }
    }
    for (unsigned i = 0; i < size; ++i) {
        unsigned vertex = rtw_u16(ib+2*i);
        if (vertex < base || vertex-base >= count) return NO;
    }
    const unsigned copies = billboard ? 2 : 1;
    if (batch->indices.length & 2) [batch->indices increaseLengthBy:2];
    RTWGeometry g = {.vertices=(uint32_t)batch->vertices.length,.indices=(uint32_t)batch->indices.length,
        .triangles=size/3*copies, .primitives=(uint32_t)batch->primitives.length,
        .cutout=caster.material==RTW_CUTOUT,.has_primitive_data=opacity.width!=0};
    caster.primitive_count = g.triangles;
    [batch->vertices increaseLengthBy:12ull*count*copies];
    [batch->indices increaseLengthBy:2ull*size*copies];
    if (opacity.width) [batch->primitives increaseLengthBy:sizeof opacity*g.triangles];
    float *positions = (float *)((uint8_t *)batch->vertices.mutableBytes+g.vertices);
    uint16_t *out = (uint16_t *)((uint8_t *)batch->indices.mutableBytes+g.indices);
    RTWOpacity *coverage = opacity.width
        ? (RTWOpacity *)((uint8_t *)batch->primitives.mutableBytes+g.primitives) : NULL;
    for (unsigned copy = 0; copy < copies; ++copy) {
        for (unsigned i = 0; i < count; ++i) {
            float point[3]; memcpy(point,vertices+i*stride,12);
            if (copy) {
                float dx = point[0]-center[0];
                point[0] = center[0]-(point[1]-center[1]); point[1] = center[1]+dx;
            }
            rtw_world_vertex(world, point, positions+3*(copy*count+i));
        }
        for (unsigned i = 0; i < size; ++i) {
            unsigned v = rtw_u16(ib+2*i)-base;
            out[copy*size+i] = (uint16_t)(v+copy*count);
            if (!coverage) continue;
            memcpy(opacity.uv[i%3],vertices+v*stride+uv_offset,8);
            if (i%3 == 2) coverage[(copy*size+i)/3] = opacity;
        }
    }
    if (c->bounce_normals) {
        NSNumber *key = @((uintptr_t)texture.pixels.data);
        NSNumber *color = c->bounce_colors[key];
        if (!color) {
            color = @(rt_bounce_texture_average(texture.format,texture.width,texture.height,
                                               texture.pixels.data,texture.pixels.length));
            c->bounce_colors[key] = color;
        }
        NSUInteger offset = c->bounce_normals.length;
        if (offset/4 + g.triangles > UINT32_MAX) return NO;
        RTBounceGeometry geom = {(uint32_t)(offset/4), color.unsignedIntValue};
        if (!unit->bounce_rows) unit->bounce_rows = [NSMutableData new];
        [unit->bounce_rows appendBytes:&geom length:sizeof geom];
        [c->bounce_normals increaseLengthBy:g.triangles*4ull];
        uint32_t *normals = (uint32_t *)((uint8_t *)c->bounce_normals.mutableBytes+offset);
        RTPathUV *path_uv = NULL;
        if (c->path_uv) {
            RTPathMaterial path = rtw_path_material(c,texture,path_class);
            if (uv_offset+8 > stride) path.flags &= ~RT_PATH_TEXTURED;
            if (!unit->path_rows) unit->path_rows = [NSMutableData new];
            [unit->path_rows appendBytes:&path length:sizeof path];
            [c->path_uv increaseLengthBy:g.triangles*sizeof *path_uv];
            if (path.flags&RT_PATH_TEXTURED) path_uv = (RTPathUV *)c->path_uv.mutableBytes+offset/4;
        }
        float handedness=1;
        if (world) {
            simd_float3 x,y,z;
            memcpy(&x,world,12); memcpy(&y,world+3,12); memcpy(&z,world+6,12);
            if (simd_dot(x,simd_cross(y,z))<0) handedness=-1;
        }
        for (unsigned i = 0; i < g.triangles; ++i) {
            simd_float3 p[3];
            for (unsigned k = 0; k < 3; ++k) memcpy(&p[k],positions+3*out[3*i+k],12);
            simd_float3 n = simd_cross(p[1]-p[0],p[2]-p[0]);
            float length = simd_length(n);
            n = length > 1e-10f && isfinite(length) ? 0.5f*(handedness*n/length+1.f) : (simd_float3){.5f,.5f,.5f};
            float rgb[] = {n.x,n.y,n.z};
            normals[i] = rt_bounce_pack_rgb(rgb);
            if (path_uv) for (unsigned k = 0; k < 3; ++k) {
                float uv[2];
                memcpy(uv,vertices+(out[3*i+k]%count)*stride+uv_offset,sizeof uv);
                path_uv[i].uv[k][0] = (_Float16)uv[0];
                path_uv[i].uv[k][1] = (_Float16)uv[1];
            }
        }
    }
    [unit->geometry addObject:[NSValue valueWithBytes:&g objCType:@encode(RTWGeometry)]];
    [unit->casters appendBytes:&caster length:sizeof caster];
    c->triangles += g.triangles; ++c->geometries;
    if (billboard) ++c->billboards;
    return YES;
}

static int rtw_address(int p, int n, unsigned mode) {
    return mode==1 ? (p%n+n)%n : MAX(0,MIN(p,n-1));
}

static float rtw_alpha_at(RTWCatalog *c, const RTWOpacity *o, float u, float v) {
    u = (o->state&3)==1 ? u-floorf(u) : MAX(0.f,MIN(u,1.f));
    v = ((o->state>>2)&3)==1 ? v-floorf(v) : MAX(0.f,MIN(v,1.f));
    float x = u*o->width-.5f, y = v*o->height-.5f;
    int i = (int)floorf(x), j = (int)floorf(y);
    float tx = x-i, ty = y-j, values[4];
    const uint8_t *atlas = c->opacity.bytes;
    for (unsigned k = 0; k < 4; ++k) {
        int px = rtw_address(i+(k&1),o->width,o->state&3),
            py = rtw_address(j+(k>>1),o->height,(o->state>>2)&3);
        values[k] = atlas[o->offset+py*o->width+px];
    }
    return (values[0]*(1-tx)+values[1]*tx)*(1-ty)+(values[2]*(1-tx)+values[3]*tx)*ty;
}

static void rtw_probe_rays(RTWCatalog *c, RTWPlacement p, unsigned material, RTWOpacity o,
                           const uint8_t *vertices, unsigned count, unsigned stride, RTWSpan ib,
                           unsigned first, unsigned size, unsigned base, unsigned uv_offset) {
    if (!size || size%3 || first > ib.length/2 || size > ib.length/2-first) return;
    c->probe_material = material;
    for (unsigned face = 0; face < size; face += 3) {
        float points[3][3], uv[3][2];
        for (unsigned i = 0; i < 3; ++i) {
            unsigned index = rtw_u16(ib.data+2*(first+face+i));
            if (index < base || index-base >= count) return;
            const uint8_t *src = vertices+(index-base)*stride;
            float pos[3]; memcpy(pos,src,sizeof pos);
            rtw_world_vertex(p.world,pos,points[i]);
            if (o.width) memcpy(uv[i],src+uv_offset,8);
        }
        float d[2][3], normal[3];
        for (unsigned i = 0; i < 3; ++i) {
            d[0][i] = points[1][i]-points[0][i];
            d[1][i] = points[2][i]-points[0][i];
        }
        for (unsigned i = 0; i < 3; ++i)
            normal[i] = d[0][(i+1)%3]*d[1][(i+2)%3]-d[0][(i+2)%3]*d[1][(i+1)%3];
        float length = sqrtf(normal[0]*normal[0]+normal[1]*normal[1]+normal[2]*normal[2]);
        if (!(length > 1e-5f)) continue;
        for (unsigned a = 1; a < 7; ++a) for (unsigned b = 1; a+b < 8; ++b) {
            float u = a/8.f, v = b/8.f;
            unsigned ray = 0;
            if (material == RTW_CUTOUT) {
                float x = uv[0][0]+u*(uv[1][0]-uv[0][0])+v*(uv[2][0]-uv[0][0]);
                float y = uv[0][1]+u*(uv[1][1]-uv[0][1])+v*(uv[2][1]-uv[0][1]);
                if (!isfinite(x) || !isfinite(y) || fabsf(x)>65536 || fabsf(y)>65536) continue;
                float alpha = rtw_alpha_at(c,&o,x,y);
                if (fabsf(alpha-o.reference)<20) continue;
                ray = alpha < o.reference;
            }
            if (c->probe_found[ray]) continue;
            c->probe_found[ray] = YES;
            for (unsigned j = 0; j < 3; ++j) {
                c->probe_rays[ray][j+3] = normal[j]/length;
                c->probe_rays[ray][j] = points[0][j]+u*d[0][j]+v*d[1][j]-c->probe_rays[ray][j+3]*.03f;
            }
            c->probe_rays[ray][7] = .06f;
            if (c->probe_found[0] && (material != RTW_CUTOUT || c->probe_found[1])) return;
        }
    }
}

static BOOL rtw_omits(RTWPlacement p, unsigned draw, RTWOmission omit) {
    return omit.active && omit.section == p.section && omit.placement == p.ordinal && omit.submesh == draw;
}

static BOOL rtw_directional_proxy(RTWPlacement placement) {
    // Panorama terrain can cross the local road. Race barriers and reflection
    // blockers can cover the same ground without a visible caster there.
    RTWSpan name = {(const uint8_t *)placement.name,sizeof placement.name,0};
    // MW also spells out Panorama. Its reflection meshes can cut across
    // the driving surface under overpasses without a visible wall there.
    return rtw_named(name,"PAN_") ||
        (!RTW_LATER && (rtw_named(name,"Panorama_") || rtw_named(name,"RFL_"))) ||
        (RTW_LATER && (rtw_named(name,"TRN_PANO_") ||
                       rtw_named(name,"XO_TrackBarrierPlayer_") ||
                       rtw_named(name,"XOu_RefBlocker_")));
}

static BOOL rtw_shadow_proxy(RTWPlacement placement, RTWSpan name) {
    // MW's baked shadow receivers sit above the visible pavement. They only
    // modulate its colour and would occlude rays leaving the underlying road.
    return rtw_named(name,"SHADOW_") || (!RTW_LATER &&
        (!strncasecmp(placement.name,"SHD_",4) || rtw_named(name,"SHD_")));
}

static BOOL rtw_race_barrier(RTWPlacement placement) {
    // MW's race barriers are see-through glowing panels that cast no shadow in
    // the original renderer. As transmission casters their stripe alpha leaves
    // stepped dark bands on the wall the headlights reach behind them.
    return !RTW_LATER && !strncasecmp(placement.name,"XO_TrackBarrier",15);
}

static BOOL rtw_decode_mesh(RTWCatalog *c, RTWBatch *batch, RTWUnit *unit,
                            RTWPlacement p, RTWSpan solid, const float world[12], RTWOmission omit) {
    RTWSpan header = rtw_align(rtw_child(solid, 0x134011),16);
    RTWSpan mesh = rtw_child(solid, 0x80134100), tex = rtw_child(solid, 0x134012);
    RTWSpan mh = rtw_align(rtw_child(mesh, 0x134900),16);
    RTWSpan materials = rtw_align(rtw_child(mesh, 0x134b02),16);
    RTWSpan indices = rtw_align(rtw_child(mesh, 0x134b03),16);
    if (mh.length != (RTW_LATER ? 52 : 48) || header.length < 160 || tex.length%8) return NO;
    unsigned draws = rtw_u32(mh.data+16), width = RTW_LATER ? 144 : 104;
    unsigned groups = rtw_u32(mh.data+24), ni = rtw_u32(mh.data+44);
    if (!draws || draws != materials.length/width || groups > draws || ni > indices.length/2) return NO;
    if (rtw_shadow_proxy(p,(RTWSpan){header.data+160,header.length-160,0})) return YES;
    RTWSpan vchildren = mesh, nchildren = mesh, vbuf = {0};
    unsigned prev = UINT32_MAX, used = 0, found_groups = 0;
    for (unsigned draw = 0; draw < draws; ++draw) {
        const uint8_t *r = materials.data+draw*width;
        unsigned effect = rtw_u32(r+48), stride = rtw_stride(effect);
        unsigned count = rtw_u32(r+(RTW_LATER ? 64 : 60));
        unsigned first = rtw_u32(r+(RTW_LATER ? 100 : 68));
        unsigned size = rtw_u32(r+(RTW_LATER ? 124 : 92));
        RTWChunk ch = {0};
        while (rtw_next(&nchildren,&ch) && ch.id != 0x134c02) {}
        RTWSpan name = ch.id == 0x134c02 ? ch.body : (RTWSpan){0};
        if (!stride || !name.data) return NO;
        if (prev != effect) {
            if (used && (size_t)used*rtw_stride(prev) != vbuf.length) return NO;
            vbuf = (RTWSpan){0};
            while (rtw_next(&vchildren,&ch)) if (ch.id == 0x134b01) {
                vbuf = rtw_align(ch.body, RTW_LATER ? 16 : 128);
                break;
            }
            used = 0; prev = effect; ++found_groups;
        }
        if (!count || (size_t)used+count > vbuf.length/stride) return NO;
        const uint8_t *vertex = vbuf.data+(size_t)used*stride;
        unsigned base = used;
        used += count;
        if (!size || effect == (RTW_LATER ? 15 : 19) ||
            (RTW_LATER && effect == 26)) continue;
        uint32_t key = (size_t)r[24]*8 < tex.length ? rtw_u32(tex.data+8*r[24]) : 0;
        RTWTexture texture = rtw_texture(c,p.provider,key);
        // TextureInfo::BlendState: 1 enables alpha testing. A source-alpha
        // blended surface still has a surface hit and transmission data.
        BOOL pane = (!RTW_LATER && effect == 5) ||
            rtw_named(name,"glass") || rtw_named(name,"glossywindow");
        if (!pane && texture.blend > 1) continue; // additive/modulation overlays
        unsigned material = pane || texture.blend == 1 ? RTW_GLASS
                           : texture.alpha == 1 || (!RTW_LATER && effect == 6) ? RTW_CUTOUT
                           : RTW_OPAQUE;
        RTWOpacity opacity = {0};
        // The later CARNORMALMAP and GLASS_REFLECT declarations have TEXCOORD0
        // immediately after XYZ. The converted facade uses that layout too.
        unsigned uv = RTW_LATER && (effect==5 || effect==25 || effect==0x00050019) ? 12 : 28;
        if (material != RTW_OPAQUE && (uv+8 > stride || !rtw_texture_opacity(c,texture,&opacity))) {
            ++c->missing;
            continue;
        }
        // The MW tree depth technique kills on diffuse s0.a < .4 even
        // when the TextureInfo record does not request fixed alpha testing.
        if (!RTW_LATER && effect == 6 && material == RTW_CUTOUT && texture.alpha != 1) {
            opacity.state |= RT_OPACITY_TEXKILL;
            opacity.reference = .4f*255;
        }
        if (omit.probe && p.section==omit.section && p.ordinal==omit.placement && draw==omit.submesh)
            rtw_probe_rays(c,p,material,opacity,vertex,count,stride,indices,first,size,base,uv);
        if (rtw_omits(p,draw,omit)) { ++c->omitted; continue; }
        float centre[2];
        BOOL leaves = rtw_leaves(p.name,effect,material);
        BOOL foliage = RTW_LATER ? leaves : effect==6;
        if (leaves) opacity.state |= RT_OPACITY_FOLIAGE;
        BOOL billboard = foliage && draws == 1 && rtw_billboard(vertex,count,stride,centre);
        RTWCaster row = {p.section,p.ordinal,draw,material,key,0,rtw_u32(header.data+16)};
        unsigned path_class = 0;
        if (c->path_rows) path_class = pane ? RT_PATH_GLASS :
            rtw_named(name,"prelit") || rtw_named(name,"worldprelit") ? RT_PATH_PRELIT : RT_PATH_MATTE;
        if (!rtw_append_draw(c,batch,unit,row,texture,world,vertex,stride,count,indices,first,size,base,uv,
                             opacity,billboard,centre,path_class)) return NO;
    }
    return found_groups == groups && (size_t)used*rtw_stride(prev) == vbuf.length;
}

static RTWSpan rtw_resolve(RTWCatalog *c, RTWPlacement p) {
    for (unsigned i = 0; i < 4; ++i) {
        uint32_t key = p.model[i];
        if (!key || key == 0xbe43edbb || key == 0x90f70174) continue;
        RTWSpan span = rtw_lookup(c->meshes,p.provider,key);
        if (span.data) return span;
    }
    RTWSpan children = rtw_lookup(c->hierarchies,0,p.hierarchy);
    if (children.length >= 12) {
        unsigned count = children.data[4];
        if (count <= (children.length-12)/16)
            for (unsigned i = 0; i < count; ++i) {
                RTWSpan span = rtw_lookup(c->meshes,p.provider,rtw_u32(children.data+12+16*i));
                if (span.data) return span;
            }
    }
    return (RTWSpan){0};
}

@interface RTWBuild : NSObject {
@public
    id<MTLAccelerationStructure> source, compact;
    MTLAccelerationStructureDescriptor *descriptor;
    NSUInteger scratch_offset, size_offset;
}
@end
@implementation RTWBuild
@end

typedef enum { RTW_BUILD, RTW_COMPACT } RTWStage;
static void rtw_encode(id<MTLCommandBuffer> command, const void *bytes, size_t size, NSArray *resources) {
    if (size != sizeof(RTWStage)) return;
    RTWStage stage; memcpy(&stage, bytes, size);
    NSArray<RTWBuild *> *builds = resources[0];
    id<MTLAccelerationStructureCommandEncoder> encoder = [command accelerationStructureCommandEncoder];
    encoder.label = stage == RTW_BUILD ? @"World acceleration structures" : @"Compact world acceleration structures";
    if (stage == RTW_BUILD) {
        id<MTLBuffer> scratch = resources[1], compact_sizes = resources[2];
        for (id<MTLAccelerationStructure> child in resources[3])
            [encoder useResource:child usage:MTLResourceUsageRead];
        for (RTWBuild *build in builds) {
            [encoder buildAccelerationStructure:build->source descriptor:build->descriptor scratchBuffer:scratch
                             scratchBufferOffset:build->scratch_offset];
            [encoder writeCompactedAccelerationStructureSize:build->source toBuffer:compact_sizes
                                                       offset:build->size_offset sizeDataType:MTLDataTypeULong];
        }
    } else {
        for (RTWBuild *build in builds)
            [encoder copyAndCompactAccelerationStructure:build->source toAccelerationStructure:build->compact];
    }
    [encoder endEncoding];
}

static BOOL rtw_commit(id<MTLCommandQueue> queue, NSArray *resources, RTWStage stage,
                       double *gpu_ms, double *encode_ms) {
    uint64_t start = host_ticks();
    id<MTLCommandBuffer> cmd = [queue commandBuffer];
    if (!cmd) return NO;
    rt_native_encode(cmd,rtw_encode,&stage,sizeof stage,resources);
    [cmd commit];
    *encode_ms += (host_ticks()-start)/1e6;
    [cmd waitUntilCompleted];
    if (cmd.GPUEndTime >= cmd.GPUStartTime && cmd.GPUStartTime > 0)
        *gpu_ms += (cmd.GPUEndTime-cmd.GPUStartTime)*1000;
    return cmd.status == MTLCommandBufferStatusCompleted;
}

typedef struct { NSUInteger scratch, uncompacted, compacted; double gpu_ms, encode_ms; } RTWBuildCost;
static BOOL rtw_build(id<MTLCommandQueue> queue, NSArray<RTWBuild *> *builds, NSArray *children,
                      id<MTLBuffer> __strong *scratch, RTWBuildCost *cost) {
    if (!builds.count) return YES;
    id<MTLDevice> device = queue.device;
    NSUInteger used = 0;
    for (RTWBuild *build in builds) {
        MTLAccelerationStructureSizes sizes = [device accelerationStructureSizesWithDescriptor:build->descriptor];
        used = (used+255)&~255ull;
        if (!sizes.accelerationStructureSize || sizes.buildScratchBufferSize > NSUIntegerMax-used)
            return NO;
        build->scratch_offset = used;
        used += sizes.buildScratchBufferSize;
        build->source = [device newAccelerationStructureWithSize:sizes.accelerationStructureSize];
        if (!build->source) return NO;
        cost->uncompacted += build->source.size;
    }
    if ((*scratch).length < MAX(used,1))
        *scratch = [device newBufferWithLength:MAX(used,1) options:MTLResourceStorageModePrivate];
    id<MTLBuffer> sizes = [device newBufferWithLength:8*builds.count options:MTLResourceStorageModeShared];
    if (!*scratch || !sizes) return NO;
    cost->scratch = (*scratch).length;
    for (NSUInteger i = 0; i < builds.count; ++i) builds[i]->size_offset = i*8;
    if (!rtw_commit(queue,@[builds,*scratch,sizes,children],RTW_BUILD,&cost->gpu_ms,&cost->encode_ms)) return NO;
    const uint64_t *compacted = sizes.contents;
    for (NSUInteger i = 0; i < builds.count; ++i) {
        RTWBuild *build = builds[i];
        if (!compacted[i] || compacted[i] > build->source.size) return NO;
        build->compact = [device newAccelerationStructureWithSize:compacted[i]];
        if (!build->compact) return NO;
        cost->compacted += build->compact.size;
    }
    return rtw_commit(queue,@[builds],RTW_COMPACT,&cost->gpu_ms,&cost->encode_ms);
}

static id<MTLBuffer> rtw_buffer(id<MTLDevice> device, NSData *data) {
    if (!data.length) return nil;
    return [device newBufferWithBytes:data.bytes length:data.length options:MTLResourceStorageModeShared];
}

static BOOL rtw_finish_batch(RTWCatalog *c, RTWBatch *batch, id<MTLBuffer> __strong *scratch) {
    if (!batch->vertices.length) return YES;
    id<MTLDevice> device = c->build_queue.device;
    id<MTLBuffer> vertices = rtw_buffer(device,batch->vertices);
    id<MTLBuffer> indices = rtw_buffer(device,batch->indices);
    id<MTLBuffer> primitive = rtw_buffer(device,batch->primitives);
    if (!vertices || !indices || (!primitive && batch->primitives.length)) return NO;
    NSUInteger input = vertices.length+indices.length+primitive.length;
    c->input_bytes = MAX(c->input_bytes,input*2);
    NSMutableArray<RTWBuild *> *builds = [NSMutableArray new];
    NSMutableArray<RTWUnit *> *dest = [NSMutableArray new];
    for (RTWUnit *unit in batch->units) {
        if (!unit->geometry.count) continue;
        if (unit->bounce_rows) {
            unit->bounce_geometry = (uint32_t)(c->bounce_geometry.length/sizeof(RTBounceGeometry));
            [c->bounce_geometry appendData:unit->bounce_rows];
            unit->bounce_rows = nil;
            if (unit->path_rows) {
                [c->path_rows appendData:unit->path_rows];
                unit->path_rows = nil;
            }
        }
        NSMutableArray *geometries = [NSMutableArray new];
        for (NSValue *value in unit->geometry) {
            RTWGeometry g; [value getValue:&g size:sizeof g];
            MTLAccelerationStructureTriangleGeometryDescriptor *d =
                [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
            d.vertexBuffer = vertices; d.vertexBufferOffset = g.vertices; d.vertexStride = 12;
            d.indexBuffer = indices; d.indexBufferOffset = g.indices; d.indexType = MTLIndexTypeUInt16;
            d.triangleCount = g.triangles;
            d.opaque = !g.cutout; d.intersectionFunctionTableOffset = 0;
            d.allowDuplicateIntersectionFunctionInvocation = NO;
            if (g.has_primitive_data) {
                d.primitiveDataBuffer = primitive; d.primitiveDataBufferOffset = g.primitives;
                d.primitiveDataStride = d.primitiveDataElementSize = sizeof(RTWOpacity);
            }
            [geometries addObject:d];
        }
        MTLPrimitiveAccelerationStructureDescriptor *descriptor = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
        descriptor.geometryDescriptors = geometries;
        RTWBuild *build = [RTWBuild new]; build->descriptor = descriptor;
        [builds addObject:build]; [dest addObject:unit];
        unit->geometry = nil;
    }
    RTWBuildCost cost = {0};
    if (!rtw_build(c->build_queue,builds,@[],scratch,&cost)) return NO;
    for (NSUInteger i = 0; i < builds.count; ++i) dest[i]->blas = builds[i]->compact;
    c->scratch_bytes = MAX(c->scratch_bytes,cost.scratch);
    c->build_as_bytes = MAX(c->build_as_bytes,c->blas_bytes+cost.uncompacted+cost.compacted);
    c->blas_bytes += cost.compacted; c->uncompacted_blas_bytes += cost.uncompacted;
    c->build_gpu_ms += cost.gpu_ms;
    return YES;
}

typedef struct {
    RTWSpan solid;
    BOOL separate;
} RTWSelection;

static BOOL rtw_marker(RTWCatalog *c, RTWPlacement p) {
    // The later loader treats both sentinels as absent eModels. Sound
    // emitters and native shadow/decal proxy solids contribute no surface.
    BOOL marker = YES;
    for (unsigned i = 0; i < 4; ++i)
        if (p.model[i] && p.model[i] != 0xbe43edbb && p.model[i] != 0x90f70174 &&
            ![c->empty_models containsObject:@(p.model[i])]) marker = NO;
    return marker || !strncasecmp(p.name,"SOUND_",6) || !strncasecmp(p.name,"SHADOW_",7) ||
        !strncasecmp(p.name,"SKY_",4) || rtw_shadow_proxy(p,(RTWSpan){0});
}

static void rtw_build_catalog(RTWCatalog *c, id<MTLDevice> device, RTWOmission omit) {
    if (rt_bounce_enabled() || rt_path_requested()
#if NFS_GAME == NFS_GAME_MW
        || rt_raycost_mode() == RAYCOST_SCENE || rt_gi_requested()
#endif
        ) {
        c->bounce_normals = [NSMutableData new];
        c->bounce_geometry = [NSMutableData new];
        c->bounce_colors = [NSMutableDictionary new];
    }
    if (c->error) return;
    c->build_queue = [device newCommandQueueWithMaxCommandBufferCount:2];
    if (!c->build_queue) { c->error = @"world build queue allocation failed"; return; }
    c->build_queue.label = @"Static world acceleration builds";
    if (rt_path_materials()) {
        c->path_uv = [NSMutableData new];
        c->path_rows = [NSMutableData new];
        c->path_textures = [NSMutableDictionary new];
    }
    const RTWSection *sections = c->sections.bytes;
    const RTWPlacement *list = c->placements.bytes;
    NSUInteger placements = c->placements.length/sizeof *list;
    NSMutableData *selections = [NSMutableData dataWithLength:placements*sizeof(RTWSelection)];
    RTWSelection *selected = selections.mutableBytes;
    NSMutableDictionary<NSNumber *, NSNumber *> *repeats = [NSMutableDictionary new];
    BOOL full_section[RTW_MAX_SECTIONS] = {0};
    for (NSUInteger i = 0; i < c->sections.length/sizeof *sections; ++i)
        full_section[sections[i].section] = sections[i].count != 0;
    for (NSUInteger i = 0; i < placements; ++i) @autoreleasepool {
        const RTWPlacement p = list[i];
        unsigned lod = c->lod_offset;
        // MW streams both sections (0072C85F). World-space terrain can
        // supply unique decks (942 above 902). Keep alternate props and
        // trees out, or distant duplicates shadow the near road.
        if (lod && p.section%100 >= lod && p.section%100 < 2*lod &&
            full_section[p.section-lod] &&
            (RTW_LATER || !(p.flags & 0x200) || strncasecmp(p.name,"TRN_",4))) continue;
        if ((p.flags&RTW_DISABLED) && p.override == UINT32_MAX) continue;
        if (rtw_race_barrier(p)) continue;
        RTWSpan found = rtw_resolve(c,p);
        if (!found.data) {
            if (rtw_marker(c,p)) ++c->noncasters;
            else {
                if (c->unresolved.length < 16*sizeof(uint32_t) && diag_on)
                    diag_event("rt-world model without provider %u:%u %.24s %08x",p.section,p.ordinal,p.name,p.model[0]);
                uint32_t index = (uint32_t)i;
                [c->unresolved appendBytes:&index length:sizeof index];
            }
            continue;
        }
        selected[i].solid = found;
        selected[i].separate = p.override != UINT32_MAX ||
            (omit.probe && p.section == omit.section && p.ordinal == omit.placement);
        NSNumber *key = @((uintptr_t)found.data);
        repeats[key] = @([repeats[key] unsignedIntValue]+1);
    }
    [c->unit_by_placement setLength:placements*sizeof(NSUInteger)];
    NSUInteger *unit_by_placement = c->unit_by_placement.mutableBytes;
    RTWBatch *batch = [RTWBatch new];
    id<MTLBuffer> scratch;
    NSMutableDictionary<NSNumber *, NSNumber *> *shared[2] = {[NSMutableDictionary new],[NSMutableDictionary new]};
    BOOL split_proxies = rt_sun_requested();
#if NFS_GAME == NFS_GAME_MW
    BOOL lamp_shadows = rt_shadow_requested();
    split_proxies |= lamp_shadows;
#endif
    for (NSUInteger k = 0; k < c->sections.length/sizeof *sections; ++k) @autoreleasepool {
        RTWSection s = sections[k];
        NSUInteger section_units[2] = {NSUIntegerMax,NSUIntegerMax};
        for (NSUInteger i = s.first; i < (NSUInteger)s.first+s.count; ++i) {
            RTWPlacement p = list[i];
            RTWSpan solid = selected[i].solid;
            unit_by_placement[i] = NSUIntegerMax;
            if (!solid.data) continue;
            unsigned proxy = split_proxies && rtw_directional_proxy(p);
            NSUInteger *section_unit = &section_units[proxy];
            NSNumber *key = @((uintptr_t)solid.data);
            BOOL probe_instance = omit.probe && p.section == omit.section && p.ordinal == omit.placement;
            BOOL instance = selected[i].separate || [repeats[key] unsignedIntValue] > 1;
#if NFS_GAME == NFS_GAME_MW
            if (!instance && lamp_shadows) instance = night_lamps_fixture_name(p.name,sizeof p.name);
#endif
            if (instance && !probe_instance && shared[proxy][key]) {
                unit_by_placement[i] = [shared[proxy][key] unsignedIntegerValue];
                continue;
            }
            NSUInteger index;
            if (instance || *section_unit == NSUIntegerMax) {
                index = c->units.count;
                RTWUnit *unit = rtw_unit(c,batch,instance ? UINT32_MAX : s.section);
                unit->directional_proxy = proxy != 0;
                if (!instance) *section_unit = index;
            } else index = *section_unit;
            RTWUnit *u = c->units[index];
            NSUInteger before = u->casters.length;
            if (!rtw_decode_mesh(c,batch,u,p,solid,instance ? NULL : p.world,omit)) {
                if (c->missing < 16 && diag_on)
                    diag_event("rt-world unresolved mesh %u:%u %.24s %08x",p.section,p.ordinal,p.name,p.model[0]);
                ++c->missing;
            }
            if (before == u->casters.length) ++c->noncasters;
            if (!instance || before != u->casters.length) unit_by_placement[i] = index;
            if (instance && !probe_instance) shared[proxy][key] = @(index);
        }
        if (batch->vertices.length+batch->indices.length+batch->primitives.length >= RTW_BATCH_BYTES ||
            batch->units.count >= 512) {
            if (!rtw_finish_batch(c,batch,&scratch)) { c->error = @"world BLAS build or compaction failed"; return; }
            batch = [RTWBatch new];
        }
    }
    if (!rtw_finish_batch(c,batch,&scratch)) { c->error = @"world BLAS build or compaction failed"; return; }
    // Even an all-opaque scene binds a valid backing buffer for any-hit.
    if (!c->opacity.length) [c->opacity increaseLengthBy:1];
    c->opacity_buffer = rtw_buffer(device,c->opacity);
    if (c->bounce_normals) {
        c->bounce_normal_buffer = rtw_buffer(device,c->bounce_normals);
        c->bounce_geometry_buffer = rtw_buffer(device,c->bounce_geometry);
        c->bounce_normals = nil;
        c->bounce_geometry = nil;
        c->bounce_colors = nil;
    }
    if (c->path_rows) {
        id<MTLBuffer> rows = rtw_buffer(device,c->path_rows), uv = rtw_buffer(device,c->path_uv);
        NSMutableArray *images = [NSMutableArray new];
        for (id image in c->path_textures.objectEnumerator) if (image != NSNull.null) [images addObject:image];
        if (rows && uv) c->path_materials = @[rows,uv,images];
        c->path_rows = c->path_uv = nil;
        c->path_textures = nil;
    }
    if (!c->opacity_buffer) { c->error = @"world opacity allocation failed"; return; }
    c->input_bytes = MAX(c->input_bytes,c->opacity.length*2);
    c->archives = nil; c->meshes = nil; c->textures = nil; c->hierarchies = nil;
    c->opacity_offsets = nil; c->opacity = nil; c->empty_models = nil; c->opacity_contents = nil;
}

@interface RTWGeneration : NSObject {
@public
    NSArray *bounce_payload;
    RTWCatalog *catalog;
    id<MTLAccelerationStructure> tlas;
    NSArray<id<MTLAccelerationStructure>> *children;
#if NFS_GAME == NFS_GAME_PRIVATE
    id sun_residency;
#endif
    NSData *instance_map;              // Metal instance_id -> placement or section unit
    NSData *flags;
    uint64_t serial;
    NSUInteger instances, covered[4], scratch_bytes, peak_as;
    double gpu_ms, wall_ms, prepare_ms, encode_ms;
    NSUInteger uncompacted;
    NSString *error;
    id<MTLComputePipelineState> probe_pipeline;
    id<MTLIntersectionFunctionTable> probe_filters;
    id<MTLBuffer> probe_input;
    BOOL probe_sent;
}
@end
@implementation RTWGeneration
@end

typedef struct {
    uint32_t unit, placement;          // placement == UINT32_MAX for a section batch
} RTWInstance;

static uint32_t rtw_active_flags(RTWPlacement p, NSData *snapshot, NSData *raw) {
    const RTWOverride *rows = snapshot.bytes;
    if (p.override >= snapshot.length/sizeof *rows) return p.flags;
    const RTWOverride *original = raw.bytes;
    if (original[p.override].section == rows[p.override].section &&
        original[p.override].ordinal == rows[p.override].ordinal)
        return (p.flags&0xffff0000u) | rows[p.override].flags;
    return p.flags;
}

static BOOL rtw_membership_changed(RTWCatalog *c, NSData *before, NSData *after) {
    if (!before) return YES;
    const RTWPlacement *p = c->placements.bytes;
    const NSUInteger *lookup = c->unit_by_placement.bytes;
    // Only resolve changed rows. Catalog loading validates each binding
    // against the original section and zero-based placement ordinal.
    const RTWSection *sections = c->sections.bytes;
    const RTWOverride *rows = c->overrides.bytes, *old = before.bytes, *now = after.bytes;
    size_t count = c->overrides.length/sizeof *rows;
    for (size_t j = 0; j < count; ++j) {
        if (!memcmp(old+j,now+j,sizeof *rows)) continue;
        unsigned section = rows[j].section, ordinal = rows[j].ordinal;
        int index = section < RTW_MAX_SECTIONS ? c->section_index[section] : -1;
        if (index < 0 || ordinal >= sections[index].count) continue;
        NSUInteger i = sections[index].first + ordinal;
        if (p[i].override != j || lookup[i] == NSUIntegerMax ||
            !c->units[lookup[i]]->blas) continue;
        uint32_t a = rtw_active_flags(p[i],before,c->overrides);
        uint32_t b = rtw_active_flags(p[i],after,c->overrides);
        if ((a^b)&RTW_DISABLED) return YES;
        if (!(a&RTW_DISABLED) && (p[i].flags&0x800000) && ((a^b)&RTW_MIRROR)) return YES;
    }
    return NO;
}

static const float rtw_identity[12] = {1,0,0, 0,1,0, 0,0,1, 0,0,0};

static void rtw_instance(MTLAccelerationStructureInstanceDescriptor *desc, unsigned index,
                         const float *world, BOOL mirrored) {
    memset(desc,0,sizeof *desc);
    for (unsigned i = 0; i < 4; ++i)
        memcpy(&desc->transformationMatrix.columns[i],world+3*i,12);
    if (mirrored) for (unsigned i = 0; i < 3; ++i) desc->transformationMatrix.columns[i].x *= -1;
    desc->options = MTLAccelerationStructureInstanceOptionDisableTriangleCulling;
    desc->mask = 0xff; desc->accelerationStructureIndex = index;
}

static void rtw_admit(RTWGeneration *g, NSMutableData *desc, NSMutableData *map, NSMutableArray *children,
                      NSUInteger *indices, unsigned index, unsigned placement,
                      const float world[12], BOOL mirrored) {
    RTWUnit *unit = g->catalog->units[index];
    if (!unit->blas) return;
    if (indices[index] == NSUIntegerMax) {
        indices[index] = children.count;
        [children addObject:unit->blas];
    }
    MTLAccelerationStructureInstanceDescriptor row;
    rtw_instance(&row,(unsigned)indices[index],world,mirrored);
    if (unit->directional_proxy) row.mask = RT_WORLD_PROXY_MASK;
    [desc appendBytes:&row length:sizeof row];
    RTWInstance owner = {index,placement};
    [map appendBytes:&owner length:sizeof owner];
    const RTWCaster *casters = unit->casters.bytes;
    for (NSUInteger i = 0; i < unit->casters.length/sizeof *casters; ++i) ++g->covered[casters[i].material];
}

id rt_world_make_residency(id<MTLDevice> device, NSArray<id<MTLAccelerationStructure>> *children) {
    if (!children.count) return nil;
    if (@available(macOS 15.0, *)) {
        MTLResidencySetDescriptor *d = [NSClassFromString(@"MTLResidencySetDescriptor") new];
        d.label = @"ray world BLAS";
        d.initialCapacity = children.count;
        id<MTLResidencySet> set = [(id)device newResidencySetWithDescriptor:d error:nil];
        if (!set) return nil;
        id<MTLAllocation> __unsafe_unretained allocations[256];
        for (NSUInteger i = 0; i < children.count; i += 256) {
            NSUInteger count = MIN(256,children.count-i);
            [children getObjects:(id __unsafe_unretained *)allocations range:NSMakeRange(i,count)];
            [set addAllocations:allocations count:count];
        }
        [set commit];
        [set requestResidency];
        return set;
    }
    return nil;
}

static RTWGeneration *rtw_generation(RTWCatalog *catalog, NSData *flags, uint64_t serial) {
    uint64_t start = host_ticks();
    RTWGeneration *g = [RTWGeneration new];
    g->catalog = catalog; g->serial = serial; g->flags = flags;
    id<MTLDevice> device = catalog->build_queue.device;
    NSUInteger units = catalog->units.count;
    NSMutableData *descriptors = [NSMutableData new], *map = [NSMutableData new];
    NSMutableArray *children = [NSMutableArray new];
    NSMutableData *index_data = [NSMutableData dataWithLength:units*sizeof(NSUInteger)];
    NSUInteger *indices = index_data.mutableBytes;
    memset(indices,0xff,index_data.length);
    for (NSUInteger i = 0; i < units; ++i) {
        RTWUnit *unit = catalog->units[i];
        if (unit->section != UINT32_MAX)
            rtw_admit(g,descriptors,map,children,indices,(unsigned)i,UINT32_MAX,rtw_identity,NO);
    }
    const RTWPlacement *placements = catalog->placements.bytes;
    const NSUInteger *lookup = catalog->unit_by_placement.bytes;
    for (NSUInteger i = 0; i < catalog->placements.length/sizeof *placements; ++i) {
        if (lookup[i] == NSUIntegerMax || catalog->units[lookup[i]]->section != UINT32_MAX) continue;
        RTWPlacement p = placements[i];
        uint32_t active = rtw_active_flags(p,flags,catalog->overrides);
        if (active & RTW_DISABLED) continue;
        BOOL mirrored = (p.flags & 0x800000) && ((active ^ p.flags) & RTW_MIRROR);
        rtw_admit(g,descriptors,map,children,indices,(unsigned)lookup[i],(unsigned)i,p.world,mirrored);
    }
    g->instances = map.length/sizeof(RTWInstance);
    if (!g->instances) { g->error = @"empty world acceleration structure"; return g; }
    MTLInstanceAccelerationStructureDescriptor *desc = [MTLInstanceAccelerationStructureDescriptor descriptor];
    desc.instanceDescriptorBuffer = rtw_buffer(device,descriptors);
    desc.instancedAccelerationStructures = children;
    desc.instanceCount = g->instances;
    RTWBuild *build = [RTWBuild new]; build->descriptor = desc;
    RTWBuildCost cost = {0};
    id<MTLBuffer> scratch;
    if (catalog->bounce_geometry_buffer && catalog->bounce_normal_buffer) {
        NSMutableData *data = [NSMutableData dataWithLength:g->instances*sizeof(RTBounceInstance)];
        RTBounceInstance *rows = data.mutableBytes;
        const MTLAccelerationStructureInstanceDescriptor *input = descriptors.bytes;
        const RTWInstance *owners = map.bytes;
        for (NSUInteger i = 0; i < g->instances; ++i) {
            for (unsigned j = 0; j < 3; ++j)
                memcpy(rows[i].basis[j],&input[i].transformationMatrix.columns[j],12);
            rows[i].geometry = catalog->units[owners[i].unit]->bounce_geometry;
        }
        id<MTLBuffer> instances = rtw_buffer(device,data);
        if (instances) g->bounce_payload = @[instances,catalog->bounce_geometry_buffer,catalog->bounce_normal_buffer];
    }
    g->prepare_ms = (host_ticks()-start)/1e6;
    if (!desc.instanceDescriptorBuffer || !rtw_build(catalog->build_queue,@[build],children,&scratch,&cost)) {
        g->error = @"world TLAS build or compaction failed"; return g;
    }
    g->tlas = build->compact; g->children = children; g->instance_map = map;
#if NFS_GAME == NFS_GAME_PRIVATE
    if (rt_quality_requested() && rt_sun_requested())
        g->sun_residency = rt_world_make_residency(device,children);
#endif
    g->gpu_ms = cost.gpu_ms; g->scratch_bytes = cost.scratch;
    g->peak_as = cost.uncompacted+cost.compacted;
    g->wall_ms = (host_ticks()-start)/1e6;
    g->encode_ms = cost.encode_ms;
    g->uncompacted = cost.uncompacted;
    return g;
}

#import <os/lock.h>

static const char rtw_opacity_msl[] = RT_OPACITY_INTERSECTION_MSL;

static const char rtw_probe_msl[] =
"struct ProbeRay { packed_float3 origin, direction; float start, end; };\n"
"kernel void world_probe(instance_acceleration_structure scene [[buffer(0)]],\n"
" intersection_function_table<triangle_data,instancing> filters [[buffer(1)]],\n"
" const device ProbeRay *rays [[buffer(2)]],device uint2 *hits [[buffer(3)]],\n"
" uint i [[thread_position_in_grid]]) {\n"
" ray r; r.origin=rays[i].origin; r.direction=rays[i].direction;\n"
" r.min_distance=rays[i].start; r.max_distance=rays[i].end;\n"
" intersector<triangle_data,instancing> q; q.assume_geometry_type(geometry_type::triangle);\n"
" auto hit=q.intersect(r,scene,0xff,filters);\n"
" hits[i]=hit.type==intersection_type::none ? uint2(0) : uint2(hit.instance_id+1,hit.geometry_id);\n"
"}\n";

id<MTLComputePipelineState> rt_scene_probe_pipeline(id<MTLDevice> device, id<MTLFunction> *any_hit) {
    NSError *error = nil;
    NSString *source = [NSString stringWithFormat:@"%s%s",rtw_opacity_msl,rtw_probe_msl];
    id<MTLLibrary> lib = [device newLibraryWithSource:source options:nil error:&error];
    *any_hit = [lib newFunctionWithName:@"world_cutout"];
    MTLComputePipelineDescriptor *desc = [MTLComputePipelineDescriptor new];
    desc.computeFunction = [lib newFunctionWithName:@"world_probe"];
    if (!*any_hit || !desc.computeFunction) {
        if (diag_on) diag_event("ray scene probe shader: %s",error.localizedDescription.UTF8String ?: "missing functions");
        return nil;
    }
    desc.linkedFunctions = [MTLLinkedFunctions new];
    desc.linkedFunctions.functions = @[*any_hit];
    id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithDescriptor:desc options:0 reflection:nil error:&error];
    if (!pipeline && diag_on) diag_event("ray scene probe pipeline: %s",error.localizedDescription.UTF8String);
    return pipeline;
}

id<MTLIntersectionFunctionTable> rt_scene_probe_filters(id<MTLComputePipelineState> pipeline,
                                                        id<MTLFunction> any_hit, id<MTLBuffer> atlas) {
    if (!pipeline || !any_hit) return nil;
    MTLIntersectionFunctionTableDescriptor *fd = [MTLIntersectionFunctionTableDescriptor new];
    fd.functionCount = 1;
    id<MTLIntersectionFunctionTable> filters = [pipeline newIntersectionFunctionTableWithDescriptor:fd];
    [filters setFunction:[pipeline functionHandleWithFunction:any_hit] atIndex:0];
    [filters setBuffer:atlas offset:0 atIndex:0];
    return filters;
}

static void rtw_prepare_probe(RTWGeneration *g) {
    if (!g->tlas || !g->catalog->probe_found[0]) return;
    id<MTLDevice> device = g->catalog->build_queue.device;
    id<MTLFunction> any_hit;
    id<MTLComputePipelineState> pipeline = rt_scene_probe_pipeline(device,&any_hit);
    id<MTLIntersectionFunctionTable> filters = rt_scene_probe_filters(pipeline,any_hit,g->catalog->opacity_buffer);
    if (!filters) return;
    g->probe_pipeline = pipeline; g->probe_filters = filters;
    float rays[2][8];
    memcpy(rays,g->catalog->probe_rays,sizeof rays);
    RTWOmission target = rtw_omission;
    int section = target.section < RTW_MAX_SECTIONS ? g->catalog->section_index[target.section] : -1;
    if (section >= 0 && g->catalog->sections.length) {
        const RTWSection *s = (const RTWSection *)g->catalog->sections.bytes+section;
        if (target.placement < s->count) {
            RTWPlacement p = ((const RTWPlacement *)g->catalog->placements.bytes)[s->first+target.placement];
            uint32_t active = rtw_active_flags(p,g->flags,g->catalog->overrides);
            if ((p.flags&0x800000) && ((active^p.flags)&RTW_MIRROR)) {
                for (unsigned i = 0; i < 2; ++i) {
                    rays[i][0] = 2*p.world[9]-rays[i][0];
                    rays[i][3] *= -1;
                }
            }
        }
    }
    g->probe_input = [device newBufferWithBytes:rays length:sizeof rays options:MTLResourceStorageModeShared];
}

static const char *const rtw_regions[] = { "L2RA", "L5RA", "L5RB" };
static NSArray<NSString *> *rtw_paths;
static NSString *rtw_track_paths[2], *rtw_global_paths[4];
static unsigned rtw_region;
static dispatch_queue_t rtw_worker;
static os_unfair_lock rtw_lock = OS_UNFAIR_LOCK_INIT;
static RTWCatalog *rtw_completed_catalog, *rtw_catalog;
static RTWGeneration *rtw_completed_generation, *rtw_current_generation;
static NSData *rtw_requested_flags, *rtw_file_identity;
static uint64_t rtw_mount_ticket, rtw_requested_generation, rtw_hook_ns, rtw_native_serial;
static uint64_t rtw_next_override_check;
static BOOL rtw_generation_pending;
#if NFS_GAME == NFS_GAME_MW
// A change starts a build at once; a burst of hits shares one per quarter second (3-4 ms GPU each).
static const uint64_t rtw_override_interval_ns = 250000000ull;
#else
static const uint64_t rtw_override_interval_ns = 1000000000ull;
#endif
static uint32_t rtw_override_address, rtw_override_bytes;
static uint32_t rtw_loaded[RTW_MAX_SECTIONS];
static FILE *rtw_log;

static int rtw_track_file(const char *base) {
    BOOL stream = !strncasecmp(base,"STREAM",6);
    if (stream) base += 6;
    if (strlen(base) != 8 || strcasecmp(base+4,".BUN")) return 0;
    for (int i = RTW_LATER ? 1 : 0; i < (RTW_LATER ? 3 : 1); ++i)
        if (!strncasecmp(base,rtw_regions[i],4)) return 2*(i+1)+stream;
    return 0;
}

enum { RTW_GLOBAL_PATH = 8 };

int rt_world_path_kind(const char *guest) {
    const char *base = guest, *parent = NULL;
    for (const char *p = guest; *p; ++p) if (*p == '/' || *p == '\\') {
        parent = base; base = p+1;
    }
    if (!parent || base-parent != 7) return 0;
    if (!strncasecmp(parent,"TRACKS",6)) return rtw_track_file(base);
    if (strncasecmp(parent,"GLOBAL",6)) return 0;
    if (!strcasecmp(base,"GLOBALA.BUN")) return RTW_GLOBAL_PATH;
    if (!strcasecmp(base,"GLOBALB.BUN") || !strcasecmp(base,"GLOBALB.LZC")) return RTW_GLOBAL_PATH+1;
    if (!strcasecmp(base,"INGAMEA.BUN")) return RTW_GLOBAL_PATH+2;
    if (!strcasecmp(base,"INGAMEB.BUN") || !strcasecmp(base,"INGAMEB.LZC")) return RTW_GLOBAL_PATH+3;
    return 0;
}

static void rtw_schedule_catalog(NSString *region, NSArray<NSString *> *paths) {
    if (!rtw_worker) rtw_worker = dispatch_queue_create("world acceleration loader", DISPATCH_QUEUE_SERIAL);
    os_unfair_lock_lock(&rtw_lock);
    uint64_t ticket = ++rtw_mount_ticket;
    rtw_completed_catalog = nil; rtw_completed_generation = nil;
    os_unfair_lock_unlock(&rtw_lock);
    RTWCatalog *cached = rtw_catalog;
    rt_world_reset();
    rtw_catalog = nil;
    RTWOmission omit = rtw_omission;
    dispatch_async(rtw_worker, ^{
        @autoreleasepool {
            os_unfair_lock_lock(&rtw_lock);
            BOOL current = ticket == rtw_mount_ticket;
            os_unfair_lock_unlock(&rtw_lock);
            if (!current) return;
            uint64_t start = host_ticks();
            id<MTLDevice> device = MTLCreateSystemDefaultDevice();
            RTWCatalog *catalog;
            if (rt_scene_supported(device)) {
                catalog = rtw_read(region,paths,cached);
                if (catalog != cached) {
                    if (cached) catalog->overlap_bytes = cached->blas_bytes+cached->opacity_buffer.length;
                    rtw_build_catalog(catalog,device,omit);
                }
            } else {
                catalog = [RTWCatalog new]; catalog->region = region;
                catalog->error = @"Metal ray tracing unavailable";
            }
            if (catalog != cached) catalog->load_ms = (host_ticks()-start)/1e6;
            os_unfair_lock_lock(&rtw_lock);
            if (ticket == rtw_mount_ticket) rtw_completed_catalog = catalog;
            os_unfair_lock_unlock(&rtw_lock);
        }
    });
}

void rt_world_mount(const char *guest, const char *host,
                    int (*resolve_asset)(const char *, char *, unsigned long)) {
    int kind = rt_world_path_kind(guest);
    if (!kind) return;
    @autoreleasepool {
        NSString *opened = [NSFileManager.defaultManager stringWithFileSystemRepresentation:host
                                                                                      length:strlen(host)];
        if (!opened) return;
        if (kind >= RTW_GLOBAL_PATH) rtw_global_paths[kind-RTW_GLOBAL_PATH] = opened;
        else {
            if (rtw_region != (unsigned)kind/2) {
                rtw_region = (unsigned)kind/2;
                rtw_track_paths[0] = rtw_track_paths[1] = nil;
            }
            rtw_track_paths[kind&1] = opened;
        }
        if (!rtw_region) return;
        // Successful guest opens take precedence. Before the companion opens,
        // use the same case folding and registered overrides as CreateFileA.
        const char *name = rtw_regions[rtw_region-1];
        char index_file[64], stream_file[64], path[4096];
        snprintf(index_file,sizeof index_file,"TRACKS/%s.BUN",name);
        snprintf(stream_file,sizeof stream_file,"TRACKS/STREAM%s.BUN",name);
        const char *asset[] = {index_file,stream_file,"GLOBAL/GLOBALA.BUN","GLOBAL/GLOBALB.BUN",
                              "GLOBAL/InGameA.bun","GLOBAL/InGameB.bun"};
        NSMutableArray<NSString *> *paths = [NSMutableArray new];
        NSMutableData *identity = [NSMutableData new];
        for (unsigned i = 0; i < sizeof asset/sizeof *asset; ++i) {
            NSString *value = i < 2 ? rtw_track_paths[i] : rtw_global_paths[i-2];
            if (!value) {
                if (!resolve_asset(asset[i],path,sizeof path)) return;
                value = [NSFileManager.defaultManager stringWithFileSystemRepresentation:path length:strlen(path)];
                if (!value) return;
            }
            [paths addObject:value];
            struct stat status = {0};
            stat(value.fileSystemRepresentation,&status);
            uint64_t token[] = {(uint64_t)status.st_dev,(uint64_t)status.st_ino,(uint64_t)status.st_size,
                (uint64_t)status.st_mtimespec.tv_sec,(uint64_t)status.st_mtimespec.tv_nsec,
                (uint64_t)status.st_ctimespec.tv_sec,(uint64_t)status.st_ctimespec.tv_nsec};
            [identity appendBytes:token length:sizeof token];
        }
        if ([rtw_paths isEqualToArray:paths] && [rtw_file_identity isEqualToData:identity]) return;
        rtw_paths = paths; rtw_file_identity = identity;
        rtw_schedule_catalog(@(name),paths);
    }
}

void rt_world_scenery_loaded(uint32_t chunk, uint32_t header) {
    uint64_t start = host_ticks();
    if (chunk && M32(chunk) == 0x34108u) {
        rtw_override_address = chunk+8;
        rtw_override_bytes = M32(chunk+4)/6*6;
    }
    if (header && M32(header+12) < RTW_MAX_SECTIONS) {
        rtw_loaded[M32(header+12)] = header;
        ++rtw_native_serial;
    }
    rtw_hook_ns += host_ticks()-start;
}

void rt_world_scenery_unloaded(uint32_t chunk, uint32_t header) {
    uint64_t start = host_ticks();
    if (chunk && chunk+8 == rtw_override_address) rtw_override_address = rtw_override_bytes = 0;
    if (header && M32(header+12) < RTW_MAX_SECTIONS && rtw_loaded[M32(header+12)] == header) {
        rtw_loaded[M32(header+12)] = 0;
        ++rtw_native_serial;
    }
    rtw_hook_ns += host_ticks()-start;
}

#if NFS_GAME == NFS_GAME_PRIVATE
void carbon_rt_world_scenery(Cpu *c, void (*original)(Cpu *)) {
    if (!rt_world_enabled()) { original(c); return; }
    uint32_t chunk = M32(c->esp+4), header = 0;
    if (chunk && M32(chunk) == 0x80034100u) {
        uint64_t end = (uint64_t)chunk+8+M32(chunk+4);
        for (uint64_t at = chunk+8ull; at+8<=end && at+8<UINT32_MAX;) {
            uint64_t next = at+8+M32(at+4), aligned = (at+23)&~15ull;
            if (next > end) break;
            if (M32(at) == 0x34101u && aligned+68 <= next) { header = (uint32_t)aligned; break; }
            at = next;
        }
    }
    original(c);
    if (c->eax & 0xff) rt_world_scenery_loaded(chunk,header);
}
#endif

typedef struct {
    unsigned sections, placements, mismatches, absent_bound, absent_empty, absent_seen;
} RTWResident;

static void rtw_resident_section(RTWCatalog *c, uint32_t header, RTWResident *result) {
    uint32_t number = M32(header+12), infos = M32(header+24), nm = M32(header+28);
    uint32_t rows = M32(header+32), count = M32(header+36);
    ++result->sections; result->placements += count;
    const RTWSection *s = c->sections.bytes;
    int i = number < RTW_MAX_SECTIONS ? c->section_index[number] : -1;
    if (i >= 0 && s[i].count == count) {
        const RTWPlacement *list = (const RTWPlacement *)c->placements.bytes+s[i].first;
        for (unsigned p = 0; p < count; ++p) {
            uint32_t model = M16(rows+RTW_INSTANCE_WIDTH*p+RTW_INFO);
            if (model >= nm || memcmp(G+infos+72*model+24,list[p].model,16))
                ++result->mismatches;
        }
        const uint32_t *unresolved = c->unresolved.bytes;
        for (NSUInteger q = 0; q < c->unresolved.length/sizeof *unresolved; ++q) {
            if (unresolved[q] < s[i].first || unresolved[q]-s[i].first >= count) continue;
            uint32_t ordinal = unresolved[q]-s[i].first;
            uint32_t index = M16(rows+RTW_INSTANCE_WIDTH*ordinal+RTW_INFO);
            if (index >= nm) continue;
            const uint32_t model = infos+72*index;
            BOOL present = NO;
            for (unsigned k = 0; k < 4; ++k) {
                uint32_t ref = M32(model+40+k*4);
                uint32_t solid = ref ? M32(ref+12) : 0;
                uint32_t mesh = solid ? M32(solid) : 0;
                present |= mesh && M32(mesh+16);
            }
            ++result->absent_seen;
            if (present) ++result->absent_bound; else ++result->absent_empty;
        }
        return;
    }
    result->mismatches += count;
}

static RTWResident rtw_resident(RTWCatalog *catalog) {
    RTWResident result = {0};
#if NFS_GAME == NFS_GAME_PRIVATE
    const uint32_t end = RTW_SECTION_HEAD;
    for (uint32_t header = M32(end), depth = 0; header && header != end && depth < RTW_MAX_SECTIONS;
         header = M32(header), ++depth) rtw_resident_section(catalog,header,&result);
#else
    for (unsigned i = 0; i < RTW_MAX_SECTIONS; ++i)
        if (rtw_loaded[i]) rtw_resident_section(catalog,rtw_loaded[i],&result);
#endif
    return result;
}

static RTWResident rtw_live_resident;
static uint64_t rtw_resident_signature;
static unsigned rtw_native_failed;

static uint64_t rtw_native_signature(void) {
#if NFS_GAME == NFS_GAME_PRIVATE
    uint64_t signature = 14695981039346656037ull;
    for (uint32_t at = M32(RTW_SECTION_HEAD), n = 0;
         at && at != RTW_SECTION_HEAD && n < RTW_MAX_SECTIONS; at = M32(at), ++n)
        signature = (signature^at^((uint64_t)M32(at+12)<<32))*1099511628211ull;
    return signature ^ rtw_native_serial;
#else
    return rtw_native_serial;
#endif
}

static const void *rtw_flag_bytes(RTWCatalog *c) {
    // Carbon's unloader clears the table independently of the load hook.
#if NFS_GAME == NFS_GAME_PRIVATE
    uint32_t size, address = rtw_guest_overrides(&size);
#else
    uint32_t address = rtw_override_address, size = rtw_override_bytes;
#endif
    if (!address || !size || size != c->overrides.length || (uint64_t)address+size > 1ull<<32)
        return c->overrides.bytes;
    return G+address;
}

static void rtw_schedule_generation(RTWCatalog *c, NSData *flags, uint64_t serial) {
    uint64_t ticket = rtw_mount_ticket;
    dispatch_async(rtw_worker, ^{
        @autoreleasepool {
            RTWGeneration *g = rtw_generation(c,flags,serial);
            if (diag_on && rtw_omission.probe) rtw_prepare_probe(g);
            os_unfair_lock_lock(&rtw_lock);
            if (ticket == rtw_mount_ticket) rtw_completed_generation = g;
            os_unfair_lock_unlock(&rtw_lock);
        }
    });
}

static void rtw_dump(RTWGeneration *g, NSString *directory) {
    if (!directory || g->error) return;
    dispatch_async(rtw_worker, ^{
        @autoreleasepool {
            NSString *prefix = [directory stringByAppendingPathComponent:
                                  [NSString stringWithFormat:@"rt-world-%llu",g->serial]];
            // Fixed little-endian identity rows for an independent offline
            // set comparison. No model positions or game geometry are dumped.
            NSString *path = [prefix stringByAppendingPathExtension:@"cas"];
            FILE *file = fopen(path.fileSystemRepresentation,"wb");
            if (!file) return;
            const RTWInstance *instances = g->instance_map.bytes;
            const RTWPlacement *placements = g->catalog->placements.bytes;
            for (NSUInteger i = 0; i < g->instances; ++i) {
                RTWInstance inst = instances[i];
                RTWUnit *u = g->catalog->units[inst.unit];
                const RTWCaster *rows = u->casters.bytes;
                for (NSUInteger k = 0; k < u->casters.length/sizeof *rows; ++k) {
                    RTWCaster row = rows[k];
                    if (inst.placement != UINT32_MAX) {
                        row.section = placements[inst.placement].section;
                        row.ordinal = placements[inst.placement].ordinal;
                    }
                    fwrite(&row,sizeof row,1,file);
                }
            }
            fclose(file);
            path = [prefix stringByAppendingPathExtension:@"flags"];
            file = fopen(path.fileSystemRepresentation,"wb");
            if (file) {
                fwrite(g->flags.bytes,1,g->flags.length,file);
                fclose(file);
            }
        }
    });
}

static void rtw_encode_probe(id<MTLCommandBuffer> command, const void *bytes, size_t size, NSArray *resources) {
    if (size != sizeof(uint64_t)) return;
    uint64_t frame; memcpy(&frame,bytes,size);
    RTWGeneration *g = resources[0];
    id<MTLBuffer> output = resources[1];
    RTWCatalog *c = g->catalog;
    unsigned count = c->probe_found[1] ? 2 : 1;
    id<MTLComputeCommandEncoder> e = [command computeCommandEncoder];
    e.label = @"Static world caster probe";
    [e setComputePipelineState:g->probe_pipeline];
    [e setAccelerationStructure:g->tlas atBufferIndex:0];
    [e setIntersectionFunctionTable:g->probe_filters atBufferIndex:1];
    [e setBuffer:g->probe_input offset:0 atIndex:2];
    [e setBuffer:output offset:0 atIndex:3];
    for (id<MTLAccelerationStructure> child in g->children) [e useResource:child usage:MTLResourceUsageRead];
    [e useResource:c->opacity_buffer usage:MTLResourceUsageRead];
    [e dispatchThreads:MTLSizeMake(count,1,1) threadsPerThreadgroup:MTLSizeMake(count,1,1)];
    [e endEncoding];
    RTWOmission probe = rtw_omission;
    FILE *log = rtw_log;
    [command addCompletedHandler:^(id<MTLCommandBuffer> cb) {
        const uint32_t *hit = output.contents;
        BOOL target[2] = {0,0};
        const RTWInstance *map = g->instance_map.bytes;
        const RTWPlacement *list = c->placements.bytes;
        if (cb.status == MTLCommandBufferStatusCompleted) for (unsigned ray = 0; ray < count; ++ray) {
            if (!hit[2*ray] || hit[2*ray] > g->instances) continue;
            RTWInstance instance = map[hit[2*ray]-1];
            RTWUnit *unit = c->units[instance.unit];
            unsigned geometry = hit[2*ray+1];
            if (geometry >= unit->casters.length/sizeof(RTWCaster)) continue;
            RTWCaster r = ((const RTWCaster *)unit->casters.bytes)[geometry];
            if (instance.placement != UINT32_MAX) {
                r.section = list[instance.placement].section; r.ordinal = list[instance.placement].ordinal;
            }
            target[ray] = r.section==probe.section && r.ordinal==probe.placement && r.submesh==probe.submesh;
        }
        flockfile(log);
        fprintf(log,"probe frame=%llu serial=%llu caster=%u:%u:%u material=%u rays=%u solid_hit=%u hole_hit=%u omitted=%u status=%lu\n",
                frame,g->serial,probe.section,probe.placement,probe.submesh,c->probe_material,count,
                target[0],target[1],probe.active,(unsigned long)cb.status);
        fflush(log); funlockfile(log);
    }];
}

static NSData *rtw_changed_flags(RTWCatalog *c, BOOL control) {
    const void *flags = rtw_flag_bytes(c);
    size_t size = c->overrides.length;
    if (!control && rtw_requested_flags && (!size || !memcmp(flags,rtw_requested_flags.bytes,size))) return nil;
    NSData *next = [NSData dataWithBytes:flags length:size];
    BOOL changed = control || rtw_membership_changed(c,rtw_requested_flags,next);
    rtw_requested_flags = next;
    return changed ? next : nil;
}

void rt_world_reset(void) {
    rtw_current_generation = nil;
    rtw_requested_flags = nil;
    rtw_next_override_check = 0;
    rtw_generation_pending = NO;
    rtw_live_resident = (RTWResident){0};
    rtw_resident_signature = UINT64_MAX;
    rtw_native_failed = 0;
}
id<MTLAccelerationStructure> rt_world_tlas(void) {
    RTWGeneration *g = rtw_current_generation;
    return g && !g->error && !g->catalog->missing && !g->catalog->omitted &&
        !rtw_native_failed && !rtw_live_resident.mismatches ? g->tlas : nil;
}
id<MTLBuffer> rt_world_opacity_atlas(void) { return rtw_current_generation ? rtw_current_generation->catalog->opacity_buffer : nil; }
NSArray<id<MTLAccelerationStructure>> *rt_world_blas(void) { return rtw_current_generation ? rtw_current_generation->children : nil; }
#if NFS_GAME == NFS_GAME_PRIVATE
id rt_world_sun_residency(void) { return rtw_current_generation ? rtw_current_generation->sun_residency : nil; }
#endif
NSArray *rt_world_bounce_payload(void) {
    return rtw_current_generation ? rtw_current_generation->bounce_payload : nil;
}
NSArray *rt_world_path_materials(void) {
    return rtw_current_generation ? rtw_current_generation->catalog->path_materials : nil;
}
int rt_world_has_cutouts(void) { return rtw_current_generation && rtw_current_generation->covered[RTW_CUTOUT] != 0; }

#if NFS_GAME == NFS_GAME_MW
uint32_t rt_world_lamp_instance(uint32_t fixture) {
    RTWGeneration *generation = rtw_current_generation;
    unsigned section = fixture >> 16, ordinal = fixture & 0xffff;
    if (!generation || !ordinal || section >= RTW_MAX_SECTIONS) return 0;
    RTWCatalog *catalog = generation->catalog;
    int index = catalog->section_index[section];
    if (index < 0) return 0;
    const RTWSection *sections = catalog->sections.bytes;
    if (ordinal > sections[index].count) return 0;
    uint32_t placement = sections[index].first + ordinal - 1;
    // The section batches precede the individually instanced, ordered placements.
    const RTWInstance *instances = generation->instance_map.bytes;
    NSUInteger lo = 0, hi = generation->instances;
    while (lo < hi) {
        NSUInteger mid = lo + (hi - lo) / 2;
        uint32_t candidate = instances[mid].placement;
        if (candidate == UINT32_MAX || candidate < placement) lo = mid + 1;
        else hi = mid;
    }
    return lo < generation->instances && instances[lo].placement == placement ? (uint32_t)lo + 1 : 0;
}

NSData *rt_world_caster_indices(const RTWorldCasterKey *keys, unsigned count) {
    RTWGeneration *generation = rtw_current_generation;
    if (!generation || !count) return NSData.data;
    RTWCatalog *catalog = generation->catalog;
    const RTWSection *sections = catalog->sections.bytes;
    const RTWPlacement *placements = catalog->placements.bytes;
    const RTWInstance *instances = generation->instance_map.bytes;
    NSMutableData *indices = [NSMutableData new];
    for (NSUInteger i=0; i<generation->instances; ++i) {
        RTWInstance instance = instances[i];
        RTWUnit *unit = catalog->units[instance.unit];
        const RTWCaster *casters = unit->casters.bytes;
        BOOL batched = instance.placement == UINT32_MAX;
        RTWPlacement placement = {0};
        if (!batched) placement = placements[instance.placement];
        for (unsigned j=0; j<count; ++j) {
            uint32_t section = keys[j].section, ordinal = keys[j].placement;
            int index = section < RTW_MAX_SECTIONS ? catalog->section_index[section] : -1;
            if (index < 0 || ordinal >= sections[index].count) continue;
            if (!batched && (placement.section != section || placement.ordinal != ordinal)) continue;
            for (NSUInteger geometry=0; geometry<unit->casters.length/sizeof(*casters); ++geometry) {
                if (batched && (casters[geometry].section != section || casters[geometry].ordinal != ordinal)) continue;
                uint32_t pair[2] = {(uint32_t)i+1,(uint32_t)geometry};
                [indices appendBytes:pair length:sizeof pair];
            }
        }
    }
    return indices;
}
#endif

RTWorldHitLogger rt_world_hit_logger(void) {
    RTWGeneration *generation = rtw_current_generation;
    return ^(uint64_t frame, unsigned x, unsigned y, float distance, unsigned instance, unsigned geometry) {
        if (!generation || instance >= generation->instances) return;
        const RTWInstance *instances = generation->instance_map.bytes;
        RTWInstance placement = instances[instance];
        RTWUnit *unit = generation->catalog->units[placement.unit];
        const RTWCaster *mesh = unit->casters.bytes;
        if (geometry >= unit->casters.length/sizeof(*mesh)) return;
        RTWCaster hit = mesh[geometry];
        char name[25] = {0};
        RTWCatalog *catalog = generation->catalog;
        const RTWPlacement *rows = catalog->placements.bytes;
        if (placement.placement != UINT32_MAX) {
            const RTWPlacement *row = &rows[placement.placement];
            hit.section = row->section;
            hit.ordinal = row->ordinal;
            memcpy(name,row->name,sizeof row->name);
        } else {
            const RTWSection *sections = catalog->sections.bytes;
            for (unsigned i=0; i<catalog->sections.length/sizeof(*sections); ++i) {
                if (sections[i].section != hit.section || hit.ordinal >= sections[i].count) continue;
                memcpy(name,rows[sections[i].first+hit.ordinal].name,sizeof rows[0].name);
                break;
            }
        }
        diag_event("ray_sun_hit: frame=%llu pixel=%u,%u metres=%.3f caster=%u:%u:%u model=%s material=%u",
            (unsigned long long)frame,x,y,distance,hit.section,hit.ordinal,hit.submesh,name,hit.material);
    };
}

void rt_world_flush(id<MTLCommandBuffer> command, int racing) {
    if (!rt_world_enabled() || !rtw_worker) return;
    uint64_t start = host_ticks();
    RTWCatalog *catalog;
    RTWGeneration *generation;
    os_unfair_lock_lock(&rtw_lock);
    catalog = rtw_completed_catalog; rtw_completed_catalog = nil;
    generation = rtw_completed_generation; rtw_completed_generation = nil;
    os_unfair_lock_unlock(&rtw_lock);
    if (catalog) {
        rtw_catalog = catalog;
        rtw_resident_signature = UINT64_MAX;
    }
    RTWCatalog *c = rtw_catalog;
    if (generation && generation->serial == rtw_requested_generation) {
        rtw_current_generation = generation;
        rtw_generation_pending = NO;
    }
    if (c && !c->error && racing) {
        uint64_t signature = rtw_native_signature();
        if (signature != rtw_resident_signature) {
            rtw_resident_signature = signature;
            rtw_live_resident = rtw_resident(c);
            rtw_native_failed |= rtw_live_resident.absent_bound;
            if (diag_on && rtw_log) {
                fprintf(rtw_log,"roster frame=%llu resident_sections=%u resident_placements=%u mismatches=%u orphan_models_seen=%u native_empty=%u native_bound=%u\n",
                    dev.frames,rtw_live_resident.sections,rtw_live_resident.placements,rtw_live_resident.mismatches,
                    rtw_live_resident.absent_seen,rtw_live_resident.absent_empty,rtw_live_resident.absent_bound);
            }
        }
    }
    // Keep one build in flight. On publication compare the live table
    // against the submitted snapshot, skipping intermediate prop states.
    if (c && !c->error && !rtw_generation_pending && start >= rtw_next_override_check) {
#if NFS_GAME != NFS_GAME_MW
        if (!rtw_uncached) rtw_next_override_check = start + rtw_override_interval_ns;
#endif
        BOOL control = rtw_uncached && racing && rtw_current_generation && !rtw_current_generation->error;
        uint64_t check = diag_on ? host_ticks() : 0;
        NSData *next = rtw_changed_flags(c,control);
        if (next) {
#if NFS_GAME == NFS_GAME_MW
            if (!rtw_uncached) rtw_next_override_check = start + rtw_override_interval_ns;
#endif
            if (control) rtw_current_generation = nil;
            rtw_generation_pending = YES;
            rtw_schedule_generation(c,next,++rtw_requested_generation);
            if (diag_on && rtw_log && rtw_current_generation)
                fprintf(rtw_log,"override serial=%llu frame=%llu render_us=%.3f\n",
                        rtw_requested_generation,dev.frames,(host_ticks()-check)/1e3);
        }
    }
    uint64_t elapsed = host_ticks()-start+rtw_hook_ns;
    rtw_hook_ns = 0;
    if (!diag_on || !diag_dir) return;
    if (!rtw_log) {
        char path[4096];
        snprintf(path,sizeof path,"%s/rt-world.log",diag_dir); rtw_log = fopen(path,"w");
        if (!rtw_log) return;
    }
    if (catalog) {
        fprintf(rtw_log,"catalog region=%s digest=%s load_ms=%.3f blas_gpu_ms=%.3f placements=%lu units=%lu geometries=%lu triangles=%lu billboards=%lu missing=%lu orphan_models=%lu omitted=%lu noncasters=%lu input_peak=%lu blas=%lu blas_uncompacted=%lu as_build_peak=%lu opacity=%lu scratch=%lu overlapping_maps=%lu error=%s\n",
            c->region.UTF8String,c->digest.UTF8String ?: "-",c->load_ms,c->build_gpu_ms,
            (unsigned long)(c->placements.length/sizeof(RTWPlacement)),(unsigned long)c->units.count,
            (unsigned long)c->geometries,(unsigned long)c->triangles,(unsigned long)c->billboards,
            (unsigned long)c->missing,(unsigned long)(c->unresolved.length/sizeof(uint32_t)),
            (unsigned long)c->omitted,(unsigned long)c->noncasters,
            (unsigned long)c->input_bytes,(unsigned long)c->blas_bytes,(unsigned long)c->uncompacted_blas_bytes,
            (unsigned long)c->build_as_bytes,(unsigned long)c->opacity_buffer.length,
            (unsigned long)c->scratch_bytes,(unsigned long)c->overlap_bytes,c->error.UTF8String ?: "-");
        fflush(rtw_log);
    }
    if (generation) {
        RTWResident resident = racing ? rtw_live_resident : rtw_resident(generation->catalog);
        fprintf(rtw_log,"generation serial=%llu frame=%llu region=%s instances=%lu opaque=%lu cutout=%lu glass=%lu transition_ms=%.3f prepare_ms=%.3f encode_ms=%.3f gpu_ms=%.3f tlas=%lu tlas_uncompacted=%lu tlas_build_peak=%lu scratch=%lu resident_sections=%u resident_placements=%u resident_mismatches=%u missing_seen=%u missing_native_empty=%u missing_native_bound=%u error=%s\n",
            generation->serial,dev.frames,generation->catalog->region.UTF8String,(unsigned long)generation->instances,
            (unsigned long)generation->covered[RTW_OPAQUE],(unsigned long)generation->covered[RTW_CUTOUT],
            (unsigned long)generation->covered[RTW_GLASS],generation->wall_ms,generation->prepare_ms,
            generation->encode_ms,generation->gpu_ms,(unsigned long)generation->tlas.size,
            (unsigned long)generation->uncompacted,(unsigned long)generation->peak_as,
            (unsigned long)generation->scratch_bytes,resident.sections,resident.placements,resident.mismatches,
            resident.absent_seen,resident.absent_empty,resident.absent_bound,
            generation->error.UTF8String ?: "-");
        if (!rtw_uncached) rtw_dump(generation,@(diag_dir));
        fflush(rtw_log);
    }
    RTWGeneration *g = rtw_current_generation;
    if (racing && command && g && g->probe_filters && g->probe_input && !g->probe_sent) {
        id<MTLBuffer> out = [mtl newBufferWithLength:16 options:MTLResourceStorageModeShared];
        if (out) {
            g->probe_sent = YES;
            rt_native_encode(command,rtw_encode_probe,&dev.frames,sizeof dev.frames,@[g,out]);
        }
    }
    if (racing) {
        fprintf(rtw_log,"frame=%llu generation=%llu ready=%u cpu_ms=%.6f gpu_ms=0\n",
                dev.frames,rtw_current_generation ? rtw_current_generation->serial : 0,
                rt_world_tlas()!=nil,elapsed/1e6);
        if (!(dev.frames%120)) fflush(rtw_log);
    }
}

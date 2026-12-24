// Cars and moving scenery use the live guest roster and a separate Metal TLAS.
#include "game_select.h"
#include "car_shadow_pace.h"
#if NFS_GAME == NFS_GAME_MW
#include "car_wheel_pose.h"
#endif
#include "d3d9_internal.h"
#include "rt_native.h"
#include "rt_quality.h"
#include "rt_bounce.h"
#include "rt_scene.h"
#include "rt_vehicles.h"
#include "rt_shadow.h"
#include "rt_sun.h"
#include <inttypes.h>
#include <math.h>
#include <stdlib.h>
#include "rt_path.h"
#include "render_internal.h"
#include <simd/simd.h>
#if NFS_GAME == NFS_GAME_MW
#include "rt_raycost.h"
#include "rt_gi.h"
#endif

enum { RTV_CAR, RTV_PROP, RTV_CLASSES };
enum { RTV_MAX_ROSTER = 4096, RTV_MAX_PARTS = 32768, RTV_MAX_DRAWS = 1024, RTV_FAST_CACHE = 2048 };
static const uint64_t geometry_limit = 128ull << 20;

typedef struct {
    uint32_t solid, mesh, row, vertex, index, vertex_count, first, indices, stride, effect;
    uint64_t vb, ib, vg, ig;
    uint32_t vb_handle, ib_handle;
    uint32_t opacity_offset, opacity_width, opacity_height, opacity_state, uv_offset;
    float opacity_reference;
    uint64_t deform_owner;
    uint32_t deform_part, weight_offset, bone_offset, bone_type;
    uint16_t morph_offset[8];
    uint8_t morph_type[8];
    uint64_t raycost_image;
    uint32_t path_flags, path_padding;
} RTVGeometryKey;

typedef struct {
    uint32_t owner, part, model, submesh, kind, material, texture, reserved;
    uint64_t lifetime;
} RTVCaster;

typedef struct { RTVCaster id; uint64_t geometry; } RTVMember;

typedef struct {
    float matrix[16];
    RTVCaster id;
    uint32_t kind;
    uint32_t material;
} RTVPart;

typedef struct {
    uint64_t admitted[RTV_CLASSES], expected[RTV_CLASSES], unresolved[RTV_CLASSES];
    uint64_t entities[RTV_CLASSES], covered[RTV_CLASSES], empty[RTV_CLASSES];
    unsigned omitted, refit, reused, precull, skin_updates, stable, forced, model_hits;
} RTVCounts;

typedef struct {
    float ray[8];
    RTVCaster caster;
    uint32_t expected_hit;
    char name[48];
} RTVProbe;

static uint64_t geometry_live, frame_live;

@interface RTVGeometry : NSObject {
@public
    RTVGeometryKey key;
    id<MTLBuffer> positions, indices, primitive_data;
    id<MTLBuffer> skin_vertices, morph_vertices;
    id<MTLAccelerationStructure> blas;
    MTLPrimitiveAccelerationStructureDescriptor *descriptor;
    uint64_t bytes, used, serial;
    NSUInteger scratch, refit_scratch;
    BOOL cutout;
    NSData *last_palette;
    uint16_t used_bones;
    BOOL scheduled;
    id<MTLTexture> path_image;
}
@end
@implementation RTVGeometry
- (void)dealloc { __atomic_fetch_sub(&geometry_live, bytes, __ATOMIC_RELAXED); }
@end

typedef struct {
    uint32_t solid, mesh, rows, count, index, index_count, index_buffer;
    uint32_t textures, texture_count, replacements, replacement_count;
} RTVModelKey;

typedef struct {
    uint32_t address, texture_info, texture_state, kind;
    uint64_t resource, generation;
} RTVBinding;

@interface RTVModel : NSObject {
@public
    RTVModelKey key;
    NSData *rows, *textures, *replacements, *parts, *bindings;
    NSArray<RTVGeometry *> *geometry;
    uint64_t used, bytes;
}
@end
@implementation RTVModel
@end

@interface RTVSkin : NSObject {
@public
    RTVGeometry *mesh;
    NSData *pose;
    id<MTLBuffer> palette;
    BOOL refit;
}
@end
@implementation RTVSkin
@end

@interface RTVFrame : NSObject {
@public
    id<MTLBuffer> instances, scratch, opacity_atlas;
    id<MTLAccelerationStructure> tlas, refit_source;
    id<MTLCounterSampleBuffer> counters;
    MTLInstanceAccelerationStructureDescriptor *descriptor;
    NSArray<RTVGeometry *> *geometry, *builds;
    NSArray<RTVSkin *> *skins;
    id<MTLComputePipelineState> skin_pipeline;
    MTLAccelerationStructureSizes sizes;
    NSData *membership, *poses;
    NSData *blas_resources;
    NSData *expected;
    BOOL has_cutouts;
    RTVProbe probes[RTV_CLASSES];
    RTVCounts counts;
    uint64_t frame, prepare_ns, live_geometry, model_bytes, bytes;
    double tick_ns;
    NSArray *path_materials;
}
@end
@implementation RTVFrame
- (void)dealloc { __atomic_fetch_sub(&frame_live, bytes, __ATOMIC_RELAXED); }
@end

typedef struct {
    uint32_t address, identity, kind;
    uint64_t last, serial;
} RTVLifetime;

static NSMutableDictionary<NSData *, RTVGeometry *> *geometry_cache;
static NSMutableDictionary<NSNumber *, RTVModel *> *model_cache;
static RTVGeometry * __unsafe_unretained fast_geometry[RTV_FAST_CACHE];
static NSMutableDictionary<NSNumber *, NSNumber *> *atlas_offsets;
static id<MTLBuffer> opacity_atlas;
static NSUInteger atlas_used;
static struct { uint64_t resource; uint32_t offset; } fast_alpha[256];
static RTVLifetime roster[RTV_MAX_ROSTER];
static uint64_t roster_step, serial, used_geometry, used_models;
static RTVFrame *previous;
static id<MTLBuffer> shared_scratch;
static unsigned pose_updates;
static unsigned gpu_failed;
static FILE *log_file;
static FILE *census_file;
static uint64_t clock_host, clock_gpu;
static double tick_ns;
static unsigned omit_ordinal[RTV_CLASSES] = {UINT_MAX,UINT_MAX};
static BOOL rebuild, probe, compare;
static NSMutableArray<RTVGeometry *> *pending_geometry;
static NSMutableArray<RTVSkin *> *pending_skins;
static NSMutableData *pending_parts;
static NSMutableData *pending_expected;
static RTVProbe pending_probes[RTV_CLASSES];
static RTVCounts pending_counts;
static uint64_t pending_frame = UINT64_MAX, built_frame = UINT64_MAX, capture_ns;
static id<MTLComputePipelineState> skin_pipeline, probe_pipeline;
static id<MTLFunction> probe_any_hit;

int rt_vehicles_enabled(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *value = getenv("NFS_RT_VEHICLES");
        if (!value) {
            enabled = rt_shadow_requested() || rt_sun_requested() ||
                (rt_quality_requested() && rt_bounce_enabled());
            enabled |= rt_path_requested();
#if NFS_GAME == NFS_GAME_MW
            enabled |= rt_gi_requested();
#endif
            return enabled;
        }
        rebuild = !strcmp(value,"rebuild");
        compare = !strcmp(value,"compare");
        probe = compare || !strcmp(value,"probe") ||
                sscanf(value,"omit:car:%u,prop:%u",&omit_ordinal[RTV_CAR],&omit_ordinal[RTV_PROP]) >= 1 ||
                sscanf(value,"omit:prop:%u",&omit_ordinal[RTV_PROP]) == 1;
        enabled = rebuild || probe || !strcmp(value,"1") || !strcmp(value,"on");
    }
    return enabled;
}

id<MTLAccelerationStructure> rt_vehicles_tlas(void) { return previous ? previous->tlas : nil; }
// Diagnostic: the guest owner of a vehicle-scene instance (one car's parts share it); UINT32_MAX past the last instance.
uint32_t rt_vehicles_instance_owner(uint32_t instance) {
    if (!previous || (instance+1)*sizeof(RTVMember) > previous->membership.length) return UINT32_MAX;
    return ((const RTVMember *)previous->membership.bytes)[instance].id.owner;
}
id<MTLBuffer> rt_vehicles_opacity_atlas(void) { return previous ? previous->opacity_atlas : nil; }
int rt_vehicles_has_cutouts(void) { return previous && previous->has_cutouts; }
int rt_vehicles_has_moving_props(void) { return previous && previous->counts.admitted[RTV_PROP] != 0; }
NSArray<id<MTLAccelerationStructure>> *rt_vehicles_blas(void) {
    return previous ? previous->descriptor.instancedAccelerationStructures : nil;
}
id<MTLBuffer> rt_vehicles_raycost_instances(void) { return previous ? previous->instances : nil; }
NSArray *rt_vehicles_path_materials(void) { return previous ? previous->path_materials : nil; }

typedef struct {
    RTSceneOpacity opacity;
    uint32_t normal, albedo;
} RTVRaycostPrimitive;
_Static_assert(sizeof(RTVRaycostPrimitive) == 52, "ray cost primitive layout");
_Static_assert(sizeof(MTLAccelerationStructureUserIDInstanceDescriptor) == 68, "ray cost instance stride");
_Static_assert(offsetof(MTLAccelerationStructureUserIDInstanceDescriptor,options) == 48,
               "ray cost instance transform layout");

static BOOL guest_range(uint32_t address, uint64_t size);

static uint32_t raycost_albedo(Obj *texture) {
    if (!texture || texture->kind != K_TEXTURE) texture = NULL;
    const float grey[3] = {.25f,.25f,.25f};
    if (!texture || !texture->mem[0]) return rt_bounce_pack_rgb(grey);
    unsigned rows = is_dxt(texture->fmt) ? (texture->h+3)/4 : texture->h;
    size_t bytes = (size_t)texture->pitch[0]*rows;
    if (!guest_range(texture->mem[0],bytes)) return rt_bounce_pack_rgb(grey);
    return rt_bounce_texture_average(texture->fmt,texture->w,texture->h,G+texture->mem[0],bytes);
}

static uint32_t raycost_triangle_normal(const float *xyz, const uint16_t *indices) {
    simd_float3 p[3] = {0};
    for (unsigned i=0; i<3; ++i) memcpy(&p[i],xyz+3*indices[i],12);
    simd_float3 n = simd_cross(p[1]-p[0],p[2]-p[0]);
    float length = simd_length(n);
    n = length > 1e-10f && isfinite(length) ? n/length : (simd_float3){0,0,1};
    float rgb[] = {.5f*n.x+.5f,.5f*n.y+.5f,.5f*n.z+.5f};
    return rt_bounce_pack_rgb(rgb);
}

void rt_vehicles_reset(void) {
    previous = nil;
    built_frame = UINT64_MAX;
    shared_scratch = nil;
    memset(fast_geometry,0,sizeof fast_geometry);
    model_cache = nil;
    geometry_cache = nil;
    atlas_offsets = nil;
    opacity_atlas = nil;
    atlas_used = 0;
    memset(fast_alpha,0,sizeof fast_alpha);
    used_geometry = 0;
    used_models = 0;
    pose_updates = 0;
    ++roster_step;
    pending_geometry = nil;
    pending_skins = nil;
    pending_parts = nil;
    pending_expected = nil;
    pending_frame = UINT64_MAX;
}

static BOOL guest_range(uint32_t address, uint64_t size) {
    return address >= 0x10000 && address+size <= (1ull << 32);
}

static uint64_t lifetime(uint32_t address, uint32_t identity, unsigned kind) {
    unsigned start = ((address >> 4) * 2654435761u) % RTV_MAX_ROSTER;
    RTVLifetime *available = NULL;
    for (unsigned i = 0; i < RTV_MAX_ROSTER; ++i) {
        RTVLifetime *row = &roster[(start+i) % RTV_MAX_ROSTER];
        if (row->address == address && row->kind == kind) {
            if (row->identity != identity || row->last+1 < roster_step)
                *row = (RTVLifetime){address, identity, kind, roster_step, ++serial};
            row->last = roster_step;
            return row->serial;
        }
        if (!available && (!row->address || row->last+1 < roster_step)) available = row;
        if (!row->address) break;
    }
    if (!available) return 0;
    *available = (RTVLifetime){address, identity, kind, roster_step, ++serial};
    return available->serial;
}

static BOOL affine(const float m[16]) {
    for (unsigned i = 0; i < 16; ++i) if (!isfinite(m[i])) return NO;
    if (fabsf(m[3])+fabsf(m[7])+fabsf(m[11])+fabsf(m[15]-1) > 0.005f) return NO;
    float determinant = m[0]*(m[5]*m[10]-m[6]*m[9]) -
                        m[1]*(m[4]*m[10]-m[6]*m[8]) + m[2]*(m[4]*m[9]-m[5]*m[8]);
    return fabsf(determinant) > 1e-6f;
}

static void multiply(float result[16], const float local[16], const float world[16]) {
    float product[16];
    for (unsigned row = 0; row < 4; ++row)
        for (unsigned col = 0; col < 4; ++col)
            product[row*4+col] = local[row*4]*world[col] + local[row*4+1]*world[4+col] +
                                 local[row*4+2]*world[8+col] + local[row*4+3]*world[12+col];
    memcpy(result,product,sizeof product);
}

static BOOL space_pose(uint32_t node, unsigned depth, float world[16]) {
    if (depth >= 32 || !guest_range(node,0xfc)) return NO;
    if (!M32(node+0xf4)) {
        memcpy(world,G+node+0x20,64);
        return YES;
    }
    float local[16]; memcpy(local,G+node+0x60,sizeof local);
    uint32_t parent = M32(node+0xf0);
    if (parent) {
        if (!space_pose(parent,depth+1,world)) return NO;
        multiply(world,local,world);
    } else memcpy(world,local,sizeof local);
    return YES;
}

static BOOL append_alpha(Obj *texture, RTVGeometryKey *key) {
    if (!texture || texture->kind != K_TEXTURE || !texture->mem[0] || !texture->pitch[0] ||
        !texture->w || !texture->h || texture->w > 8192 || texture->h > 8192) return NO;
    key->opacity_width = texture->w;
    key->opacity_height = texture->h;
    unsigned fast = texture->resource_id%256;
    if (texture->resource_id && fast_alpha[fast].resource == texture->resource_id) {
        key->opacity_offset = fast_alpha[fast].offset;
        return YES;
    }
    NSNumber *identifier = @(texture->resource_id);
    NSNumber *cached = atlas_offsets[identifier];
    if (cached) {
        key->opacity_offset = cached.unsignedIntValue;
        fast_alpha[fast].resource = texture->resource_id;
        fast_alpha[fast].offset = key->opacity_offset;
        return YES;
    }
    NSUInteger length = (NSUInteger)texture->w*texture->h;
    if (atlas_used+length > (32u<<20)) return NO;
    unsigned rows = is_dxt(texture->fmt) ? (texture->h+3)/4 : texture->h;
    size_t bytes = (size_t)texture->pitch[0]*rows;
    if (!guest_range(texture->mem[0],bytes)) return NO;
    if (opacity_atlas.length < atlas_used+length) {
        id<MTLBuffer> grown = [mtl newBufferWithLength:MAX(atlas_used+length,MAX(262144,2*opacity_atlas.length))
                                               options:MTLResourceStorageModeShared];
        if (!grown) return NO;
        if (atlas_used) memcpy(grown.contents,opacity_atlas.contents,atlas_used);
        opacity_atlas = grown;
    }
    if (!rt_scene_decode_alpha(texture->fmt,texture->w,texture->h,texture->pitch[0],
                               G+texture->mem[0],bytes,(uint8_t *)opacity_atlas.contents+atlas_used)) return NO;
    key->opacity_offset = (uint32_t)atlas_used;
    if (!atlas_offsets) atlas_offsets = [NSMutableDictionary new];
    atlas_offsets[identifier] = @(atlas_used);
    fast_alpha[fast].resource = texture->resource_id;
    fast_alpha[fast].offset = key->opacity_offset;
    atlas_used += length;
    return YES;
}

// MW 112427a3b5e74d1e and Carbon 6d1867da6972d953 both floor three
// palette indices, apply their float weights, then apply the world VP.
typedef struct { float p[3], weights[3]; uint32_t bone[3]; } RTVSkinVertex;
static const char skin_source[] =
    "#include <metal_stdlib>\nusing namespace metal;\n"
    "struct V { packed_float3 p, w; packed_uint3 bone; };\n"
    "kernel void skin(device const V *bind [[buffer(0)]],device const float4 *palette [[buffer(1)]],\n"
    " device packed_float3 *out [[buffer(2)]],device const float4 *shape [[buffer(3)]],\n"
    " device const float4 *coeff [[buffer(4)]],constant uint &morph [[buffer(5)]],\n"
    " uint i [[thread_position_in_grid]]) {\n"
    " V v=bind[i]; float3 p=float3(v.p); float3 combined=0;\n"
    " if (morph) { p=0; for (uint j=0;j<8;++j) { float4 delta=shape[8*i+j];\n"
    "   p+=float3(dot(coeff[j],delta),dot(coeff[j+8],delta),dot(coeff[j+16],delta)); } }\n"
    " for (uint b=0;b<3;++b) { uint k=v.bone[b]*4;\n"
    "   float3 q=palette[k].xyz*p.x+palette[k+1].xyz*p.y+palette[k+2].xyz*p.z+palette[k+3].xyz;\n"
    "   combined+=q*v.w[b]; }\n"
    " out[i]=combined/(v.w.x+v.w.y+v.w.z);\n"
    "}\n";

void rt_vehicles_warm(void) {
    if (!rt_scene_supported(mtl)) return;
    NSError *error = nil;
    id<MTLLibrary> lib = [mtl newLibraryWithSource:@(skin_source) options:nil error:&error];
    id<MTLFunction> skin = [lib newFunctionWithName:@"skin"];
    skin_pipeline = skin ? [mtl newComputePipelineStateWithFunction:skin error:&error] : nil;
    if (!skin_pipeline && diag_on) diag_event("ray scene skin pipeline: %s",error.localizedDescription.UTF8String ?: "missing function");
    if (diag_on && probe) {
        id<MTLFunction> any_hit;
        probe_pipeline = rt_scene_probe_pipeline(mtl,&any_hit);
        probe_any_hit = any_hit;
    }
}

static unsigned morph_attribute_size(uint8_t type) {
    switch (type) {
    case 3: return 16;                                   // FLOAT4
    case 4: case 5: case 8: return 4;                     // COLOR, UBYTE4, UBYTE4N
    case 7: case 10: case 12: case 16: return 8;          // SHORT4, SHORT4N, USHORT4N, HALF4
    default: return 0;
    }
}

static BOOL morph_attribute(float out[4], const uint8_t *p, uint8_t type) {
    if (type == 3) memcpy(out,p,16);
    else if (type == 4 || type == 5 || type == 8) {
        for (unsigned k = 0; k < 4; ++k) out[k] = p[type == 4 && k < 3 ? 2-k : k]/(type == 5 ? 1.f : 255.f);
    } else for (unsigned k = 0; k < 4; ++k) {
        uint16_t v; memcpy(&v,p+k*2,2);
        if (type == 16) {
            _Float16 h; memcpy(&h,&v,2); out[k] = h;
        } else if (type == 12) out[k] = v/65535.f;
        else if (type == 10) out[k] = fmaxf(-1,(int16_t)v/32767.f);
        else out[k] = (int16_t)v;
    }
    for (unsigned i = 0; i < 4; ++i) if (!isfinite(out[i])) return NO;
    return YES;
}

static BOOL bind_skin_vertices(RTVGeometry *g, RTVGeometryKey key, uint32_t lo, uint32_t hi) {
    g->skin_vertices = [mtl newBufferWithLength:(hi-lo+1)*sizeof(RTVSkinVertex) options:MTLResourceStorageModeShared];
    if (!g->skin_vertices) return NO;
    RTVSkinVertex *out = g->skin_vertices.contents;
    float (*morph)[8][4] = NULL;
    if (key.morph_type[0]) {
        g->morph_vertices = [mtl newBufferWithLength:(hi-lo+1)*sizeof *morph options:MTLResourceStorageModeShared];
        if (!g->morph_vertices) return NO;
        morph = g->morph_vertices.contents;
    }
    for (uint32_t i = lo; i <= hi; ++i) {
        const uint8_t *p = G+key.vertex+(size_t)i*key.stride;
        RTVSkinVertex v = {0};
        memcpy(v.p,p,12);
        memcpy(v.weights,p+key.weight_offset,12);
        float total = v.weights[0]+v.weights[1]+v.weights[2];
        if (!isfinite(total) || total <= 1e-5f) return NO;
        for (unsigned b = 0; b < 3; ++b) {
            float index = 0;
            if (key.bone_type == 5) index = p[key.bone_offset+b];
            else memcpy(&index,p+key.bone_offset+4*b,4);
            if (!(v.weights[b] >= 0)) return NO;
            if (v.weights[b] > 0) {
                if (!(index >= 0 && index < 16)) return NO;
                v.bone[b] = (uint32_t)index;
                g->used_bones |= 1u<<v.bone[b];
            }
        }
        out[i-lo] = v;
        if (morph) for (unsigned j = 0; j < 8; ++j)
            if (!morph_attribute(morph[i-lo][j],p+key.morph_offset[j],key.morph_type[j])) return NO;
    }
    return YES;
}

static RTVGeometry *geometry_for(RTVGeometryKey key, Obj *image) {
    unsigned fast = ((key.row>>3)*2654435761u) % RTV_FAST_CACHE;
    RTVGeometry *g = fast_geometry[fast];
    if (g && !memcmp(&g->key,&key,sizeof key)) { g->used = roster_step; return g; }
    NSData *lookup = [NSData dataWithBytes:&key length:sizeof key];
    g = geometry_cache[lookup];
    if (g) { fast_geometry[fast] = g; g->used = roster_step; return g; }
    if (!key.indices || key.indices % 3 || key.indices > geometry_limit/2 || !key.vertex_count || key.stride < 12 ||
        !guest_range(key.vertex, (uint64_t)key.vertex_count*key.stride) ||
        !guest_range(key.index, ((uint64_t)key.first+key.indices)*2)) return nil;
    const uint8_t *vertices = G+key.vertex;
    const uint8_t *source = G+key.index+(NSUInteger)key.first*2;
    uint32_t lo = UINT16_MAX, hi = 0;
    for (NSUInteger i = 0; i < key.indices; ++i) {
        uint16_t index;
        memcpy(&index,source+i*2,2);
        if (index >= key.vertex_count) return nil;
        lo = MIN(lo,index);
        hi = MAX(hi,index);
    }
    NSUInteger vertex_bytes = (hi-lo+1)*12, index_bytes = (NSUInteger)key.indices*2;
    NSUInteger primitive_stride = key.opacity_width ? sizeof(RTSceneOpacity) : 0;
    BOOL raycost = rt_path_requested();
#if NFS_GAME == NFS_GAME_MW
    raycost |= rt_raycost_mode() != RAYCOST_OFF || rt_gi_requested();
#endif
    if (raycost) primitive_stride = sizeof(RTVRaycostPrimitive);
    NSUInteger primitive_bytes = key.indices/3*primitive_stride;
    NSUInteger input_bytes = vertex_bytes+index_bytes+primitive_bytes;
    if (key.deform_owner) input_bytes += (hi-lo+1)*sizeof(RTVSkinVertex);
    if (key.morph_type[0]) input_bytes += (hi-lo+1)*8*16;
    if (used_geometry+input_bytes > geometry_limit) return nil;
    g = [RTVGeometry new];
    if ((key.path_flags&RT_PATH_TEXTURED) && image && image->kind == K_TEXTURE && image->mem[0] && !image->usage) {
        RenderTex *gpu = gpu_tex(image);
        if (gpu) g->path_image = gpu->tex;
    }
    g->positions = [mtl newBufferWithLength:vertex_bytes options:MTLResourceStorageModeShared];
    g->indices = [mtl newBufferWithLength:index_bytes options:MTLResourceStorageModeShared];
    if (!g->positions || !g->indices) return nil;
    float *xyz = g->positions.contents;
    for (uint32_t i = lo; i <= hi; ++i) {
        float *position = xyz+(i-lo)*3;
        memcpy(position,vertices+(size_t)i*key.stride,12);
        for (unsigned col = 0; col < 3; ++col) if (!isfinite(position[col])) return nil;
    }
    uint16_t *index_buffer = g->indices.contents;
    for (unsigned i = 0; i < key.indices; ++i) {
        uint16_t value; memcpy(&value,source+i*2,2);
        index_buffer[i] = value-lo;
    }
    MTLAccelerationStructureTriangleGeometryDescriptor *tri =
        [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    tri.vertexBuffer = g->positions;
    tri.vertexFormat = MTLAttributeFormatFloat3;
    tri.vertexStride = 12;
    tri.indexBuffer = g->indices;
    tri.indexType = MTLIndexTypeUInt16;
    tri.triangleCount = key.indices/3;
    tri.opaque = !key.opacity_width || (key.opacity_state & RT_OPACITY_GLASS);
    g->cutout = !tri.opaque;
    tri.allowDuplicateIntersectionFunctionInvocation = NO;
    if (primitive_bytes) {
        g->primitive_data = [mtl newBufferWithLength:primitive_bytes options:MTLResourceStorageModeShared];
        if (!g->primitive_data) return nil;
        uint8_t *data = g->primitive_data.contents;
        uint32_t albedo = raycost ? raycost_albedo(image) : 0;
        for (unsigned i = 0; i < key.indices/3; ++i) {
            RTSceneOpacity p = {.offset=key.opacity_offset,.width=key.opacity_width,.height=key.opacity_height,
                                .state=key.opacity_state,.reference=key.opacity_reference};
            BOOL has_uv = key.opacity_width != 0;
            has_uv |= g->path_image != nil;
            for (unsigned corner = 0; has_uv && corner < 3; ++corner) {
                size_t vertex = lo+index_buffer[i*3+corner];
                memcpy(p.uv[corner],vertices+vertex*key.stride+key.uv_offset,8);
                if (key.opacity_width && (!isfinite(p.uv[corner][0]) || !isfinite(p.uv[corner][1]))) return nil;
            }
            memcpy(data+i*primitive_stride,&p,sizeof p);
            if (raycost) {
                RTVRaycostPrimitive *primitive = (RTVRaycostPrimitive *)(data+i*primitive_stride);
                primitive->normal = raycost_triangle_normal(xyz,index_buffer+3*i);
                primitive->albedo = albedo;
            }
        }
        tri.primitiveDataBuffer = g->primitive_data;
        tri.primitiveDataStride = tri.primitiveDataElementSize = primitive_stride;
    }
    g->descriptor = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
    g->descriptor.geometryDescriptors = @[tri];
    if (key.deform_owner) {
        if (!bind_skin_vertices(g,key,lo,hi)) return nil;
        g->descriptor.usage = MTLAccelerationStructureUsageRefit;
    }
    MTLAccelerationStructureSizes sizes = [mtl accelerationStructureSizesWithDescriptor:g->descriptor];
    if (used_geometry+input_bytes+sizes.accelerationStructureSize > geometry_limit) return nil;
    g->blas = [mtl newAccelerationStructureWithSize:sizes.accelerationStructureSize];
    if (!g->blas) return nil;
    g->scratch = sizes.buildScratchBufferSize;
    g->refit_scratch = sizes.refitScratchBufferSize;
    g->key = key;
    g->serial = ++serial;
    g->used = roster_step;
    g->bytes = input_bytes+g->blas.size;
    used_geometry += g->bytes;
    __atomic_fetch_add(&geometry_live, g->bytes, __ATOMIC_RELAXED);
    geometry_cache[lookup] = g;
    fast_geometry[fast] = g;
    return g;
}

typedef struct {
    __unsafe_unretained NSMutableArray<RTVGeometry *> *geometry;
    __unsafe_unretained NSMutableData *parts;
    __unsafe_unretained NSMutableData *expected;
    __unsafe_unretained NSMutableArray<RTVSkin *> *skins;
    RTVProbe probes[RTV_CLASSES];
    RTVCounts counts;
    RTVPart part;
    uint32_t palette, morph;
    const char *model_name;
    BOOL omit, found, omitted_entity, valid_matrix;
} RTVSnapshot;

#if NFS_GAME == NFS_GAME_PRIVATE
static BOOL carbon_morph_weights(uint32_t state, float weights[3][32]);
#endif

static BOOL snapshot_skin(RTVSnapshot *s, RTVGeometry *g) {
    struct { float bones[16][16], morph[3][32]; } pose = {0};
    size_t length = sizeof pose.bones;
    for (unsigned i = 0; i < 16; ++i) {
        if (!(g->used_bones&(1u<<i))) continue;
        uint64_t address = (uint64_t)s->palette+64*M8(g->key.row+0x1e + i);
        if (address > UINT32_MAX || !guest_range((uint32_t)address,64)) return NO;
        memcpy(pose.bones[i],G+address,64);
        if (!affine(pose.bones[i])) return NO;
    }
#if NFS_GAME == NFS_GAME_PRIVATE
    if (g->morph_vertices) {
        if (!carbon_morph_weights(s->morph,pose.morph)) return NO;
        length = sizeof pose;
    }
#endif
    if (g->last_palette.length == length && !memcmp(g->last_palette.bytes,&pose,length)) return YES;
    if (!skin_pipeline) return NO;
    RTVSkin *skin = [RTVSkin new];
    skin->mesh = g;
    skin->pose = [NSData dataWithBytes:&pose length:length];
    skin->palette = [mtl newBufferWithBytes:&pose length:length options:MTLResourceStorageModeShared];
    if (!skin->palette) return NO;
    skin->refit = g->scheduled;
    [s->skins addObject:skin];
    return YES;
}

static BOOL probe_ray(RTVProbe *out, RTVGeometry *g, RTVPart part) {
    const uint16_t *indices = g->indices.contents;
    const float *xyz = g->positions.contents;
    for (NSUInteger face = 0; face < g->indices.length/6; ++face) {
        float points[3][3], normal[3], a[3], b[3];
        for (unsigned i = 0; i < 3; ++i) {
            const float *p = xyz+indices[face*3+i]*3;
            for (unsigned j = 0; j < 3; ++j)
                points[i][j] = p[0]*part.matrix[j]+p[1]*part.matrix[4+j]+
                               p[2]*part.matrix[8+j]+part.matrix[12+j];
        }
        for (unsigned i = 0; i < 3; ++i) {
            a[i] = points[1][i]-points[0][i]; b[i] = points[2][i]-points[0][i];
        }
        for (unsigned i = 0; i < 3; ++i)
            normal[i] = a[(i+1)%3]*b[(i+2)%3]-a[(i+2)%3]*b[(i+1)%3];
        float length = sqrtf(normal[0]*normal[0]+normal[1]*normal[1]+normal[2]*normal[2]);
        if (length < 1e-5f) continue;
        for (unsigned i = 0; i < 3; ++i) {
            out->ray[3+i] = normal[i]/length;
            out->ray[i] = (points[0][i]+points[1][i]+points[2][i])/3.f - out->ray[3+i]*.001f;
        }
        out->ray[7] = .002f;
        return YES;
    }
    return NO;
}

static void admit_geometry(RTVSnapshot *s, RTVGeometry *g) {
    unsigned kind = s->part.kind;
    s->found = YES;
    ++s->counts.expected[kind];
    s->part.id.kind = kind;
    s->part.id.material = s->part.material;
    if (!g || !s->valid_matrix || !s->part.id.lifetime || s->geometry.count >= RTV_MAX_PARTS) {
        ++s->counts.unresolved[kind]; return;
    }
    g->used = roster_step;
    BOOL omit = s->omit;
    RTVProbe *sample = &s->probes[kind];
    if (s->expected && !sample->ray[7] && (omit || omit_ordinal[kind] == UINT_MAX) &&
        !g->key.opacity_width && !g->skin_vertices && probe_ray(sample,g,s->part)) {
        sample->caster = s->part.id;
        sample->expected_hit = !omit;
        if (s->model_name) snprintf(sample->name,sizeof sample->name,"%.47s",s->model_name);
    }
    if (omit) { ++s->counts.omitted; s->omitted_entity = YES; return; }
    if (g->skin_vertices && !snapshot_skin(s,g)) { ++s->counts.unresolved[kind]; return; }
    [s->geometry addObject:g];
    [s->parts appendBytes:&s->part length:sizeof s->part];
    ++s->counts.admitted[kind];
}

#if NFS_GAME == NFS_GAME_PRIVATE
enum { RTV_LATER = 1, RTV_DRAW_WIDTH = 0x90, RTV_VB_PTR = 0x6c, RTV_INDEX_FIRST = 0x64, RTV_INDEX_COUNT = 0x7c };
#else
enum { RTV_LATER = 0, RTV_DRAW_WIDTH = 0x68, RTV_VB_PTR = 0x4c, RTV_INDEX_FIRST = 0x44, RTV_INDEX_COUNT = 0x5c };
#endif

// Resolve the replacement table as the model's render call would. Its rows
// are {original hash, new hash, TextureInfo*}; the live texture may stream later.
static uint32_t effective_texture(uint32_t model, uint32_t solid, unsigned slot, uint32_t *info) {
    *info = 0;
    unsigned slots = M8(solid+0x19);
    uint32_t table = M32(solid+0x2c);
    if (slot >= slots || !guest_range(table, slots*8)) return 0;
    uint32_t key = M32(table+slot*8);
    *info = M32(table+slot*8+4);
    uint32_t replacements = M32(model+0x10);
    unsigned count = RTV_LATER ? M16(model+0x14) : M32(model+0x14);
    if (count > 127 || !guest_range(replacements,count*12)) return key;
    for (unsigned i = 0; i < count; ++i) {
        uint32_t row = replacements+i*12;
        uint32_t replacement = M32(row+4);
        if (M32(row) == key && replacement) {
            *info = M32(row+8);
            return replacement;
        }
    }
    return key;
}

enum { RTV_OPAQUE, RTV_CUTOUT, RTV_GLASS };

static uint32_t model_solid(uint32_t model) {
    uint32_t solid = guest_range(model,24) ? M32(model+12) : 0;
    return guest_range(solid,0xa0) ? solid : 0;
}

static uint32_t texture_flags(uint32_t info) {
    if (!guest_range(info,RTV_LATER ? 89 : 124)) return 0;
    return M8(info+(RTV_LATER ? 51 : 79)) | M8(info+(RTV_LATER ? 57 : 85))<<8 |
           M8(info+(RTV_LATER ? 58 : 86))<<16;
}

static uint32_t texture_handle(uint32_t info) {
    uint32_t platform = guest_range(info,4) ? M32(info) : 0;
    return guest_range(platform,0x1c) ? M32(platform+(RTV_LATER ? 0x10 : 0x18)) : 0;
}

// Sample the raw material records even when the production model plan hits.
// The admitted list is written later from the Metal instance descriptors.
static void census_model(RTVSnapshot *s, uint32_t model, uint32_t solid, uint32_t rows, unsigned count) {
    RTVCaster id = s->part.id;
    id.kind = s->part.kind;
    for (unsigned i = 0; i < count; ++i) {
        uint32_t raw = rows+i*RTV_DRAW_WIDTH;
        unsigned effect = M16(raw+0x30);
        if (!M32(raw+RTV_INDEX_COUNT) || effect == (RTV_LATER ? 15 : 19) || (RTV_LATER && effect==26)) continue;
        uint32_t info;
        id.texture = effective_texture(model,solid,M8(raw+0x18),&info);
        uint32_t name = M32(raw+(RTV_LATER ? 0x80 : 0x60));
        const char *material = guest_range(name,12) ? (const char *)G+name : "";
        BOOL glass = (!RTV_LATER && effect==5) || !strncasecmp(material,"glass",5) ||
                     !strncasecmp(material,"glossywindow",12);
        unsigned state = texture_flags(info), blend = state>>16;
        if (!glass && blend>1) continue;
        id.material = glass || blend==1 ? RTV_GLASS :
                      ((state>>8)&255)==1 || (!RTV_LATER && effect==6) ? RTV_CUTOUT : RTV_OPAQUE;
        id.submesh = i;
        [s->expected appendBytes:&id length:sizeof id];
    }
}

static BOOL model_matches(RTVModel *plan, RTVModelKey key) {
    if (!plan || memcmp(&plan->key,&key,sizeof key) ||
        memcmp(plan->rows.bytes,G+key.rows,plan->rows.length) ||
        (plan->textures.length && memcmp(plan->textures.bytes,G+key.textures,plan->textures.length)) ||
        (plan->replacements.length && memcmp(plan->replacements.bytes,G+key.replacements,plan->replacements.length))) return NO;
    const RTVBinding *bindings = plan->bindings.bytes;
    for (NSUInteger i = 0; i < plan->bindings.length/sizeof *bindings; ++i) {
        RTVBinding b = bindings[i];
        if (b.texture_info && (b.texture_state != texture_flags(b.texture_info) ||
                               b.address != texture_handle(b.texture_info))) return NO;
        Obj *o = obj(b.address);
        if (b.resource != (o && o->kind==b.kind ? o->resource_id : 0) ||
            (b.generation && (!o || b.generation != o->buffer_generation))) return NO;
    }
    return YES;
}

static void cache_binding(NSMutableData *bindings, RTVBinding b) {
    if (!b.address && !b.texture_info) return;
    const RTVBinding *old = bindings.bytes;
    for (NSUInteger i = 0; i < bindings.length/sizeof *old; ++i)
        if (old[i].address==b.address && old[i].texture_info==b.texture_info) return;
    [bindings appendBytes:&b length:sizeof b];
}

static void cache_model(RTVSnapshot *s, NSNumber *lookup, RTVModelKey key, NSUInteger first, NSMutableData *bindings) {
    NSUInteger count = s->geometry.count-first;
    if (!count || model_cache.count >= RTV_MAX_PARTS) return;
    RTVModel *plan = [RTVModel new];
    plan->key = key;
    plan->used = roster_step;
    plan->rows = [NSData dataWithBytes:G+key.rows length:key.count*RTV_DRAW_WIDTH];
    if (key.texture_count) plan->textures = [NSData dataWithBytes:G+key.textures length:key.texture_count*8];
    if (key.replacement_count) plan->replacements = [NSData dataWithBytes:G+key.replacements length:key.replacement_count*12];
    plan->geometry = [s->geometry subarrayWithRange:NSMakeRange(first,count)];
    plan->parts = [NSData dataWithBytes:(const RTVPart *)s->parts.bytes+first length:count*sizeof(RTVPart)];
    for (RTVGeometry *g in plan->geometry) {
        RTVGeometryKey k = g->key;
        cache_binding(bindings,(RTVBinding){.address=k.vb_handle,.resource=k.vb,.generation=k.vg,.kind=K_VB});
        cache_binding(bindings,(RTVBinding){.address=k.ib_handle,.resource=k.ib,.generation=k.ig,.kind=K_IB});
    }
    plan->bindings = bindings;
    plan->bytes = plan->rows.length+plan->textures.length+plan->replacements.length+plan->parts.length+
                  bindings.length+count*sizeof(id);
    model_cache[lookup] = plan;
    used_models += plan->bytes;
}

static void evict_model(NSNumber *lookup) {
    RTVModel *model = model_cache[lookup];
    if (!model) return;
    used_models -= model->bytes;
    [model_cache removeObjectForKey:lookup];
}

static BOOL bind_deformation(RTVSnapshot *s, uint32_t effect, RTVGeometryKey *key) {
    uint32_t stride = key->stride;
    Obj *decl = obj(guest_range(effect,0x50) ? M32(effect+(RTV_LATER ? 0x48 : 0x4c)) : 0);
    if (!decl || decl->kind != K_DECL || !guest_range(decl->decl_mem,(uint64_t)decl->decl_n*8))
        return (key->effect&0xffff) != 2 && !s->morph;
    BOOL weights = NO, indices = NO;
    unsigned blocks = 0;
    for (unsigned i = 0; i < decl->decl_n && i < 64; ++i) {
        uint32_t row = decl->decl_mem+i*8;
        unsigned usage = M8(row+6), type = M8(row+4), offset = M16(row+2);
        if (M16(row)) continue;
        if (usage == 0 && M8(row+7)) return NO; // alternate position stream
        unsigned semantic = M8(row+7);
        if (s->morph && usage == 5 && semantic >= 1 && semantic <= 8) {
            unsigned width = morph_attribute_size(type);
            if (!width || offset+width > stride) return NO;
            key->morph_offset[semantic-1] = offset;
            key->morph_type[semantic-1] = type;
            blocks |= 1u<<(semantic-1);
        }
        if (usage == 1 && (type == 2 || type == 3) && offset+12 <= stride) {
            key->weight_offset = offset;
            weights = YES;
        }
        if (usage == 2 && (type == 2 || type == 3 || type == 5) && offset+(type == 5 ? 4 : 12) <= stride) {
            key->bone_offset = offset;
            key->bone_type = type;
            indices = YES;
        }
    }
    if (!weights && !indices) return (key->effect&0xffff) != 2 && !blocks;
    if (!weights || !indices || !s->palette || (blocks ? blocks != 255 : (key->effect&0xffff) != 2)) return NO;
    key->deform_owner = s->part.id.lifetime;
    key->deform_part = s->part.id.part;
    return YES;
}

static void emit_model(RTVSnapshot *s, unsigned part, uint32_t model, const float matrix[16]) {
    uint32_t solid = model_solid(model);
    if (!solid) return;
    uint32_t mesh = M32(solid);
    if (!guest_range(mesh,RTV_LATER ? 52 : 48)) return;
    unsigned count = M32(mesh+16);
    uint32_t rows = M32(mesh+20), idx = M32(mesh+36), idx_count = M32(mesh+44);
    if (!count || !idx_count) return;
    if (count > RTV_MAX_DRAWS || !guest_range(rows,count*RTV_DRAW_WIDTH)) {
        ++s->counts.unresolved[s->part.kind]; return;
    }
    s->part.id.part = part;
    s->part.id.model = M32(model+8);
    if (s->expected) s->model_name = guest_range(solid+0xa0,48) ? (const char *)G+solid+0xa0 : NULL;
    memcpy(s->part.matrix,matrix,sizeof s->part.matrix);
    s->valid_matrix = affine(matrix);
    if (s->expected) census_model(s,model,solid,rows,count);
    RTVModelKey model_key = {.solid=solid,.mesh=mesh,.rows=rows,.count=count,.index=idx,.index_count=idx_count,
        .index_buffer=M32(mesh+40),.textures=M32(solid+0x2c),.texture_count=M8(solid+0x19),
        .replacements=M32(model+0x10),.replacement_count=RTV_LATER ? M16(model+0x14) : M32(model+0x14)};
    BOOL cacheable = !s->palette && !s->morph && !s->omit && s->valid_matrix &&
        model_key.replacement_count <= 127 &&
        (!model_key.replacement_count || guest_range(model_key.replacements,model_key.replacement_count*12)) &&
        (!model_key.texture_count || guest_range(model_key.textures,model_key.texture_count*8));
    NSNumber *lookup = cacheable ? @(model) : nil;
    RTVModel *plan = lookup ? model_cache[lookup] : nil;
    if (model_matches(plan,model_key)) {
        plan->used = roster_step;
        ++s->counts.model_hits;
        const RTVPart *parts = plan->parts.bytes;
        NSUInteger i = 0;
        for (RTVGeometry *g in plan->geometry) {
            s->part.id.submesh = parts[i].id.submesh;
            s->part.id.texture = parts[i].id.texture;
            s->part.material = parts[i].material;
            admit_geometry(s,g);
            ++i;
        }
        return;
    }
    if (plan) evict_model(lookup);
    NSUInteger first_admitted = s->geometry.count;
    uint64_t unresolved = s->counts.unresolved[s->part.kind];
    NSMutableData *bindings = lookup ? [NSMutableData new] : nil;
    Obj *ib = obj(model_key.index_buffer);
    if (ib && ib->kind != K_IB) ib = NULL;
    if (ib && ib->mem[0] && ib->size/2 >= idx_count) idx = ib->mem[0];
    uint32_t vertex = 0, vertex_size = 0, vertex_handle = 0;
    Obj *vb = NULL;
    for (unsigned draw = 0; draw < count; ++draw) {
        uint32_t row = rows+draw*RTV_DRAW_WIDTH;
        unsigned effect = M32(row+0x30);
        unsigned effect_id = effect & 0xffff;
        uint32_t group = M32(row+RTV_VB_PTR);
        if (!draw || group || effect != M32(row-RTV_DRAW_WIDTH+0x30)) {
            vertex_handle = M32(row+RTV_VB_PTR+8);
            vb = obj(vertex_handle);
            if (vb && vb->kind != K_VB) vb = NULL;
            vertex = vb && vb->mem[0] ? vb->mem[0] : group;
            vertex_size = vb && vb->mem[0] ? vb->size : M32(row+RTV_VB_PTR+4);
        }
        uint32_t indices = M32(row+RTV_INDEX_COUNT);
        if (!indices || effect_id == (RTV_LATER ? 15 : 19) || (RTV_LATER && effect_id == 26)) continue;
        uint32_t texture_info;
        s->part.id.texture = effective_texture(model,solid,M8(row+0x18),&texture_info);
        unsigned flags = texture_flags(texture_info), blend = flags>>16;
        uint32_t name = M32(row+(RTV_LATER ? 0x80 : 0x60));
        BOOL glass = (!RTV_LATER && effect_id == 5) ||
            (guest_range(name,12) && (!strncasecmp((const char *)G+name,"glass",5) ||
                                     !strncasecmp((const char *)G+name,"glossywindow",12)));
        uint32_t handle = texture_handle(texture_info);
        Obj *image = obj(handle);
        uint64_t resource = image && image->kind==K_TEXTURE ? image->resource_id : 0;
        if (bindings && guest_range(texture_info,RTV_LATER ? 89 : 124))
            cache_binding(bindings,(RTVBinding){.address=handle,.texture_info=texture_info,.texture_state=flags,
                          .kind=K_TEXTURE,.resource=resource});
        if (!glass && blend > 1) continue;
        BOOL alpha = ((flags>>8)&255) == 1;
        s->part.material = glass || blend == 1 ? RTV_GLASS :
                           alpha || (!RTV_LATER && effect_id == 6) ? RTV_CUTOUT : RTV_OPAQUE;
        uint32_t effect_object = M32(row+0x34);
        uint32_t stride = guest_range(effect_object,12) ? M32(effect_object+8) : 0;
        uint32_t first = M32(row+RTV_INDEX_FIRST);
        uint32_t vertex_count = stride && stride <= 256 && vertex_size % stride == 0 ? vertex_size/stride : 0;
        s->part.id.submesh = draw;
        // Native DrawIndexedPrimitive submits base vertex zero. Indices are
        // relative to the entire effect group, including earlier draw rows.
        RTVGeometryKey key = {.solid=M32(solid+16), .mesh=mesh, .row=row, .vertex=vertex,
            .index=idx, .vertex_count=vertex_count, .first=first,
            .indices=first <= idx_count && indices <= idx_count-first ? indices : 0,
            .stride=stride, .effect=effect,
            .vb_handle=vertex_handle, .ib_handle=model_key.index_buffer,
            .vb=vb?vb->resource_id:0, .ib=ib?ib->resource_id:0,
            .vg=vb?vb->buffer_generation:0, .ig=ib?ib->buffer_generation:0};
#if NFS_GAME == NFS_GAME_MW
        if (rt_raycost_mode() || rt_gi_requested()) key.raycost_image = resource;
#endif
        if (rt_path_requested()) key.raycost_image = resource;
        if (rt_path_materials()) {
            key.path_flags = glass ? RT_PATH_GLASS : s->part.kind == RTV_CAR ? RT_PATH_TRIM : RT_PATH_MATTE;
            if (s->part.kind == RTV_CAR && guest_range(name,5) && !strncasecmp((const char *)G+name,"paint",5))
                key.path_flags = RT_PATH_PAINT;
            if (flags&1) key.path_flags |= RT_PATH_WRAP_U;
            if (flags&2) key.path_flags |= RT_PATH_WRAP_V;
            unsigned uv = RTV_LATER && (effect_id==5 || effect_id==25) ? 12 : 28;
            if (stride >= uv+8 && resource) {
                key.uv_offset = uv;
                key.path_flags |= RT_PATH_TEXTURED;
            }
        }
        if ((s->palette || s->morph || effect_id==2) && !bind_deformation(s,effect_object,&key)) key.indices = 0;
        if (s->part.material != RTV_OPAQUE) {
            unsigned wrap = flags&255;
            key.uv_offset = RTV_LATER && (effect_id==5 || effect_id==25) ? 12 : 28;
            key.opacity_state = ((wrap&1)?1:2) | ((wrap&2)?4:8);
            key.opacity_reference = RTV_LATER ? 176 : 95;
            if (s->part.material == RTV_GLASS) key.opacity_state |= RT_OPACITY_GLASS;
            if (!RTV_LATER && effect_id == 6 && !alpha) {
                // Alpha depth technique's hash-pinned PS compares s0.a to .4
                // before texkill. Equality survives the pixel predicate.
                key.opacity_state |= RT_OPACITY_TEXKILL;
                key.opacity_reference = .4f*255;
            }
            if (key.uv_offset+8 > stride || !append_alpha(image,&key)) {
                key.opacity_width = key.opacity_height = 0;
                if (s->part.material == RTV_CUTOUT) key.indices = 0;
            }
        }
        RTVGeometry *g = s->valid_matrix && s->part.id.lifetime && s->geometry.count<RTV_MAX_PARTS ?
                         geometry_for(key,image) : nil;
        admit_geometry(s,g);
    }
    if (lookup && unresolved == s->counts.unresolved[s->part.kind]) {
        if (!model_cache) model_cache = [NSMutableDictionary new];
        cache_model(s,lookup,model_key,first_admitted,bindings);
    }
}

static void begin_entity(RTVSnapshot *s, unsigned kind, uint32_t owner, uint32_t identity) {
    s->part = (RTVPart){.id={.owner=owner,.lifetime=lifetime(owner,identity,kind)},.kind=kind};
    s->omit = log_file && s->counts.entities[kind] == omit_ordinal[kind];
    s->omitted_entity = s->found = NO;
    s->palette = s->morph = 0;
    ++s->counts.entities[kind];
}

static void finish_entity(RTVSnapshot *s, uint64_t before) {
    unsigned kind = s->part.kind;
    if (!s->found) ++s->counts.unresolved[kind];
    if (s->found && before == s->counts.unresolved[kind] && !s->omitted_entity)
        ++s->counts.covered[kind];
    if (log_file && roster_step%480 == 1 && (s->omitted_entity || before != s->counts.unresolved[kind]))
        fprintf(log_file,"caster frame=%" PRIu64 " class=%u owner=%08x lifetime=%" PRIu64
                         " model=%08x part=%u submesh=%u unresolved=%" PRIu64 " omitted=%u\n",
                dev.frames,kind,s->part.id.owner,s->part.id.lifetime,s->part.id.model,
                s->part.id.part,s->part.id.submesh,s->counts.unresolved[kind]-before,s->omitted_entity);
}

static void hierarchy(RTVSnapshot *s, uint32_t tree, unsigned node, unsigned root,
                      uint32_t active, unsigned depth, const float matrix[16]) {
    if (depth >= 32 || node > 4095 || !guest_range(tree,(node+2ull)*16)) {
        ++s->counts.unresolved[s->part.kind]; return;
    }
    uint32_t row = tree+(node+1)*16;
    emit_model(s,node+1,M32(row),matrix);
    unsigned count = M8(row+6), first = M8(row+7);
    for (unsigned i = 0; i < count; ++i) {
        if (node == root && (i >= 32 || !(active & (1u << i)))) continue;
        if (!guest_range(tree,(first+i+2ull)*16)) {
            ++s->counts.unresolved[s->part.kind]; break;
        }
        if (M8(tree+(first+i+1)*16+4)&1) continue;
        hierarchy(s,tree,first+i,root,active,depth+1,matrix);
    }
}

static void prop_models(RTVSnapshot *s, uint32_t tree, unsigned root, uint32_t active,
                        uint32_t model, const float matrix[16], uint64_t before) {
    if (tree) hierarchy(s,tree,root,root,active,0,matrix);
    else emit_model(s,0,model,matrix);
    if (!s->found && before == s->counts.unresolved[RTV_PROP]) {
        --s->counts.entities[RTV_PROP];
        ++s->counts.empty[RTV_PROP];
        return;
    }
    finish_entity(s,before);
}

#if NFS_GAME == NFS_GAME_PRIVATE
#define RT_VEHICLES_IMPLEMENTATION
#include "game_rt_scene.h"
#undef RT_VEHICLES_IMPLEMENTATION
#else
int postfx_look_variant(const char *);

// CarRenderInfo::Render (0074E160) draws stock spoilers in body space.
// Only an upgraded part uses the selected mount. Roof scoops always use theirs.
static uint32_t spoiler_mount(uint32_t ride, uint32_t mount) {
    static int match = -1;
    if (match < 0) {
        const char *v = getenv("NFS_RT_SPOILER_POSE");
        match = !v || (strcmp(v,"0") && strcasecmp(v,"off"));
    }
    if (!match || (diag_on && postfx_look_variant("spoilerold"))) return mount;
    uint32_t part = M32(ride+0xf8);
    return guest_range(part,6) && (M8(part+5) >> 5) ? mount : 0;
}

static void mw_car(RTVSnapshot *s, uint32_t conn, uint32_t info) {
    unsigned lod = M32(info+0x1628);
    if (lod > 4) return;
    float body[16]; memcpy(body,G+conn+0x330,sizeof body);
    uint32_t ride = M32(info+0x84);
    for (unsigned part = 0; part < 0x4c; ++part) {
        uint32_t packed = M32(info+0xb84+0x14*part+lod*4);
        if (packed & 1) continue;
        switch (part) {
        case 0x18: case 0x22: case 0x2c: case 0x3e: case 0x42: case 0x43: case 0x44: case 0x45:
            continue;
        case 0x21: case 0x2a: break;
        default:
            if (!ride || !(M8(ride+0x274+part)&1)) continue;
        }
        emit_model(s,part,packed&~3u,body);
    }
    if (!ride) return;
    for (unsigned i = 0; i < 2; ++i) {
        unsigned part = i ? 0x3e : 0x2c;
        if (lod > M32(ride+0x30+4*i)) continue;
        uint32_t articulation = M32(info+(i ? 0x128c : 0x1284));
        if (!i) {
            if (diag_on && postfx_look_variant("spoileromit")) continue;
            articulation = spoiler_mount(ride,articulation);
        }
        float world[16]; memcpy(world,body,sizeof world);
        if (guest_range(articulation,0x50)) multiply(world,(const float *)(G+articulation+0x10),body);
        emit_model(s,part,M32(info+0xb84+0x14*part+lod*4)&~3u,world);
    }
    unsigned wheel_lod = MIN(lod,M32(ride+0x28));
    for (unsigned wheel = 0; wheel < 4; ++wheel) {
        uint32_t rims = M32(info+(wheel < 2 ? 0x10ac : 0x10c0)+wheel_lod*4) & ~3u;
        uint32_t tire = M32(info+(wheel < 2 ? 0xd64 : 0xe2c)+lod*4) & ~3u;
        float local[16], world[16], pose[16];
        uint32_t layout = M32(info+0x17b4);
        unsigned axle = wheel > 1;
        CarWheelPose drawn = {.radius=MF32(info+0x140+4*wheel),.width=MF32(info+0x130+4*wheel),
            .centre=MF32(info+0x110+4*wheel),.brake=MF32(info+0x150+4*axle),
            .camber=lod<2 && guest_range(layout,0xfc) ? MF32(layout+0xf0+8*axle) : 0};
        drawn.half = drawn.width*MF32(info+0x120+4*axle)*MF32(0x00903314u);
        memcpy(local,G+conn+0x130+wheel*64,sizeof local);
        car_wheel_pose(pose,local,&drawn,wheel,0);
        multiply(world,pose,body);
        emit_model(s,0x100+wheel,rims,world);
        memcpy(local,G+conn+0x230+wheel*64,sizeof local);
        car_wheel_pose(pose,local,&drawn,wheel,1);
        multiply(world,pose,body);
        emit_model(s,0x110+wheel,tire,world);
    }
}

static void collect_guest(RTVSnapshot *s) {
    uint32_t list = M32(0x009b37cc), count = M32(0x009b37d4);
    if (count <= RTV_MAX_ROSTER && guest_range(list,count*4)) {
        for (unsigned i = 0; i < count; ++i) {
            uint32_t conn = M32(list+i*4);
            if (!guest_range(conn,0x370) || M8(conn+0x60) || M32(conn+0x28) != 3) continue;
            uint32_t info = M32(conn+0x44);
            if (!guest_range(info,0x17d4)) continue;
            begin_entity(s,RTV_CAR,conn,M32(conn+0x30));
            uint64_t before = s->counts.unresolved[RTV_CAR];
            mw_car(s,conn,info);
            finish_entity(s,before);
        }
    } else if (count) ++s->counts.unresolved[RTV_CAR];

    // RenderWorldModels list, before its camera-inside, pixel size and bbox tests.
    const uint32_t end = 0x009b0f90;
    uint32_t prop = M32(end);
    for (unsigned i = 0; i < RTV_MAX_ROSTER && prop != end && guest_range(prop,0x80);
         ++i, prop = M32(prop)) {
        if (!M8(prop+0x28)) continue;
        uint32_t space = M32(prop+0x30);
        if (space && !guest_range(space,0xfc)) { ++s->counts.unresolved[RTV_PROP]; continue; }
        if (space && M32(space+0xf8) && !M32(0x009017d0)) continue;
        uint32_t model = M32(prop+8), tree = M32(prop+0x10), root = M32(prop+0x14);
        if (!tree && !model_solid(model)) { ++s->counts.empty[RTV_PROP]; continue; }
        begin_entity(s,RTV_PROP,prop,tree ?: model);
        s->palette = space ? M32(space+0xf8) : 0;
        uint64_t before = s->counts.unresolved[RTV_PROP];
        float matrix[16] = {0};
        if (space) space_pose(space,0,matrix);
        else memcpy(matrix,G+prop+0x40,sizeof matrix);
        prop_models(s,tree,root,M32(prop+0x18),model,matrix,before);
    }
    if (prop != end && prop) ++s->counts.unresolved[RTV_PROP];
}
#endif

static void timestamps(RTVFrame *f) {
    if (!log_file || ![mtl supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) return;
    MTLTimestamp cpu, gpu;
    uint64_t start = host_ticks();
    [mtl sampleTimestamps:&cpu gpuTimestamp:&gpu];
    uint64_t host = start + (host_ticks()-start)/2;
    if (clock_host && host-clock_host >= 1000000 && gpu > clock_gpu)
        tick_ns = (double)(host-clock_host)/(gpu-clock_gpu);
    if (!clock_host || host-clock_host >= 500000000) { clock_host = host; clock_gpu = gpu; }
    f->tick_ns = tick_ns;
    for (id<MTLCounterSet> set in mtl.counterSets) {
        if (![set.name isEqualToString:MTLCommonCounterSetTimestamp]) continue;
        MTLCounterSampleBufferDescriptor *d = [MTLCounterSampleBufferDescriptor new];
        d.counterSet = set; d.storageMode = MTLStorageModeShared; d.sampleCount = f->skins.count ? 4 : 2;
        f->counters = [mtl newCounterSampleBufferWithDescriptor:d error:nil];
        break;
    }
}

static void report(RTVFrame *f, unsigned status, uint64_t encode_ns) {
    if (!log_file) return;
    double gpu = f->counts.reused ? 0 : -1;
    NSUInteger sample_count = f->counters.sampleCount;
    NSData *samples = f->counters ? [f->counters resolveCounterRange:NSMakeRange(0,sample_count)] : nil;
    if (sample_count && samples.length == sample_count*sizeof(MTLCounterResultTimestamp)) {
        const MTLCounterResultTimestamp *t = samples.bytes;
        uint64_t end = t[sample_count-1].timestamp;
        if (f->tick_ns > 0 && t[0].timestamp && t[0].timestamp != MTLCounterErrorValue &&
            end != MTLCounterErrorValue && end >= t[0].timestamp)
            gpu = (end-t[0].timestamp)*f->tick_ns/1e6;
    }
    RTVCounts c = f->counts;
    if (status != MTLCommandBufferStatusCompleted) {
        for (unsigned i = 0; i < RTV_CLASSES; ++i) c.admitted[i] = c.covered[i] = 0;
    }
    flockfile(log_file);
    fprintf(log_file,"frame=%" PRIu64 " cars=%" PRIu64 "/%" PRIu64 " props=%" PRIu64 "/%" PRIu64
        " car_parts=%" PRIu64 "/%" PRIu64 " prop_parts=%" PRIu64 "/%" PRIu64
        " unresolved_cars=%" PRIu64 " unresolved_props=%" PRIu64 " empty_props=%" PRIu64 " omitted=%u"
        " blas_builds=%lu skin_updates=%u refit=%u reused=%u stable=%u forced=%u precull=%u model_hits=%u"
        " prepare_ms=%.6f encode_ms=%.6f gpu_ms=%.6f"
        " geometry_bytes=%" PRIu64 " model_bytes=%" PRIu64 " tlas_bytes=%lu scratch_bytes=%lu"
        " atlas_bytes=%lu in_flight_bytes=%" PRIu64 " status=%u\n",
        f->frame,c.covered[0],c.entities[0],c.covered[1],c.entities[1],
        c.admitted[0],c.expected[0],c.admitted[1],c.expected[1],c.unresolved[0],c.unresolved[1],c.empty[1],c.omitted,
        (unsigned long)f->builds.count,c.skin_updates,c.refit,c.reused,c.stable,c.forced,c.precull,c.model_hits,
        f->prepare_ns/1e6,encode_ns/1e6,gpu,
        f->live_geometry,f->model_bytes,(unsigned long)f->tlas.size,(unsigned long)f->scratch.length,
        (unsigned long)f->opacity_atlas.length,
        __atomic_load_n(&frame_live,__ATOMIC_RELAXED),status);
    fflush(log_file);
    funlockfile(log_file);
}

static void census_row(FILE *file, char which, uint64_t frame, RTVCaster r) {
    fprintf(file,"%c\t%" PRIu64 "\t%u\t%" PRIu64 "\t%08x\t%u\t%08x\t%u\t%u\t%08x\n",
            which,frame,r.kind,r.lifetime,r.owner,r.part,r.model,r.submesh,r.material,r.texture);
}

static void encode_probe(id<MTLCommandBuffer> command, const void *bytes, size_t size, NSArray *resources) {
    (void)bytes; (void)size;
    RTVFrame *f = resources[0], *scene = resources[1];
    id<MTLComputePipelineState> pipeline = resources[2];
    id<MTLIntersectionFunctionTable> filters = resources[3];
    id<MTLBuffer> rays = resources[4], hits = resources[5];
    id<MTLComputeCommandEncoder> e = [command computeCommandEncoder];
    e.label = @"Dynamic caster probes";
    [e setComputePipelineState:pipeline];
    [e setAccelerationStructure:scene->tlas atBufferIndex:0];
    [e setIntersectionFunctionTable:filters atBufferIndex:1];
    [e setBuffer:rays offset:0 atIndex:2];
    [e setBuffer:hits offset:0 atIndex:3];
    [e useResources:(const id<MTLResource> __unsafe_unretained *)scene->blas_resources.bytes
             count:scene->descriptor.instancedAccelerationStructures.count usage:MTLResourceUsageRead];
    [e useResource:resources[6] usage:MTLResourceUsageRead];
    [e dispatchThreads:MTLSizeMake(RTV_CLASSES,1,1) threadsPerThreadgroup:MTLSizeMake(RTV_CLASSES,1,1)];
    [e endEncoding];
    [command addCompletedHandler:^(id<MTLCommandBuffer> cb) {
        const uint32_t *result = hits.contents;
        BOOL complete = cb.status == MTLCommandBufferStatusCompleted;
        flockfile(census_file);
        const RTVCaster *candidates = f->expected.bytes;
        for (NSUInteger i = 0; i < f->expected.length/sizeof *candidates; ++i)
            census_row(census_file,'E',f->frame,candidates[i]);
        const RTVMember *members = scene->membership.bytes;
        if (complete) for (NSUInteger i = 0; i < scene->membership.length/sizeof *members; ++i)
            census_row(census_file,'A',f->frame,members[i].id);
        for (unsigned kind = 0; kind < RTV_CLASSES; ++kind) {
            RTVProbe sample = f->probes[kind];
            if (!sample.ray[7]) continue;
            uint32_t hit = complete ? result[kind*2] : 0;
            BOOL matched = hit && hit <= scene->membership.length/sizeof *members &&
                           members[hit-1].id.lifetime == sample.caster.lifetime;
            fprintf(census_file,"P\t%" PRIu64 "\t%u\t%u\t%u\t%08x\t%u\t%u\t%s\n",
                    f->frame,kind,sample.expected_hit,complete ? matched : UINT32_MAX,
                    sample.caster.model,sample.caster.part,sample.caster.submesh,sample.name);
        }
        fflush(census_file);
        funlockfile(census_file);
    }];
}

static void sample_frame(id<MTLCommandBuffer> command, RTVFrame *f, RTVFrame *scene) {
    if (!f->expected.length || !scene->tlas || !census_file || !probe_pipeline) return;
    id<MTLBuffer> atlas = scene->opacity_atlas;
    if (!atlas) atlas = [mtl newBufferWithLength:1 options:MTLResourceStorageModeShared];
    id<MTLIntersectionFunctionTable> filters = rt_scene_probe_filters(probe_pipeline,probe_any_hit,atlas);
    if (!filters) return;
    float rays[RTV_CLASSES][8];
    for (unsigned i = 0; i < RTV_CLASSES; ++i) memcpy(rays[i],f->probes[i].ray,sizeof rays[i]);
    id<MTLBuffer> input = [mtl newBufferWithBytes:rays length:sizeof rays options:MTLResourceStorageModeShared];
    id<MTLBuffer> output = [mtl newBufferWithLength:RTV_CLASSES*8 options:MTLResourceStorageModeShared];
    if (input && output) rt_native_encode(command,encode_probe,NULL,0,@[f,scene,probe_pipeline,filters,input,output,atlas]);
}

static void encode_dynamic(id<MTLCommandBuffer> command, const void *bytes, size_t size, NSArray *resources) {
    (void)bytes; (void)size;
    RTVFrame *f = resources[0];
    uint64_t start = log_file ? host_ticks() : 0;
    if (f->skins.count) {
        MTLComputePassDescriptor *pass = [MTLComputePassDescriptor computePassDescriptor];
        if (f->counters) {
            pass.sampleBufferAttachments[0].sampleBuffer = f->counters;
            pass.sampleBufferAttachments[0].startOfEncoderSampleIndex = 0;
            pass.sampleBufferAttachments[0].endOfEncoderSampleIndex = 1;
        }
        id<MTLComputeCommandEncoder> compute = [command computeCommandEncoderWithDescriptor:pass];
        compute.label = @"Ray scene skinning";
        [compute setComputePipelineState:f->skin_pipeline];
        for (RTVSkin *skin in f->skins) {
            RTVGeometry *g = skin->mesh;
            uint32_t morph = g->morph_vertices != nil;
            [compute setBuffer:g->skin_vertices offset:0 atIndex:0];
            [compute setBuffer:skin->palette offset:0 atIndex:1];
            [compute setBuffer:g->positions offset:0 atIndex:2];
            [compute setBuffer:g->morph_vertices ?: g->skin_vertices offset:0 atIndex:3];
            [compute setBuffer:skin->palette offset:morph ? 1024 : 0 atIndex:4];
            [compute setBytes:&morph length:sizeof morph atIndex:5];
            [compute dispatchThreads:MTLSizeMake(g->positions.length/12,1,1)
                 threadsPerThreadgroup:MTLSizeMake(f->skin_pipeline.threadExecutionWidth,1,1)];
        }
        [compute endEncoding];
    }
    MTLAccelerationStructurePassDescriptor *pass = [MTLAccelerationStructurePassDescriptor accelerationStructurePassDescriptor];
    if (f->counters) {
        pass.sampleBufferAttachments[0].sampleBuffer = f->counters;
        pass.sampleBufferAttachments[0].startOfEncoderSampleIndex = f->counters.sampleCount-2;
        pass.sampleBufferAttachments[0].endOfEncoderSampleIndex = f->counters.sampleCount-1;
    }
    id<MTLAccelerationStructureCommandEncoder> e = [command accelerationStructureCommandEncoderWithDescriptor:pass];
    e.label = @"Dynamic ray scene";
    for (RTVGeometry *g in f->builds)
        [e buildAccelerationStructure:g->blas descriptor:g->descriptor scratchBuffer:f->scratch scratchBufferOffset:0];
    for (RTVSkin *skin in f->skins) if (skin->refit) {
        RTVGeometry *g = skin->mesh;
        [e refitAccelerationStructure:g->blas descriptor:g->descriptor destination:nil
                         scratchBuffer:f->scratch scratchBufferOffset:0 options:MTLAccelerationStructureRefitOptionVertexData];
    }
    if (f->tlas) {
        [e useResources:(const id<MTLResource> __unsafe_unretained *)f->blas_resources.bytes
                 count:f->descriptor.instancedAccelerationStructures.count usage:MTLResourceUsageRead];
        if (f->refit_source)
            [e refitAccelerationStructure:f->refit_source descriptor:f->descriptor destination:f->tlas
                             scratchBuffer:f->scratch scratchBufferOffset:0];
        else
            [e buildAccelerationStructure:f->tlas descriptor:f->descriptor scratchBuffer:f->scratch scratchBufferOffset:0];
    }
    [e endEncoding];
    uint64_t duration = log_file ? host_ticks()-start : 0;
    [command addCompletedHandler:^(id<MTLCommandBuffer> cb) {
        if (cb.status != MTLCommandBufferStatusCompleted) __atomic_store_n(&gpu_failed,1,__ATOMIC_RELAXED);
        report(f,(unsigned)cb.status,duration);
    }];
}

// A vehicle that comes into range brings some ninety part structures, and building them in one frame costs
// several milliseconds of GPU time. Entities new to the scene therefore build a bounded number of structures
// per frame and join it whole once all of theirs are built. An entity already in the scene never drops out:
// its new geometry builds at once. Carbon's quality mode also paces the first scene over raster frames.
typedef struct {
    NSArray<RTVGeometry *> *geometry;
    const RTVPart *parts;
    NSMutableSet<NSNumber *> *chosen, *known;
    NSMutableArray<RTVGeometry *> *builds;
} RTVPaceSelection;

static CarShadowPacePart pace_part(void *context, size_t i) {
    const RTVPaceSelection *selection = context;
    RTVGeometry *g = selection->geometry[i];
    if (g->scheduled || [selection->chosen containsObject:@(g->serial)]) return CAR_SHADOW_PACE_SKIP;
    return [selection->known containsObject:@(selection->parts[i].id.lifetime)]
        ? CAR_SHADOW_PACE_KNOWN : CAR_SHADOW_PACE_NEW;
}

static void pace_choose(void *context, size_t i) {
    const RTVPaceSelection *selection = context;
    RTVGeometry *g = selection->geometry[i];
    [selection->chosen addObject:@(g->serial)];
    [selection->builds addObject:g];
}

static NSMutableArray<RTVGeometry *> *paced_geometry;   // own the reduced snapshot: its fields retain nothing
static NSMutableData *paced_parts;
static NSArray<RTVGeometry *> *pace_builds(RTVSnapshot *s) {
    NSMutableArray<RTVGeometry *> *builds = [NSMutableArray new];
    NSUInteger count = s->geometry.count;
    const RTVPart *parts = s->parts.bytes;
    NSMutableSet<NSNumber *> *chosen = [NSMutableSet new], *known = [NSMutableSet new];
    for (RTVGeometry *g in s->geometry)
        if (!g->scheduled && ![chosen containsObject:@(g->serial)]) { [chosen addObject:@(g->serial)]; [builds addObject:g]; }
    if (!car_shadow_pace_needed(builds.count, previous && previous->tlas)) return builds;
    const RTVMember *members = previous->membership.bytes;
    for (NSUInteger i = 0; i < previous->membership.length/sizeof *members; ++i) [known addObject:@(members[i].id.lifetime)];
    [builds removeAllObjects];
    [chosen removeAllObjects];
    RTVPaceSelection selection = {s->geometry, parts, chosen, known, builds};
    car_shadow_pace_select(count, &selection, pace_part, pace_choose);
    NSMutableSet<NSNumber *> *held = [NSMutableSet new];
    for (NSUInteger i = 0; i < count; ++i)
        if (!s->geometry[i]->scheduled && ![chosen containsObject:@(s->geometry[i]->serial)])
            [held addObject:@(parts[i].id.lifetime)];
    NSMutableArray<RTVGeometry *> *geometry = [NSMutableArray new];
    NSMutableData *kept = [NSMutableData new];
    for (NSUInteger i = 0; i < count; ++i) {
        if ([held containsObject:@(parts[i].id.lifetime)]) continue;
        [geometry addObject:s->geometry[i]];
        [kept appendBytes:&parts[i] length:sizeof parts[i]];
    }
    if (!geometry.count) {
        for (RTVGeometry *g in s->geometry)
            if (!g->scheduled && ![chosen containsObject:@(g->serial)]) { [chosen addObject:@(g->serial)]; [builds addObject:g]; }
        return builds;
    }
    for (unsigned kind = 0; kind < RTV_CLASSES; ++kind)
        if ([held containsObject:@(s->probes[kind].caster.lifetime)]) s->probes[kind].ray[7] = 0;
    s->geometry = paced_geometry = geometry;
    s->parts = paced_parts = kept;
    return builds;
}

static id<MTLBuffer> build_scratch(NSUInteger length) {
    length = MAX(length,1);
    if (shared_scratch.length < length)
        shared_scratch = [mtl newBufferWithLength:length options:MTLResourceStorageModePrivate];
    return shared_scratch;
}

static RTVFrame *prepare(RTVSnapshot snapshot) {
    RTVFrame *f = [RTVFrame new];
    f->frame = pending_frame;
    f->counts = snapshot.counts;
    f->expected = snapshot.expected;
    if (!snapshot.geometry.count) { memcpy(f->probes,snapshot.probes,sizeof f->probes); return f; }
    NSArray<RTVGeometry *> *builds = pace_builds(&snapshot);
    memcpy(f->probes,snapshot.probes,sizeof f->probes);
#if NFS_GAME == NFS_GAME_PRIVATE
    if (rt_quality_requested() && rt_sun_requested() &&
        car_shadow_pace_first_batch(builds.count, previous && previous->tlas)) {
        // Prime the BLAS cache in bounded batches while the game keeps raster shadows.
        // Publish the first TLAS only when every live part can be included.
        NSArray<RTVGeometry *> *batch = [builds subarrayWithRange:NSMakeRange(0,CAR_SHADOW_PACE_CAP)];
        NSUInteger scratch = 0;
        for (RTVGeometry *g in batch) scratch = MAX(scratch,g->scratch);
        f->scratch = build_scratch(scratch);
        if (!f->scratch) return f;
        f->builds = batch;
        for (unsigned kind = 0; kind < RTV_CLASSES; ++kind)
            f->counts.admitted[kind] = f->counts.covered[kind] = 0;
        NSMutableArray<RTVSkin *> *skins = [NSMutableArray new];
        for (RTVSkin *skin in snapshot.skins)
            if ([batch containsObject:skin->mesh]) [skins addObject:skin];
        f->skins = skins;
        f->counts.skin_updates = (unsigned)skins.count;
        f->skin_pipeline = skin_pipeline;
        return f;
    }
#endif
    NSUInteger count = snapshot.geometry.count;
    NSMutableData *membership = [NSMutableData dataWithLength:count*sizeof(RTVMember)];
    NSMutableData *poses = [NSMutableData dataWithLength:count*64];
    RTVMember *members = membership.mutableBytes;
    float *matrices = poses.mutableBytes;
    const RTVPart *parts = snapshot.parts.bytes;
    RTVGeometry * __unsafe_unretained *objects = (RTVGeometry * __unsafe_unretained *)calloc(count,sizeof *objects);
    if (!objects) return f;
    [snapshot.geometry getObjects:objects range:NSMakeRange(0,count)];
    for (NSUInteger i = 0; i < count; ++i) {
        members[i] = (RTVMember){parts[i].id,objects[i]->serial};
        memcpy(matrices+i*16,parts[i].matrix,64);
        f->has_cutouts |= objects[i]->cutout;
    }
    BOOL same = previous && [previous->membership isEqualToData:membership];
    BOOL force_build = rebuild || (compare && (roster_step&1));
    f->counts.stable = same;
    f->counts.forced = force_build;
    if (!force_build && same && !snapshot.skins.count && !builds.count && [previous->poses isEqualToData:poses]) {
        free(objects);
        f->counts.reused = 1;
        f->tlas = previous->tlas;
        f->scratch = previous->scratch;
        f->opacity_atlas = previous->opacity_atlas;
        return f;
    }
    f->membership = membership;
    f->poses = poses;
    f->opacity_atlas = opacity_atlas;
    f->skins = snapshot.skins;
    f->skin_pipeline = skin_pipeline;
    f->counts.skin_updates = (unsigned)f->skins.count;
    f->geometry = snapshot.geometry;
    f->instances = [mtl newBufferWithLength:count*sizeof(MTLAccelerationStructureUserIDInstanceDescriptor)
                                   options:MTLResourceStorageModeShared];
    if (!f->instances) { free(objects); return f; }
    MTLAccelerationStructureUserIDInstanceDescriptor *instances = f->instances.contents;
    NSUInteger scratch = 0;
    NSUInteger palette_bytes = 0;
    for (RTVSkin *skin in f->skins) {
        if (skin->refit) scratch = MAX(scratch,skin->mesh->refit_scratch);
        palette_bytes += skin->palette.length;
    }
    f->descriptor = [MTLInstanceAccelerationStructureDescriptor descriptor];
    f->descriptor.usage = MTLAccelerationStructureUsageRefit;
    f->descriptor.instanceDescriptorType = MTLAccelerationStructureInstanceDescriptorTypeUserID;
    f->descriptor.instanceDescriptorBuffer = f->instances;
    f->descriptor.instanceCount = count;
    if (same) {
        memcpy(instances,previous->instances.contents,f->instances.length);
        f->descriptor.instancedAccelerationStructures = previous->descriptor.instancedAccelerationStructures;
        f->blas_resources = previous->blas_resources;
        f->path_materials = previous->path_materials;
    } else {
        NSMutableArray *blas = [NSMutableArray new];
        NSMutableDictionary<NSNumber *, NSNumber *> *slots = [NSMutableDictionary new];
        for (NSUInteger i = 0; i < count; ++i) {
            RTVGeometry *g = objects[i];
            NSNumber *key = @(g->serial), *slot = slots[key];
            if (!slot) {
                slot = slots[key] = @(blas.count);
                [blas addObject:g->blas];
            }
            uint32_t mask = 0xff;
#if NFS_GAME == NFS_GAME_MW
            // Street-lamp rays can omit moving scenery on the emitter end of the segment.
            if (parts[i].kind == RTV_PROP) mask = 0x80;
            // One bit is left to glass, so a ray can ask for vehicle glass alone.
            else if (parts[i].material != RTV_GLASS) mask &= ~(uint32_t)RT_VEHICLES_GLASS_MASK;
#endif
            instances[i] = (MTLAccelerationStructureUserIDInstanceDescriptor){
                .options=MTLAccelerationStructureInstanceOptionDisableTriangleCulling,.mask=mask,
                .userID=(uint32_t)i+1,.accelerationStructureIndex=slot.unsignedIntValue};
        }
        f->descriptor.instancedAccelerationStructures = blas;
        NSMutableData *resources = [NSMutableData dataWithLength:blas.count*sizeof(id)];
        [blas getObjects:(id __unsafe_unretained *)resources.mutableBytes range:NSMakeRange(0,blas.count)];
        f->blas_resources = resources;
        if (rt_path_materials()) {
            id<MTLBuffer> table = [mtl newBufferWithLength:count*sizeof(RTPathMaterial) options:MTLResourceStorageModeShared];
            if (table) {
                NSMutableSet *textures = [NSMutableSet new];
                RTPathMaterial *rows = table.contents;
                for (NSUInteger i = 0; i < count; ++i) {
                    RTVGeometry *g = objects[i];
                    id<MTLTexture> image = g->path_image;
                    rows[i] = rt_path_material(image,g->key.path_flags&~RT_PATH_TEXTURED);
                    if (image) [textures addObject:image];
                }
                f->path_materials = @[table,textures.allObjects];
            }
        }
    }
    free(objects);
    for (RTVGeometry *g in builds) scratch = MAX(scratch,g->scratch);
    for (NSUInteger i = 0; i < count; ++i)
        for (unsigned col = 0; col < 4; ++col)
            memcpy(&instances[i].transformationMatrix.columns[col],parts[i].matrix+col*4,12);
    MTLAccelerationStructureSizes sizes = same ? previous->sizes : [mtl accelerationStructureSizesWithDescriptor:f->descriptor];
    f->sizes = sizes;
    // A bounded number of successive pose updates avoids unbounded traversal
    // degradation on long-lived membership. Rebuild control holds the inputs fixed.
    if (!force_build && same && pose_updates < 120)
        f->refit_source = previous->tlas;
    scratch = MAX(scratch, f->refit_source ? sizes.refitScratchBufferSize : sizes.buildScratchBufferSize);
    f->scratch = build_scratch(scratch);
    if (!f->scratch) return f;
    // Every update and query uses the same Metal queue, including recorded
    // lists. Refit in place after the earlier frame's traversal completes.
    f->tlas = same ? previous->tlas : [mtl newAccelerationStructureWithSize:sizes.accelerationStructureSize];
    if (f->tlas) {
        f->builds = builds;
        f->counts.refit = f->refit_source != nil;
        f->bytes = (same ? 0 : f->tlas.size)+f->instances.length+palette_bytes;
        __atomic_fetch_add(&frame_live,f->bytes,__ATOMIC_RELAXED);
    }
    return f;
}

static void capture_frame(BOOL precull) {
    // Both Present adapters increment dev.frames before flushing native work.
    uint64_t frame = dev.frames+precull;
    if (pending_frame == frame) return;
    if (!rt_scene_supported(mtl)) return;
    if (__atomic_exchange_n(&gpu_failed,0,__ATOMIC_RELAXED)) rt_vehicles_reset();
    uint64_t start = host_ticks();
    if (diag_on && diag_dir && !log_file) {
        char path[1024];
        snprintf(path,sizeof path,"%s/rt-vehicles.log",diag_dir);
        log_file = fopen(path,"w");
        if (probe) {
            snprintf(path,sizeof path,"%s/rt-vehicles.census",diag_dir);
            census_file = fopen(path,"w");
        }
    }
    ++roster_step;
    if (!geometry_cache) geometry_cache = [NSMutableDictionary new];
    if (roster_step % 60 == 0) {
        for (NSNumber *key in model_cache.allKeys)
            if (model_cache[key]->used+120 < roster_step) evict_model(key);
        for (NSData *key in geometry_cache.allKeys) {
            RTVGeometry *g = geometry_cache[key];
            if (g->used+120 >= roster_step) continue;
            unsigned fast = ((g->key.row>>3)*2654435761u) % RTV_FAST_CACHE;
            if (fast_geometry[fast] == g) fast_geometry[fast] = nil;
            used_geometry -= g->bytes;
            [geometry_cache removeObjectForKey:key];
        }
    }
    pending_geometry = [NSMutableArray new];
    pending_skins = [NSMutableArray new];
    pending_parts = [NSMutableData new];
    pending_expected = census_file && roster_step%480 == 1 ? [NSMutableData new] : nil;
    RTVSnapshot snapshot = {.geometry=pending_geometry,.parts=pending_parts,.expected=pending_expected,.skins=pending_skins};
    collect_guest(&snapshot);
    pending_counts = snapshot.counts;
    memcpy(pending_probes,snapshot.probes,sizeof pending_probes);
    pending_counts.precull = precull;
    pending_frame = frame;
    capture_ns = host_ticks()-start;
}

#ifndef RT_SCENE_TEST
#if NFS_GAME == NFS_GAME_PRIVATE
void carbon_rt_vehicles_world(Cpu *c, void (*original)(Cpu *)) {
    if (rt_vehicles_enabled() && M32(0x00a99bbc) == 6) capture_frame(YES);
    original(c);
}

void carbon_rt_vehicles_cars(Cpu *c, void (*original)(Cpu *)) {
    if (rt_vehicles_enabled() && M32(0x00a99bbc) == 6) capture_frame(YES);
    original(c);
}
#else
void f_007538D0_orig(Cpu *c);
void f_007538D0(Cpu *c) {
    if (rt_vehicles_enabled() && M32(0x00925e90) == 6) capture_frame(YES);
    f_007538D0_orig(c);
}
#endif
#endif

static void build_frame(id<MTLCommandBuffer> command, BOOL precull) {
    uint64_t frame = dev.frames+precull;
    if (built_frame == frame) return;
    capture_frame(precull);
    if (pending_frame != frame || !pending_geometry) return;
    built_frame = frame;
    uint64_t start = host_ticks();
    NSArray *geometry = pending_geometry;
    NSMutableData *parts = pending_parts;
    RTVSnapshot snapshot = {.geometry=pending_geometry,.parts=parts,.expected=pending_expected,
                            .skins=pending_skins,.counts=pending_counts};
    memcpy(snapshot.probes,pending_probes,sizeof snapshot.probes);
    RTVFrame *f = prepare(snapshot);
    pending_geometry = nil;
    pending_skins = nil;
    pending_parts = nil;
    pending_expected = nil;
    f->live_geometry = __atomic_load_n(&geometry_live,__ATOMIC_RELAXED);
    f->model_bytes = used_models;
    if (f->counts.reused || (!f->tlas && !f->builds.count)) {
        f->prepare_ns = capture_ns+host_ticks()-start;
        if (!f->tlas) previous = nil;
        else sample_frame(command,f,previous);
        unsigned status = geometry.count && !f->tlas ? MTLCommandBufferStatusError : MTLCommandBufferStatusCompleted;
        report(f,status,0);
        return;
    }
    timestamps(f);
    f->prepare_ns = capture_ns+host_ticks()-start;
    rt_native_encode(command,encode_dynamic,NULL,0,@[f]);
    for (RTVGeometry *g in f->builds) g->scheduled = YES;
    for (RTVSkin *skin in f->skins) skin->mesh->last_palette = skin->pose;
    pose_updates = f->counts.refit ? pose_updates+1 : 0;
    previous = f->tlas ? f : nil;
    sample_frame(command,f,f);
}

int rt_vehicles_shadows_ready(void) {
    return built_frame == dev.frames+1 && rt_vehicles_tlas() != nil;
}

int rt_vehicles_prepare_shadows(id<MTLCommandBuffer> command) {
    build_frame(command,YES);
    return rt_vehicles_shadows_ready();
}

void rt_vehicles_flush(id<MTLCommandBuffer> command, int racing) {
    if (!racing) {
        if (geometry_cache) rt_vehicles_reset();
        return;
    }
    build_frame(command,NO);
}

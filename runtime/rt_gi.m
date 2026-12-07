#include "render_internal.h"
#include "render_gbuffer.h"
#include "daynight.h"
#include "lighting_colour.h"
#include "night_lamps.h"
#include "particles_physical.h"
#include "pipeline_cache.h"
#include "report_position.h"
#include "rt_bounce.h"
#include "rt_bounce_msl.h"
#include "rt_gi.h"
#include "rt_gi_msl.h"
#include "rt_native.h"
#include "rt_path.h"
#include "rt_scene.h"
#include "rt_shadow_msl.h"
#include "rt_vehicles.h"
#include "rt_world.h"
#include <math.h>
#include <simd/simd.h>

extern int daynight_bounce_live(void);
extern int postfx_look_variant(const char *);
extern int postfx_look_listed(const char *);

enum { GI_DIVISOR=4, GI_LAMP_SIDE=32, GI_LAMP_STEP=16, GI_LAMPS_PER_CELL=4 };

typedef struct {
    simd_float4x4 inverse, previous, view;
    simd_float4 sun, sunlight, eye, grid_origin;
    simd_uint4 control;  // frame seed, history valid, lamps present, sidecar present
    simd_uint4 proof;
} GIFrame;

typedef struct {
    simd_float4 position, rgb;
    uint32_t fixture;
    float soft, padding[2];
} GILamp;

typedef struct { simd_float4 position, luma; simd_uint4 caster; } GIProofSample;
typedef struct {
    char magic[4];
    uint32_t width, height, frame;
    float player[3], time;
} GIProofHeader;

_Static_assert(sizeof(GIFrame)==288 && sizeof(GILamp)==48 && sizeof(GIProofSample)==48 &&
               sizeof(GIProofHeader)==32, "GI Metal layout");

int rt_gi_requested(void) {
    static dispatch_once_t once;
    static int enabled;
    dispatch_once(&once,^{
        const char *value = getenv("NFS_RT_GI");
        enabled = value && (!strcmp(value,"1") || !strcmp(value,"on")) && !rt_path_requested();
    });
    return enabled;
}

@interface GIPipelines : NSObject {
@public
    id<MTLComputePipelineState> trace, filter, measure;
    id<MTLRenderPipelineState> apply;
    id<MTLFunction> cutout;
    NSArray<id<MTLBuffer>> *atlases;
    NSArray<id<MTLIntersectionFunctionTable>> *tables;
}
@end
@implementation GIPipelines
@end

static GIPipelines *pipelines[2][2];
static unsigned pipeline_state[2][2], gpu_failed;
static id<MTLBuffer> placeholder, lamps_buffer, cells_buffer;
static simd_float2 lamp_origin;
static id<MTLTexture> history[2], guides[2], filtered;
static uint64_t last_frame = UINT64_MAX;
static simd_float4x4 last_projection;
static simd_float3 last_eye, last_direction;
static const char *proof_times;
static BOOL proof_enabled;
static uint32_t proof_rect[4];
static float proof_start = -1;
static simd_float3 proof_position;
static float proof_radius;
static RTWorldCasterKey omit_keys[8];
static unsigned omit_count;
static id<MTLAccelerationStructure> omit_scene;
static id<MTLBuffer> omit_indices;

static void gi_diag_init(void) {
    static BOOL ready;
    if (ready) return;
    ready = YES;
    const char *omit = getenv("BOOT_DIAG_RT_GI_OMIT");
    while (omit && *omit && omit_count < sizeof omit_keys/sizeof *omit_keys) {
        RTWorldCasterKey *key = omit_keys+omit_count;
        int end = 0;
        if (sscanf(omit,"%u:%u%n",&key->section,&key->placement,&end)!=2 ||
            (omit[end] && omit[end]!=',')) { omit_count=0; break; }
        ++omit_count;
        omit += end;
        if (*omit==',') ++omit;
    }
    if (omit && *omit) omit_count=0;
    proof_times = getenv("BOOT_DIAG_RT_GI_PROOF");
    if (!proof_times) return;
    if (*proof_times=='@') {
        float x,y,z,radius;
        if (sscanf(proof_times+1,"%f,%f,%f,%f",&x,&y,&z,&radius)!=4 ||
            !isfinite(x) || !isfinite(y) || !isfinite(z) || !isfinite(radius) || !(radius>0)) return;
        proof_position = (simd_float3){x,y,z};
        proof_radius = radius;
    }
    const char *rect = strchr(proof_times,':');
    if (rect && sscanf(rect+1,"%u,%u,%u,%u",&proof_rect[0],&proof_rect[1],&proof_rect[2],&proof_rect[3]) != 4)
        proof_rect[2] = proof_rect[3] = 0;
    proof_enabled = YES;
}

static GIPipelines *gi_pipelines(BOOL msaa, BOOL fp16) {
    unsigned *state = &pipeline_state[msaa][fp16];
    switch (__atomic_load_n(state,__ATOMIC_ACQUIRE)) {
        case 0: break;
        case 2: return pipelines[msaa][fp16];
        default: return nil;
    }
    __atomic_store_n(state,1,__ATOMIC_RELAXED);
    const int compact = render_gbuffer_compact;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{ @autoreleasepool {
        NSString *source = [NSString stringWithFormat:
            @"#define GB_COMPACT %d\n#define GI_MS %d\n#define GI_PROOF %d\n#define GI_FP16 %d\n#define GI_OMIT %d\n%s%s%s%s%s",
            compact,msaa,proof_enabled,fp16,omit_count!=0,rt_shadow_msl,RT_OPACITY_INTERSECTION_MSL,
            GBUFFER_READ_MSL,GBUFFER_SAMPLE_MSL,gi_msl];
        NSError *error = nil;
        id<MTLLibrary> library = pipeline_library_source(source,"raster diffuse GI",&error);
        GIPipelines *p = [GIPipelines new];
        p->cutout = [library newFunctionWithName:@"world_cutout"];
        MTLComputePipelineDescriptor *compute = [MTLComputePipelineDescriptor new];
        compute.computeFunction = [library newFunctionWithName:@"gi_trace"];
        compute.label = @"GI trace and history";
        if (compute.computeFunction && p->cutout) {
            compute.linkedFunctions = [MTLLinkedFunctions new];
            compute.linkedFunctions.functions = @[p->cutout];
            p->trace = [mtl newComputePipelineStateWithDescriptor:compute options:0 reflection:nil error:&error];
        }
        id<MTLFunction> filter = [library newFunctionWithName:@"gi_filter"];
        if (p->trace && filter) p->filter = [mtl newComputePipelineStateWithFunction:filter error:&error];
        if (proof_enabled && p->filter) {
            id<MTLFunction> measure = [library newFunctionWithName:@"gi_measure"];
            if (measure) p->measure = [mtl newComputePipelineStateWithFunction:measure error:&error];
        }
        MTLRenderPipelineDescriptor *render = [MTLRenderPipelineDescriptor new];
        render.label = @"GI composite";
        render.vertexFunction = [library newFunctionWithName:@"gi_fullscreen"];
        render.fragmentFunction = [library newFunctionWithName:@"gi_apply"];
        MTLRenderPipelineColorAttachmentDescriptor *color = render.colorAttachments[0];
        color.pixelFormat = fp16 ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm;
        color.blendingEnabled = YES;
        color.sourceRGBBlendFactor = MTLBlendFactorOne;
        color.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        color.writeMask = MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue;
        if (p->filter && render.vertexFunction && render.fragmentFunction)
            p->apply = [mtl newRenderPipelineStateWithDescriptor:render error:&error];
        if (!p->apply || (proof_enabled && !p->measure)) {
            fprintf(stderr,"raster GI pipeline: %s\n",error.localizedDescription.UTF8String ?: "missing Metal function");
            __atomic_store_n(state,3,__ATOMIC_RELEASE);
            return;
        }
        pipelines[msaa][fp16] = p;
        __atomic_store_n(state,2,__ATOMIC_RELEASE);
    }});
    return nil;
}

static BOOL gi_filters(GIPipelines *p, id<MTLBuffer> world, id<MTLBuffer> cars) {
    if (p->atlases[0] == world && p->atlases[1] == cars) return YES;
    id<MTLIntersectionFunctionTable> w = rt_scene_probe_filters(p->trace,p->cutout,world);
    id<MTLIntersectionFunctionTable> c = world == cars ? w : rt_scene_probe_filters(p->trace,p->cutout,cars);
    if (!w || !c) return NO;
    p->atlases = @[world,cars];
    p->tables = @[w,c];
    return YES;
}

static BOOL gi_textures(NSUInteger width, NSUInteger height) {
    width = (width+GI_DIVISOR-1)/GI_DIVISOR;
    height = (height+GI_DIVISOR-1)/GI_DIVISOR;
    if (filtered.width == width && filtered.height == height) return YES;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
        width:width height:height mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> next = [mtl newTextureWithDescriptor:d];
    id<MTLTexture> h0 = [mtl newTextureWithDescriptor:d], h1 = [mtl newTextureWithDescriptor:d];
    id<MTLTexture> g0 = [mtl newTextureWithDescriptor:d], g1 = [mtl newTextureWithDescriptor:d];
    if (!next || !h0 || !h1 || !g0 || !g1) return NO;
    filtered = next;
    history[0] = h0; history[1] = h1;
    guides[0] = g0; guides[1] = g1;
    last_frame = UINT64_MAX;
    return YES;
}

// The same immutable lamp grid can be read by several recorded frames in flight.
static BOOL gi_lamps(GIFrame *f, simd_float3 player, BOOL mute) {
    float level = daynight_headlight_scale()*daynight_lamp_level()/NIGHT_LIGHT_ILLUMINANCE_DIVISOR;
    if (level <= .0001f) return YES;
    unsigned count = 0;
    const NightLamp *list = night_lamps_current(&count);
    if (!count) return YES;
    unsigned muted = UINT_MAX;
    if (mute) {
        float distance = INFINITY;
        for (unsigned i=0; i<count; ++i) {
            const float *pos = list[i].position;
            float d = simd_distance_squared(player,(simd_float3){pos[0],pos[1],pos[2]});
            if (d >= distance) continue;
            distance = d;
            muted = i;
        }
        if (muted < count) {
            static uint32_t logged_fixture = UINT32_MAX;
            const NightLamp *l = list+muted;
            if (l->fixture != logged_fixture) {
                logged_fixture = l->fixture;
                diag_event("rt-gi muted lamp fixture=%u at %.3f,%.3f,%.3f",l->fixture,l->position[0],l->position[1],l->position[2]);
            }
        }
    }
    float white[3];
    lighting_colour_white(NIGHT_LAMP_WARM_K,white);
    simd_float2 origin = floor(f->eye.xy/GI_LAMP_STEP)*GI_LAMP_STEP-GI_LAMP_SIDE*GI_LAMP_STEP/2;
    f->grid_origin.xy = origin;
    // Entry zero is the empty cell sentinel.
    NSMutableData *rows = [NSMutableData dataWithLength:sizeof(GILamp)];
    for (unsigned i=0; i<count && rows.length/sizeof(GILamp)<UINT16_MAX; ++i) {
        if (i == muted) continue;
        const NightLamp *l = list+i;
        float radius = l->radius;
        simd_float2 local = (simd_float2){l->position[0],l->position[1]}-origin;
        if (!(radius>0) || simd_any(local < -radius) || simd_any(local > GI_LAMP_SIDE*GI_LAMP_STEP+radius)) continue;
        float luma = lighting_colour_luminance(l->rgb);
        if (!(luma>0)) continue;
        GILamp lamp = {
            .position={l->position[0],l->position[1],l->position[2],radius*radius},
            .rgb={white[0],white[1],white[2],luma*level*night_lamp_gain(l)},
            .fixture=rt_world_lamp_instance(l->fixture),.soft=night_lamp_soft(l),
        };
        [rows appendBytes:&lamp length:sizeof lamp];
    }
    if (rows.length == sizeof(GILamp)) return YES;
    f->control.z = 1;
    if (cells_buffer && simd_all(origin==lamp_origin) && lamps_buffer.length==rows.length &&
        !memcmp(lamps_buffer.contents,rows.bytes,rows.length)) return YES;

    const GILamp *lamps = rows.bytes;
    id<MTLBuffer> grid = [mtl newBufferWithLength:GI_LAMP_SIDE*GI_LAMP_SIDE*sizeof(simd_ushort4)
                                       options:MTLResourceStorageModeShared];
    id<MTLBuffer> packed = [mtl newBufferWithBytes:rows.bytes length:rows.length options:MTLResourceStorageModeShared];
    if (!grid || !packed) return NO;
    simd_ushort4 *ids = grid.contents;
    memset(ids,0,grid.length);
    for (unsigned i=1; i<rows.length/sizeof(*lamps); ++i) {
        simd_float2 local = (lamps[i].position.xy-origin)/GI_LAMP_STEP;
        float reach = sqrtf(lamps[i].position.w)/GI_LAMP_STEP;
        int min_x = MAX(0,(int)floorf(local.x-reach)), max_x = MIN(GI_LAMP_SIDE-1,(int)floorf(local.x+reach));
        int min_y = MAX(0,(int)floorf(local.y-reach)), max_y = MIN(GI_LAMP_SIDE-1,(int)floorf(local.y+reach));
        for (int y=min_y; y<=max_y; ++y) for (int x=min_x; x<=max_x; ++x) {
            simd_float2 center = (simd_float2){x+.5f,y+.5f};
            float distance = simd_distance_squared(center,local);
            simd_ushort4 row = ids[y*GI_LAMP_SIDE+x];
            for (unsigned j=0; j<GI_LAMPS_PER_CELL; ++j) {
                unsigned old = row[j];
                if (old && distance >= simd_distance_squared(center,(lamps[old].position.xy-origin)/GI_LAMP_STEP)) continue;
                for (unsigned k=GI_LAMPS_PER_CELL-1; k>j; --k) row[k] = row[k-1];
                row[j] = (uint16_t)i;
                ids[y*GI_LAMP_SIDE+x] = row;
                break;
            }
        }
    }
    cells_buffer = grid;
    lamps_buffer = packed;
    lamp_origin = origin;
    return YES;
}

static void gi_use_children(id<MTLComputeCommandEncoder> encoder, NSArray *children) {
    id<MTLResource> __unsafe_unretained batch[256];
    for (NSUInteger offset=0; offset<children.count; offset+=256) {
        NSUInteger count = MIN(children.count-offset,256);
        [children getObjects:(id __unsafe_unretained *)batch range:NSMakeRange(offset,count)];
        [encoder useResources:batch count:count usage:MTLResourceUsageRead];
    }
}

enum {
    GI_PIPELINES, GI_WORLD, GI_CARS, GI_MATERIALS, GI_TRANSFORMS, GI_ATLASES, GI_TABLES,
    GI_WORLD_CHILDREN, GI_CAR_CHILDREN, GI_LAMPS, GI_LAMP_CELLS, GI_DEPTH, GI_SURFACE,
    GI_DEPTH_MS, GI_HISTORY, GI_OLD_GUIDE, GI_NEXT, GI_GUIDE, GI_FILTERED,
    GI_TRACE_PASS, GI_FILTER_PASS, GI_APPLY_PASS, GI_OMIT_BUFFER, GI_PROOF_BUFFER, GI_PROOF_FINISH,
};
static void gi_encode(id<MTLCommandBuffer> cb, const void *bytes, size_t size, NSArray *r) {
    if (size != sizeof(GIFrame)) abort();
    const GIFrame *f = bytes;
    GIPipelines *p = r[GI_PIPELINES];
    id<MTLTexture> next = r[GI_NEXT];
    id<MTLComputeCommandEncoder> trace = [cb computeCommandEncoderWithDescriptor:r[GI_TRACE_PASS]];
    trace.label = @"GI trace and history";
    [trace setComputePipelineState:p->trace];
    [trace setBytes:f length:sizeof *f atIndex:1];
    NSArray *materials = r[GI_MATERIALS], *atlases = r[GI_ATLASES], *tables = r[GI_TABLES];
    for (unsigned i=0; i<3; ++i) [trace setBuffer:materials[i] offset:0 atIndex:2+i];
    [trace setBuffer:r[GI_TRANSFORMS] offset:0 atIndex:5];
    [trace setBuffer:r[GI_LAMPS] offset:0 atIndex:6];
    [trace setBuffer:r[GI_LAMP_CELLS] offset:0 atIndex:7];
    if (p->measure) [trace setBuffer:r[GI_PROOF_BUFFER] offset:0 atIndex:8];
    if (omit_count) [trace setBuffer:r[GI_OMIT_BUFFER] offset:0 atIndex:9];
    [trace setAccelerationStructure:r[GI_WORLD] atBufferIndex:10];
    [trace setAccelerationStructure:r[GI_CARS] atBufferIndex:11];
    [trace setIntersectionFunctionTable:tables[0] atBufferIndex:12];
    [trace setIntersectionFunctionTable:tables[1] atBufferIndex:13];
    uint32_t layers = 3;
    [trace setBytes:&layers length:sizeof layers atIndex:14];
    [trace useResource:atlases[0] usage:MTLResourceUsageRead];
    [trace useResource:atlases[1] usage:MTLResourceUsageRead];
    gi_use_children(trace,r[GI_WORLD_CHILDREN]);
    gi_use_children(trace,r[GI_CAR_CHILDREN]);
    // Bind nil sidecars on the depth-only path. The uniform flag excludes all accesses.
    [trace setTexture:r[GI_DEPTH] atIndex:0];
    [trace setTexture:f->control.w?r[GI_SURFACE]:nil atIndex:1];
    [trace setTexture:r[GI_DEPTH_MS]==NSNull.null?nil:r[GI_DEPTH_MS] atIndex:2];
    [trace setTexture:r[GI_HISTORY] atIndex:3];
    [trace setTexture:r[GI_OLD_GUIDE] atIndex:4];
    [trace setTexture:next atIndex:5];
    [trace setTexture:r[GI_GUIDE] atIndex:6];
    MTLSize groups = MTLSizeMake((next.width+7)/8,(next.height+7)/8,1);
    MTLSize threads = MTLSizeMake(8,8,1);
    [trace dispatchThreadgroups:groups threadsPerThreadgroup:threads];
    [trace endEncoding];

    id<MTLComputeCommandEncoder> filter = [cb computeCommandEncoderWithDescriptor:r[GI_FILTER_PASS]];
    filter.label = @"GI edge filter";
    [filter setComputePipelineState:p->filter];
    [filter setTexture:next atIndex:0];
    [filter setTexture:r[GI_GUIDE] atIndex:1];
    [filter setTexture:r[GI_FILTERED] atIndex:2];
    [filter dispatchThreadgroups:groups threadsPerThreadgroup:threads];
    [filter endEncoding];

    simd_float4 w_row = simd_transpose(f->inverse).columns[3];
    MTLRenderPassDescriptor *apply_pass = r[GI_APPLY_PASS];
    if (f->proof.x) {
        id<MTLComputeCommandEncoder> measure = [cb computeCommandEncoder];
        [measure setComputePipelineState:p->measure];
        [measure setBuffer:r[GI_PROOF_BUFFER] offset:0 atIndex:0];
        [measure setBytes:&w_row length:sizeof w_row atIndex:1];
        [measure setTexture:r[GI_DEPTH] atIndex:0];
        [measure setTexture:r[GI_FILTERED] atIndex:1];
        [measure setTexture:r[GI_GUIDE] atIndex:2];
        [measure setTexture:apply_pass.colorAttachments[0].texture atIndex:3];
        [measure dispatchThreadgroups:groups threadsPerThreadgroup:threads];
        [measure endEncoding];
        [cb addCompletedHandler:r[GI_PROOF_FINISH]];
    }

    id<MTLRenderCommandEncoder> apply = [cb renderCommandEncoderWithDescriptor:apply_pass];
    apply.label = @"GI composite";
    [apply setRenderPipelineState:p->apply];
    [apply setFragmentBytes:&w_row length:sizeof w_row atIndex:0];
    [apply setFragmentTexture:r[GI_DEPTH] atIndex:0];
    [apply setFragmentTexture:r[GI_FILTERED] atIndex:1];
    [apply setFragmentTexture:r[GI_GUIDE] atIndex:2];
    [apply drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [apply endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status == MTLCommandBufferStatusError && !__atomic_exchange_n(&gpu_failed,1,__ATOMIC_RELAXED))
            fprintf(stderr,"raster GI disabled: %s\n",done.error.localizedDescription.UTF8String);
    }];
}

static NSArray *gi_proof_resources(GIFrame *f, id<MTLTexture> grid) {
    if (!proof_enabled) return @[];
    float elapsed = MF32(0x009885D8u)-proof_start;
    if (!*proof_times) return @[placeholder];
    char *end = NULL;
    float time = proof_radius ? elapsed : strtof(proof_times,&end);
    float player[3], speed;
    if (end == proof_times || !isfinite(time) || elapsed+.0001f<time || !diag_car_state(player,&speed))
        return @[placeholder];
    if (proof_radius && simd_distance_squared((simd_float3){player[0],player[1],player[2]},proof_position)
                        > proof_radius*proof_radius) return @[placeholder];
    GIProofHeader header = {.magic={'G','I','P','1'},.width=(uint32_t)grid.width,.height=(uint32_t)grid.height,
        .frame=(uint32_t)frame_serial,.player={player[0],player[1],player[2]},.time=elapsed};
    const NSUInteger length = grid.width*grid.height*sizeof(GIProofSample);
    id<MTLBuffer> capture = [mtl newBufferWithLength:length options:MTLResourceStorageModeShared];
    if (!capture) return @[placeholder];
    float requested = time;
    proof_times = (end && *end==',') ? end+1 : "";
    f->proof.x = 1;
    diag_shot_request(dev.frames+1);
    NSString *path = proof_radius ? [NSString stringWithFormat:@"%s/gi_pose.bin",diag_dir] :
        [NSString stringWithFormat:@"%s/gi_%06.2f.bin",diag_dir,requested];
    RTWorldHitLogger witness = proof_rect[2] && proof_rect[3] ? rt_world_hit_logger() : nil;
    void (^finish)(id<MTLCommandBuffer>) = ^(id<MTLCommandBuffer> done) {
        if (done.status != MTLCommandBufferStatusCompleted) return;
        FILE *file = fopen(path.fileSystemRepresentation,"wb");
        if (file) {
            fwrite(&header,sizeof header,1,file);
            fwrite(capture.contents,length,1,file);
            fclose(file);
        }
        if (!witness) return;
        const GIProofSample *samples = capture.contents;
        NSMutableSet *seen = [NSMutableSet new];
        unsigned y0 = MIN(proof_rect[1]/GI_DIVISOR,header.height);
        unsigned x0 = MIN(proof_rect[0]/GI_DIVISOR,header.width);
        unsigned y1 = MIN(((uint64_t)proof_rect[1]+proof_rect[3]+GI_DIVISOR-1)/GI_DIVISOR,header.height);
        unsigned x1 = MIN(((uint64_t)proof_rect[0]+proof_rect[2]+GI_DIVISOR-1)/GI_DIVISOR,header.width);
        for (unsigned y=y0; y<y1; ++y) for (unsigned x=x0; x<x1; ++x) {
            const GIProofSample *sample = &samples[y*header.width+x];
            if (!sample->caster.x || sample->luma.w <= 0 || sample->luma.z >= 40) continue;
            NSNumber *key = @(((uint64_t)sample->caster.x<<32) | sample->caster.y);
            if ([seen containsObject:key]) continue;
            [seen addObject:key];
            witness(header.frame,GI_DIVISOR*x,GI_DIVISOR*y,sample->luma.z,sample->caster.x-1,sample->caster.y);
        }
    };
    return @[capture,[finish copy]];
}

void rt_gi_post(uint32_t scene_texture, uint32_t platform) {
    if (!rt_scene_supported(mtl) || q_active || !rt_world_enabled() || !rt_vehicles_enabled() ||
        last_frame == frame_serial || __atomic_load_n(&gpu_failed,__ATOMIC_RELAXED)) return;
    BOOL racing = M32(0x00925E90u) == 6 && M32(0x008EF998u)==1;
    if (diag_on) {
        gi_diag_init();
        if (proof_enabled && racing && proof_start<0) proof_start = MF32(0x009885D8u);
    }
    Obj *source = obj(scene_texture);
    RenderTex *world = source ? gpu_tex(source) : NULL;
    id<MTLTexture> target = world ? world->tex : nil, depth = ad_rt.tex;
    if (!target || !depth || target.width != depth.width || target.height != depth.height ||
        (target.pixelFormat != MTLPixelFormatRGBA16Float && target.pixelFormat != MTLPixelFormatBGRA8Unorm)) return;

    id<MTLTexture> depth_ms = ad_rt.ms;
    id<MTLTexture> surface = render_gbuffer_for_scene(render_primary_world_attachment(),depth_ms ?: depth);
    GIPipelines *p = gi_pipelines(surface.sampleCount>1,target.pixelFormat==MTLPixelFormatRGBA16Float);
    if (!p || !racing || !daynight_bounce_live() ||
        (diag_on && postfx_look_variant("rtgioff"))) return;
    id<MTLAccelerationStructure> tlas = rt_world_tlas();
    NSArray *materials = rt_world_bounce_payload();
    id<MTLBuffer> world_atlas = rt_world_opacity_atlas();
    if (!tlas || !materials || !world_atlas) return;
    simd_float4x4 projection;
    memcpy(&projection,G+platform+0x80,sizeof projection);
    float det = simd_determinant(projection);
    if (!isfinite(det) || fabsf(det)<1e-6f) return;
    GIFrame f = {.inverse=simd_inverse(projection)};
    memcpy(&f.view,G+platform,sizeof f.view);
    simd_float4x4 view_t = simd_transpose(f.view);
    f.eye.xyz = -simd_mul(view_t,f.view.columns[3]).xyz;
    simd_float3 direction = view_t.columns[2].xyz;
    if (!simd_all(isfinite(f.eye.xyz))) return;
    if (!gi_textures(depth.width,depth.height)) return;
    f.previous = last_projection;
    f.control = (simd_uint4){(uint32_t)frame_serial,
        last_frame+1 == frame_serial && simd_distance_squared(f.eye.xyz,last_eye)<36.f &&
        simd_dot(direction,last_direction)>.90f,0,surface!=nil};
    float ambient[3];
    lighting_particle_scene(ambient,(float *)&f.sunlight,(float *)&f.sun);
    float light_length = simd_length(f.sun.xyz);
    if (!(light_length>.001f) || !isfinite(light_length)) return;
    f.sun.xyz /= light_length;
    float pos[3], speed;
    BOOL mute = diag_on && postfx_look_listed("rtginolamp") && diag_car_state(pos,&speed);
    if (diag_on) {
        const char *at = getenv("BOOT_DIAG_RT_GI_MUTE");
        float x,y,z;
        if (at && sscanf(at,"%f,%f,%f",&x,&y,&z)==3 && isfinite(x) && isfinite(y) && isfinite(z)) {
            pos[0]=x; pos[1]=y; pos[2]=z;
            mute = YES;
        }
    }
    simd_float3 player = mute ? (simd_float3){pos[0],pos[1],pos[2]} : f.eye.xyz;
    if (!gi_lamps(&f,player,mute)) return;
    if (!placeholder) placeholder = [mtl newBufferWithLength:64 options:MTLResourceStorageModeShared];
    if (!placeholder) return;
    if (omit_count && omit_scene != tlas) {
        NSData *indices = rt_world_caster_indices(omit_keys,omit_count);
        omit_indices = indices.length ? [mtl newBufferWithBytes:indices.bytes length:indices.length
                                                     options:MTLResourceStorageModeShared] : nil;
        if (indices.length && !omit_indices) return;
        omit_scene = tlas;
        diag_event("rt-gi omitted placements=%u geometries=%lu",omit_count,
                   (unsigned long)(indices.length/sizeof(simd_uint2)));
    }
    f.proof.y = (uint32_t)(omit_indices.length/sizeof(simd_uint2));

    end_pass();
    ensure_cmd();
    if (!rt_vehicles_prepare_shadows(cmd)) return;
    id<MTLAccelerationStructure> cars = rt_vehicles_tlas();
    id<MTLBuffer> transforms = rt_vehicles_raycost_instances();
    if (!cars || !transforms || !gi_filters(p,world_atlas,rt_vehicles_opacity_atlas() ?: placeholder)) return;
    msaa_resolve(world);
    msaa_resolve(&ad_rt);

    MTLComputePassDescriptor *trace = [MTLComputePassDescriptor computePassDescriptor];
    MTLComputePassDescriptor *filter = [MTLComputePassDescriptor computePassDescriptor];
    MTLRenderPassDescriptor *apply = [MTLRenderPassDescriptor renderPassDescriptor];
    apply.colorAttachments[0].texture = target;
    apply.colorAttachments[0].loadAction = MTLLoadActionLoad;
    apply.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (gpt_on) {
        gpt_compute(trace,"GI trace and history");
        gpt_compute(filter,"GI edge filter");
        gpt_render(apply,"GI composite");
    }
    const unsigned next = frame_serial&1;
    // Ordered encodes consume the previous frame before a later frame reuses its slot.
    NSArray *resources = @[p,tlas,cars,materials,transforms,p->atlases,p->tables,rt_world_blas(),rt_vehicles_blas(),
        lamps_buffer ?: placeholder,cells_buffer ?: placeholder,depth,surface ?: NSNull.null,
        surface.sampleCount>1 ? depth_ms : NSNull.null,history[next^1],guides[next^1],
        history[next],guides[next],filtered,trace,filter,apply,omit_indices ?: placeholder];
    if (proof_enabled) resources = [resources arrayByAddingObjectsFromArray:gi_proof_resources(&f,filtered)];
    rt_native_encode(cmd,gi_encode,&f,sizeof f,resources);
    last_frame = frame_serial;
    last_projection = projection;
    last_eye = f.eye.xyz;
    last_direction = direction;
    if (diag_on) {
        static int announced;
        if (!announced++) diag_event("rt-gi active grid=%lux%lu target=%lux%lu sidecar=%lu",
            (unsigned long)filtered.width,(unsigned long)filtered.height,(unsigned long)target.width,
            (unsigned long)target.height,(unsigned long)surface.sampleCount);
    }
}

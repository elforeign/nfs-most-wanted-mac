#include "game_select.h"
#include "render_gbuffer.h"
#include "render_internal.h"
#include "rt_native.h"
#include "old_kit.h"
#include "rt_osgate.h"
#include "rt_quality.h"
#include "rt_scene.h"
#include "rt_shadow_msl.h"
#include "rt_sun.h"
#include "rt_sun_msl.h"
#include "rt_vehicles.h"
#include "rt_world.h"

#include "daynight.h"
#include <simd/simd.h>
#if NFS_GAME == NFS_GAME_MW
#include "car_shadow.h"
#include "daynight_clock.h"
#include "hdrclip.h"
#include "particles_physical.h"
extern int daynight_bounce_live(void);
#endif

extern int postfx_look_variant(const char *);
extern int postfx_look_listed(const char *);
extern uint64_t diag_current_frame(void);

enum { SUN_MIN_STRIDE = 4, SUN_MAX_GRID_WIDTH = 480, SUN_MAX_GRID_HEIGHT = 270 };
typedef struct {
    simd_float4x4 inverse, previous;
    simd_float4 light, tune;
    simd_float4 direct, ambient, player, car_x, car_y;
    simd_uint4 size;
    simd_float4 eye; // w is the raster translation in pixels
    simd_uint4 samples;
#if NFS_GAME == NFS_GAME_MW
    uint32_t tiles[16*16];
    CarGround cars[CAR_SKY_LIMIT];
#endif
} SunParams;

typedef struct { simd_float3 direct, ambient; } SunLighting;

static id<MTLFunction> triangles[3], alphas[3], apply[3];
static id<MTLRenderPipelineState> trace_pipelines[3], foliage_pipeline;
static NSMutableDictionary<NSNumber *, id> *apply_pipelines;
static id<MTLBuffer> empty_atlas, bound_atlas[2];
static id<MTLIntersectionFunctionTable> filters[2];
static id<MTLTexture> masks[2], previous_depth, foliage_mask, vehicle_mask;
static id<MTLAccelerationStructure> previous_world;
static simd_float4x4 previous_vp;
static simd_float3 previous_light;
static unsigned history_index, previous_control, filter_mode;
static uint64_t ready_frame, active_frame, applied_frame, last_frame, retired_frame;
static uint32_t blank_map;
static int gpu_failed;
static int mw_reconstruction = NFS_GAME == NFS_GAME_MW;
static __weak id<MTLTexture> last_mask;     // the mask the last composite read, for the next forward pass (road_glint.h)
static float last_mask_info[4];

int rt_sun_requested(void) {
    static int requested = -1;
    int value = __atomic_load_n(&requested,__ATOMIC_ACQUIRE);
    if (value < 0) {
        const char *option = getenv("NFS_RT_SUN_SHADOWS");
        if (option && *option) value = !strcmp(option,"1") || !strcmp(option,"on");
        else value = (NFS_GAME == NFS_GAME_MW && rt_osgate_default()) || rt_quality_requested();
        __atomic_store_n(&requested,value,__ATOMIC_RELEASE);
    }
    return value;
}

int rt_sun_active(void) { return active_frame && active_frame == frame_serial; }
int rt_sun_ground_ready(void) { return mw_reconstruction && vehicle_mask && rt_sun_active(); }
int rt_sun_applied(void) { return applied_frame && applied_frame == frame_serial; }

static int sun_edges;

static void sun_make_shaders(unsigned mode) {
    NSError *error = nil;
    NSString *source = [NSString stringWithFormat:@"#define SUN_SURFACE_MODE %u\n#define SUN_MW %d\n#define SUN_EDGES %d\n#define SUN_GLASS_MASK %uu\n#define SUN_FOLIAGE_STATE %uu\n%s%s%s%s%s",
        mode,mw_reconstruction && !mode,sun_edges && !mode,(unsigned)RT_VEHICLES_GLASS_MASK,(unsigned)RT_OPACITY_FOLIAGE,
        rt_shadow_msl,RT_OPACITY_INTERSECTION_MSL,mode ? GBUFFER_READ_MSL : "",
        mode == 2 ? GBUFFER_SAMPLE_MSL : "",rt_sun_msl];
#if NFS_GAME == NFS_GAME_MW
    source = [NSString stringWithFormat:@"#define CAR_ROLL %d\n%@",car_shadow_roll,source];
#endif
    id<MTLLibrary> library = pipeline_library_source(source,"directional ray shadows",&error);
    triangles[mode] = [library newFunctionWithName:@"sun_triangle"];
    alphas[mode] = [library newFunctionWithName:@"world_cutout"];
    apply[mode] = [library newFunctionWithName:@"sun_apply"];
    id<MTLFunction> trace = [library newFunctionWithName:@"sun_trace"];
    if (triangles[mode] && trace && alphas[mode] && apply[mode]) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = triangles[mode];
        d.fragmentFunction = trace;
        d.fragmentLinkedFunctions = [MTLLinkedFunctions new];
        d.fragmentLinkedFunctions.functions = @[alphas[mode]];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
        if (mw_reconstruction && !mode) d.colorAttachments[1].pixelFormat = MTLPixelFormatRGBA8Unorm;
        trace_pipelines[mode] = [mtl newRenderPipelineStateWithDescriptor:d error:&error];
    }
    if ((mode || mw_reconstruction) && !foliage_pipeline && triangles[mode]) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = triangles[mode];
        d.fragmentFunction = [library newFunctionWithName:@"sun_foliage"];
        if (d.fragmentFunction) {
            d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
            foliage_pipeline = [mtl newRenderPipelineStateWithDescriptor:d error:nil];
        }
    }
    if (!trace_pipelines[mode])
        fprintf(stderr,"directional ray shadows mode %u unavailable: %s\n",mode,error.localizedDescription.UTF8String ?: "missing resource");
}

static id<MTLRenderPipelineState> sun_apply_pipeline(MTLPixelFormat format, NSUInteger samples, unsigned mode) {
    if (!apply_pipelines) apply_pipelines = [NSMutableDictionary new];
    NSNumber *key = @((format<<10)|(samples<<2)|mode);
    id cached = apply_pipelines[key];
    if (cached) return cached == NSNull.null ? nil : cached;
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = triangles[mode];
    d.fragmentFunction = apply[mode];
    d.rasterSampleCount = samples;
    MTLRenderPipelineColorAttachmentDescriptor *color = d.colorAttachments[0];
    color.pixelFormat = format;
    color.writeMask = MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue;
    color.blendingEnabled = YES;
    color.sourceRGBBlendFactor = MTLBlendFactorZero;
    color.destinationRGBBlendFactor = MTLBlendFactorSourceColor;
    NSError *error = nil;
#if NFS_GAME == NFS_GAME_MW
    id<MTLRenderPipelineState> pipeline = pipeline_build(d,"sun composite",&error);
#else
    id<MTLRenderPipelineState> pipeline = [mtl newRenderPipelineStateWithDescriptor:d error:&error];
#endif
    apply_pipelines[key] = pipeline ? (id)pipeline : NSNull.null;
    if (!pipeline) fprintf(stderr,"directional shadow composite: %s\n",error.localizedDescription.UTF8String);
    return pipeline;
}

void rt_sun_warm(void) {
    if (!rt_scene_supported(mtl) || !mtl.supportsRaytracingFromRender) return;
#if NFS_GAME == NFS_GAME_MW
    const char *baseline = getenv("NFS_TEST_RT_SUN_BASELINE");
    mw_reconstruction = !baseline || strcmp(baseline,"1");
    const char *old_edges = getenv("NFS_TEST_RT_SUN_OLD_EDGES");
    sun_edges = mw_reconstruction && (!old_edges || strcmp(old_edges,"1"));
#endif
    empty_atlas = [mtl newBufferWithLength:1 options:MTLResourceStorageModeShared];
    sun_make_shaders(0);
#if NFS_GAME == NFS_GAME_MW
    if (trace_pipelines[0]) {
        // The treatment reads a single-sample copy of the scene at every AA level.
        sun_apply_pipeline(MTLPixelFormatBGRA8Unorm,1,0);
        if (float_scene_on) sun_apply_pipeline(MTLPixelFormatRGBA16Float,1,0);
    }
#else
    sun_make_shaders(1);
    sun_make_shaders(2);
#endif
}

void rt_sun_reset(void) {
    ready_frame = active_frame = applied_frame = last_frame = retired_frame = 0;
    blank_map = 0;
    masks[0] = masks[1] = previous_depth = foliage_mask = vehicle_mask = nil;
    previous_world = nil;
    filters[0] = filters[1] = nil;
    bound_atlas[0] = bound_atlas[1] = nil;
}

static int sun_grid(NSUInteger width, NSUInteger height, unsigned stride) {
    width = (width+stride-1)/stride;
    height = (height+stride-1)/stride;
    if (masks[0] && masks[0].width == width && masks[0].height == height) return 1;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
        width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> first = [mtl newTextureWithDescriptor:d], second = [mtl newTextureWithDescriptor:d];
    if (!first || !second) return 0;
    if (mw_reconstruction) {
        d.pixelFormat = MTLPixelFormatRGBA8Unorm;
        vehicle_mask = [mtl newTextureWithDescriptor:d];
        if (!vehicle_mask) return 0;
        vehicle_mask.label = @"Current vehicle visibility and contact";
    }
    first.label = second.label = @"Directional shadow history";
    masks[0] = first;
    masks[1] = second;
    foliage_mask = nil;
    last_frame = 0;
    return 1;
}

static int sun_filter(unsigned i, id<MTLBuffer> atlas, unsigned mode) {
    atlas = atlas ?: empty_atlas;
    if (filters[i] && bound_atlas[i] == atlas) return 1;
    MTLIntersectionFunctionTableDescriptor *d = [MTLIntersectionFunctionTableDescriptor new];
    d.functionCount = 1;
    id<MTLRenderPipelineState> pipeline = trace_pipelines[mode];
    id<MTLFunctionHandle> handle = [pipeline functionHandleWithFunction:alphas[mode] stage:MTLRenderStageFragment];
    id<MTLIntersectionFunctionTable> table = [pipeline newIntersectionFunctionTableWithDescriptor:d stage:MTLRenderStageFragment];
    if (!table || !handle) return 0;
    [table setFunction:handle atIndex:0];
    [table setBuffer:atlas offset:0 atIndex:0];
    filters[i] = table;
    bound_atlas[i] = atlas;
    return 1;
}

static void sun_use(id<MTLRenderCommandEncoder> e, NSArray *children) {
    id<MTLResource> __unsafe_unretained resources[256];
    for (NSUInteger i = 0; i < children.count; i += 256) {
        NSUInteger count = MIN(256,children.count-i);
        [children getObjects:(id __unsafe_unretained *)resources range:NSMakeRange(i,count)];
        [e useResources:resources count:count usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
    }
}

static id<MTLRenderCommandEncoder> sun_pass(id<MTLTexture> target, MTLLoadAction load, const char *label, id<MTLTexture> vehicles) {
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = target;
    p.colorAttachments[0].loadAction = load;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (vehicles) {
        p.colorAttachments[1].texture = vehicles;
        p.colorAttachments[1].loadAction = MTLLoadActionDontCare;
        p.colorAttachments[1].storeAction = MTLStoreActionStore;
    }
    if (gpt_on) gpt_render(p,"%s",label);
    id<MTLRenderCommandEncoder> e = [cmd renderCommandEncoderWithDescriptor:p];
    if (gpt_on) gpt_name(e);
    return e;
}

static id<MTLTexture> sun_foliage_mask(id<MTLTexture> raw, unsigned foliage) {
    if (!foliage_pipeline) return raw;
    if (!foliage_mask) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:raw.pixelFormat
            width:raw.width height:raw.height mipmapped:NO];
        d.storageMode = MTLStorageModePrivate;
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        foliage_mask = [mtl newTextureWithDescriptor:d];
    }
    if (!foliage_mask) return raw;
    id<MTLRenderCommandEncoder> e = sun_pass(foliage_mask,MTLLoadActionDontCare,"ray sun foliage",nil);
    if (!e) return raw;
    [e setRenderPipelineState:foliage_pipeline];
    [e setFragmentBytes:&foliage length:sizeof foliage atIndex:0];
    [e setFragmentTexture:raw atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    return foliage_mask;
}

static void sun_bind_receiver(id<MTLRenderCommandEncoder> e, RenderTex *depth, id<MTLTexture> surface, id<MTLTexture> mask) {
    [e setFragmentTexture:depth->tex atIndex:0];
    [e setFragmentTexture:mask atIndex:1];
    if (surface) {
        [e setFragmentTexture:surface atIndex:2];
        if (depth->ms) [e setFragmentTexture:depth->ms atIndex:3];
    }
}

enum {
    SUN_OPEN=1, SUN_NO_HISTORY=2, SUN_STACK=4, SUN_WITNESS=8, SUN_PROXIES=16,
    SUN_LEGACY=32, SUN_CONTACT=64, SUN_WORLD=128, SUN_CARS=256, SUN_NO_BODY=512, SUN_NO_FOLIAGE=1024
};

static int sun_stack_control(void) {
    // Let early held visuals use the ordinary pipeline in the same diagnostic run.
    return diag_on && frame_serial >= 3000 && postfx_look_listed("rtsunstack");
}

typedef struct { uint64_t frame; unsigned stride; } SunWitness;
static void sun_witness_encode(id<MTLCommandBuffer> command, const void *bytes, size_t size, NSArray *resources) {
    SunWitness proof = *(const SunWitness *)bytes;
    id<MTLTexture> mask = resources[0];
    RTWorldHitLogger report = resources[1];
    // Screen locations in tenths of a percent, including distant pavement.
    static const unsigned points[][2] = {
        {250,640},{310,640},{250,800},{310,800},
        {345,496},{345,499},{834,530},{310,612}
    };
    enum { count = sizeof points/sizeof points[0], row_bytes = 256 };
    id<MTLBuffer> readback = [mtl newBufferWithLength:row_bytes*count options:MTLResourceStorageModeShared];
    if (!readback) return;
    id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
    for (unsigned i=0; i<count; ++i) {
        MTLOrigin pixel = MTLOriginMake(mask.width*points[i][0]/1000,mask.height*points[i][1]/1000,0);
        [blit copyFromTexture:mask sourceSlice:0 sourceLevel:0 sourceOrigin:pixel
            sourceSize:MTLSizeMake(1,1,1) toBuffer:readback destinationOffset:row_bytes*i
            destinationBytesPerRow:row_bytes destinationBytesPerImage:row_bytes];
    }
    [blit endEncoding];
    [command addCompletedHandler:^(id<MTLCommandBuffer> finished) {
        if (finished.status != MTLCommandBufferStatusCompleted) return;
        for (unsigned i=0; i<count; ++i) {
            unsigned x=(unsigned)(mask.width*points[i][0]/1000)*proof.stride+proof.stride/2;
            unsigned y=(unsigned)(mask.height*points[i][1]/1000)*proof.stride+proof.stride/2;
            const _Float16 *v = (const _Float16 *)((const uint8_t *)readback.contents+row_bytes*i);
            if (v[0]>0.f) report(proof.frame,x,y,v[0],(unsigned)v[1]|((unsigned)v[2]<<8),(unsigned)v[3]);
            else diag_event("ray_sun_hit: frame=%llu pixel=%u,%u clear",(unsigned long long)proof.frame,x,y);
        }
    }];
}

#if NFS_GAME == NFS_GAME_MW
// Bin the live bounds in 10 m squares around the player. An empty road
// costs one mask lookup, regardless of the number of vehicles in view.
static void sun_contact_cars(SunParams *k) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *value = getenv("NFS_DUSK_GROUND");
        enabled = !(value && (!strcmp(value,"off") || !strcmp(value,"0")));
    }
    int sky = enabled && !(diag_on && postfx_look_variant("duskold")) && daynight_bounce_live();
    float low = fminf(1.f,fmaxf(0.f,(.68f-fabsf(k->light.z))/.40f));
    // A car blocks about half of the sky light at its bumper at every hour; the shader weights that with the ambient
    // share, so direct sun hides it. The strips step aside for it near the player. `contactlow`: only at low sun.
    if (sky) k->ambient.w = diag_on && postfx_look_variant("contactlow") ? low*low*(3.f-2.f*low) : 1.f;
    if (!car_shadow_roll && !k->ambient.w) return;
    const CarGround *cars;
    unsigned count = car_shadow_nearby(&cars);
    if (car_shadow_roll) {
        for (unsigned i=0; i<count; ++i)
            if (cars[i].center.w>1.f) k->samples.z |= 1u<<i;
    }
    if (!k->samples.z && !k->ambient.w) return;
    for (unsigned i=0; i<count; ++i) {
        CarGround c = cars[i];
        simd_float2 p = (c.center.xy-k->player.xy)*.1f+8.f;
        float radius = .1f*(c.x.w+c.y.w+2.f);
        k->cars[i] = c;
        for (int y=MAX(0,(int)(p.y-radius)); y<16 && y<=p.y+radius; ++y)
            for (int x=MAX(0,(int)(p.x-radius)); x<16 && x<=p.x+radius; ++x)
                k->tiles[y*16+x] |= 1u<<i;
    }
}
#endif

static int sun_post(RenderTex *scene, RenderTex *depth, id<MTLTexture> surface, uint32_t platform,
                    simd_float3 light, float strength, const SunLighting *lighting, int stage_raster) {
    unsigned mode = !surface ? 0 : surface.sampleCount > 1 ? 2 : 1;
    id<MTLAccelerationStructure> world = rt_world_tlas();
    if (!trace_pipelines[mode] || !empty_atlas || !world || !scene || !depth || !platform || q_active ||
        last_frame == frame_serial || __atomic_load_n(&gpu_failed,__ATOMIC_RELAXED)) return 0;
    id<MTLTexture> target = scene->ms ?: scene->tex, z = depth->tex;
    if (!target || !z || z.width != target.width || z.height != target.height) return 0;
    id<MTLRenderPipelineState> composite = sun_apply_pipeline(target.pixelFormat,target.sampleCount,mode);
    // Increase the stride above the grid's ray budget.
    unsigned grid_scale = mw_reconstruction ? 2 : 1;
    unsigned max_width = SUN_MAX_GRID_WIDTH*grid_scale, max_height = SUN_MAX_GRID_HEIGHT*grid_scale;
    unsigned stride = MAX(SUN_MIN_STRIDE/grid_scale,MAX((z.width+max_width-1)/max_width,
                                                       (z.height+max_height-1)/max_height));
    if (!composite || !sun_grid(z.width,z.height,stride)) return 0;
    simd_float4x4 vp;
    memcpy(&vp,G+platform+0x80,sizeof vp);
    float determinant = simd_determinant(vp);
    if (!isfinite(determinant) || fabsf(determinant) < 1e-6f) return 0;
    float magnitude = simd_length(light);
    if (!isfinite(magnitude) || magnitude < .001f) return 0;
    light /= magnitude;

    end_pass();
    ensure_cmd();
    if (filter_mode != mode) {
        filter_mode = mode;
        filters[0] = filters[1] = nil;
        last_frame = 0;
    }
    if (!rt_vehicles_prepare_shadows(cmd) || !sun_filter(0,rt_world_opacity_atlas(),mode) ||
        !sun_filter(1,rt_vehicles_opacity_atlas(),mode)) return 0;
    ready_frame = frame_serial+1;
    if (stage_raster) return 0;
    msaa_resolve(depth);

    unsigned control = 0;
    if (diag_on) {
        if (postfx_look_variant("rtsunopen") || postfx_look_variant("rtsunnoonopen")) control |= SUN_OPEN;
        if (postfx_look_variant("rtsunraw") || postfx_look_listed("rtsunraw")) control |= SUN_NO_HISTORY;
        if (sun_stack_control()) control |= SUN_STACK;
        if (postfx_look_variant("rtsunhit")) control |= SUN_WITNESS;
        if (postfx_look_variant("rtsunpan") || postfx_look_variant("rtsunnoonpan")) control |= SUN_PROXIES;
        if (postfx_look_variant("rtsunlegacy")) control |= SUN_LEGACY;
        if (postfx_look_variant("rtsuncontact")) control |= SUN_CONTACT;
        if (postfx_look_variant("rtsunworld")) control |= SUN_WORLD;
#if NFS_GAME == NFS_GAME_MW
        if (postfx_look_variant("carblobnorays")) control |= SUN_WORLD;
#endif
        if (postfx_look_variant("rtsuncars")) control |= SUN_CARS;
        if (postfx_look_variant("rtsunnobody")) control |= SUN_NO_BODY;
        if (postfx_look_variant("rtsunleafraw") || postfx_look_listed("rtsunleafbase")) control |= SUN_NO_FOLIAGE;
    }
    int history = last_frame && last_frame+1 == frame_serial && previous_world == world && previous_depth == z &&
        simd_dot(light,previous_light) > .999f && previous_control == control && !(control&SUN_NO_HISTORY);
    unsigned layers = control&SUN_OPEN ? 0 : control&SUN_WORLD ? 1 : control&SUN_CARS ? 2 : 3;
    layers |= (!rt_world_has_cutouts()?4:0) | (!rt_vehicles_has_cutouts()?8:0) | (control&SUN_NO_BODY?16:0);
    int split_light = lighting && !(control&SUN_LEGACY);
    if (control&SUN_CONTACT) strength = 0;
    SunParams k = {.inverse=simd_inverse(vp), .previous=previous_vp,
        .light=(simd_float4){light.x,light.y,light.z,strength},
        .tune=(simd_float4){split_light?.12f:.38f,frame_serial&15,history?.78f:0,control&SUN_WITNESS ? 1.f : control&SUN_NO_FOLIAGE ? -1.f : 0.f},
        .size=(simd_uint4){(unsigned)z.width,(unsigned)z.height,stride,control&SUN_PROXIES ? 0xff : RT_WORLD_DIRECTIONAL_MASK}};
    int edges = sun_edges && !mode && !(diag_on && postfx_look_variant("rtsunoldedges"));
    if (edges) {
        k.samples.y=1;
        // Invert once at double precision. Subtract the eye before rounding
        // the inverse columns, so the GPU divides only eye-relative vectors.
        simd_double4x4 m;
        for (int i=0;i<4;i++) m.columns[i]=__builtin_convertvector(vp.columns[i],simd_double4);
        m=simd_inverse(m);
        simd_double4 eye=m.columns[2];
        if (fabs(eye.w)>1e-10) {
            eye/=eye.w;
            eye.w=0;
            for (int i=0;i<4;i++)
                k.inverse.columns[i]=__builtin_convertvector(m.columns[i]-eye*m.columns[i].w,simd_float4);
            k.eye=__builtin_convertvector(eye,simd_float4);
        }
        // The main view wrote auto depth with the back buffer bound.
        // Match render.m's pos_fixup on that target, before the treatment copy.
        RenderTex *raster = depth==&ad_rt ? &bb_rt : scene;
        k.eye.w = raster->ms && raster->resolve_pass ? 0.f : .5f;
        k.samples.x=depth->ms.sampleCount;
    }
#if NFS_GAME == NFS_GAME_MW
    if (!mode && mw_reconstruction && (layers&2)) {
        CarGround car = car_shadow_player();
        k.player = car.center;
        k.car_x = car.x;
        k.car_y = car.y;
    }
#endif
    if (split_light) {
        simd_float3 direct = control&SUN_CONTACT ? (simd_float3){0} : lighting->direct;
        k.direct = (simd_float4){direct.x,direct.y,direct.z,1};
        k.ambient = (simd_float4){lighting->ambient.x,lighting->ambient.y,lighting->ambient.z,0};
    }
    unsigned next = history_index^1;
#if NFS_GAME == NFS_GAME_MW
    if (k.player.w && split_light) sun_contact_cars(&k);
#endif
    NSArray *world_children = rt_world_blas(), *vehicles_children = rt_vehicles_blas();
    id<MTLAccelerationStructure> vehicles = rt_vehicles_tlas();
    // The intersection table refers to atlas storage indirectly. Keep each
    // generation alive through execution, including on the recorded renderer.
    NSArray *resources = @[world,vehicles,world_children,vehicles_children,filters[0],filters[1],bound_atlas[0],bound_atlas[1]];
    id world_residency = nil;
#if NFS_GAME == NFS_GAME_PRIVATE
    if (layers&1) {
        if (@available(macOS 15.0, *)) {
            world_residency = rt_world_sun_residency();
            if (world_residency) {
                [(id)cmd useResidencySet:world_residency];
                resources = [resources arrayByAddingObject:world_residency];
                if (diag_on && world != previous_world)
                    diag_event("ray_sun: frame=%llu world_residency=1",(unsigned long long)frame_serial);
            }
        }
    }
#endif
    id<MTLRenderCommandEncoder> e = sun_pass(masks[next],MTLLoadActionDontCare,"ray sun trace",mode ? nil : vehicle_mask);
    if (!e) return 0;
    [e setRenderPipelineState:trace_pipelines[mode]];
    [e setFragmentBytes:&k length:sizeof k atIndex:0];
    [e setFragmentBytes:&layers length:sizeof layers atIndex:14];
    sun_bind_receiver(e,depth,surface,masks[history_index]);
    [e setFragmentAccelerationStructure:world atBufferIndex:10];
    [e setFragmentAccelerationStructure:vehicles atBufferIndex:11];
    [e setFragmentIntersectionFunctionTable:filters[0] atBufferIndex:12];
    [e setFragmentIntersectionFunctionTable:filters[1] atBufferIndex:13];
    if ((layers&1) && !world_residency) sun_use(e,world_children);
    if (layers&2) sun_use(e,vehicles_children);
    id<MTLResource> __unsafe_unretained atlases[] = {bound_atlas[0],bound_atlas[1]};
    [e useResources:atlases count:2 usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        (void)resources.count;
        if (completed.status == MTLCommandBufferStatusError && !__atomic_exchange_n(&gpu_failed,1,__ATOMIC_RELAXED))
            fprintf(stderr,"directional ray shadows disabled: %s\n",completed.error.localizedDescription.UTF8String);
    }];

    if (control&SUN_WITNESS) {
        SunWitness proof = {.frame=frame_serial,.stride=stride};
        rt_native_encode(cmd,sun_witness_encode,&proof,sizeof proof,@[masks[next],rt_world_hit_logger()]);
        last_frame = 0;
        return 0;
    }
    id<MTLTexture> mask = masks[next];
    unsigned foliage = (mode || mw_reconstruction) && (layers&5u)==1u && !(control&SUN_NO_FOLIAGE);
    if (foliage || (edges && (layers&2u)))
        mask = sun_foliage_mask(mask,foliage | (edges ? 0u : 2u));
    e = sun_pass(target,MTLLoadActionLoad,"ray sun composite",nil);
    if (!e) return 0;
    [e setRenderPipelineState:composite];
    [e setFragmentBytes:&k length:sizeof k atIndex:0];
    sun_bind_receiver(e,depth,surface,mask);
    if (k.samples.x) [e setFragmentTexture:depth->ms atIndex:3];
    if (!mode && vehicle_mask) [e setFragmentTexture:vehicle_mask atIndex:4];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    scene->stale = scene->ms != nil;
    if (!(control&SUN_STACK)) applied_frame = frame_serial;
    last_frame = frame_serial;
    history_index = next;
    last_mask = mask;
    memcpy(last_mask_info,(float[4]){z.width,z.height,stride,strength},sizeof last_mask_info);
    previous_depth = z;
    previous_world = world;
    previous_vp = vp;
    previous_light = light;
    previous_control = control;
    if (diag_on && (frame_serial%120==0 || diag_shot_due(diag_current_frame()+1)))
        diag_event("ray_sun: frame=%llu grid=%lux%lu light=%.6f,%.6f,%.6f strength=%.4f history=%d control=%u layers=%u",
            (unsigned long long)frame_serial,masks[next].width,masks[next].height,light.x,light.y,light.z,strength,history,control,layers);
    return 1;
}

#if NFS_GAME == NFS_GAME_MW

id<MTLTexture> rt_sun_vehicle_mask(void) {
    return rt_sun_applied() ? vehicle_mask : nil;
}

// The forward draw samples previous visibility only while the ray path owns the frame.
id<MTLTexture> rt_sun_last_mask(float size_stride_strength[4]) {
    if (!rt_sun_active() || applied_frame+1 != frame_serial) return nil;
    memcpy(size_stride_strength,last_mask_info,sizeof last_mask_info);
    return last_mask;
}

int rt_sun_mw_retire(void) {
    if (!rt_sun_requested() || !ready_frame || ready_frame != frame_serial || !rt_world_tlas() || q_active ||
        M32(0x00925E90u)!=6 || M32(0x008EF998u)!=1 || !M32(0x00901828u) || !M32(0x00982AF0u) ||
        !M8(0x008F9B5Cu) || __atomic_load_n(&gpu_failed,__ATOMIC_RELAXED) ||
        sun_stack_control() || (diag_on && probe_shadows_raster()) ||
        (diag_on && (postfx_look_variant("rtsunraster") || postfx_look_variant("rtsunnoonmap")))) return 0;
    // The receiver shaders continue to sample the existing directional texture.
    // Initialise it to fully lit on entry; the raster producer is idle thereafter.
    uint32_t handle = M32(0x00982CF8u);
    if (!handle) return 0;
    if (blank_map != handle || retired_frame+1 != frame_serial) {
        Obj *object = obj(handle);
        RenderTex *map = object ? gpu_tex(object) : NULL;
        if (!map || !is_depth_pf(map->tex.pixelFormat)) return 0;
        end_pass();
        ensure_cmd();
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
        p.depthAttachment.texture = map->tex;
        p.depthAttachment.loadAction = MTLLoadActionClear;
        p.depthAttachment.storeAction = MTLStoreActionStore;
        p.depthAttachment.clearDepth = 1;
        id<MTLRenderCommandEncoder> e = [cmd renderCommandEncoderWithDescriptor:p];
        if (!e) return 0;
        [e endEncoding];
    }
    blank_map = handle;
    active_frame = retired_frame = frame_serial;
    if (car_shadow_enabled) car_shadow_prepare_sun();
    return 1;
}

void rt_sun_mw_post(uint32_t scene, uint32_t platform) {
    if (!rt_sun_requested() || M32(0x00925E90u)!=6 || M32(0x008EF998u)!=1 || (diag_on && probe_shadows_raster())) return;
    Obj *source = obj(scene);
    uint32_t tod = M32(0x009B392Cu);
    if (!source || !tod) return;
    float direction[3];
    SunLighting lighting;
    const SunLighting *terms = NULL;
    if (mw_reconstruction) {
        float ambient[3], direct[3];
        lighting_particle_scene(ambient,direct,direction);
        lighting = (SunLighting){
            .direct={direct[0],direct[1],direct[2]},
            .ambient={ambient[0],ambient[1],ambient[2]}
        };
        // Match the baked vertex prelight multiplier in the forward world effects.
        lighting.ambient *= .27f;
        terms = &lighting;
    } else {
        memcpy(direction,G+tod+0x180,sizeof direction);
    }
    float strength = fminf(.72f,fmaxf(0,MF32(0x008FAE64u)));
    if (daynight_bounce_live()) {
                                                                                               
        float lamps = daynight_lamp_level();
        float weight = fminf(1.f, fabsf(direction[2])/DAYNIGHT_SUN_HEIGHT);
        // Cloud (tod+160, 0..1) scatters the sun: a quarter of the shadow is left under full overcast. Night as before.
        float cloud = fminf(1.f, fmaxf(0, MF32(tod+0x160)))*(1.f-lamps);
        strength = (lamps < 1.f ? .90f : strength)*(1.f-.75f*cloud)*weight*(1.f-.66f*lamps);
    }
    int stack = sun_stack_control();
    sun_post(gpu_tex(source),&ad_rt,nil,platform,(simd_float3){direction[0],direction[1],direction[2]},
             strength,terms,!rt_sun_active() && !stack);
}
#else
extern int carbon_shadow_light(float position[4], float direct[4], float ambient[3]);
extern float carbon_daynight_night(void);

int rt_sun_carbon_post(RenderTex *world, RenderTex *camera_depth, uint32_t platform) {
    if (!rt_sun_requested() || M32(0x00A99BBCu)!=6 || M32(0x00A9FF64u)!=1 ||
        (diag_on && postfx_look_variant("rtsunraster"))) return 0;
    if (!world || !camera_depth) return 0;
    float direction[4], direct[4], ambient[3];
    if (!carbon_shadow_light(direction,direct,ambient)) return 0;
    id<MTLTexture> surface = render_gbuffer_for_scene(world->ms ?: world->tex,camera_depth->ms ?: camera_depth->tex);
    if (!surface) return 0;
    SunLighting lighting = {
        .direct={direct[0],direct[1],direct[2]},
        .ambient={ambient[0],ambient[1],ambient[2]}
    };
    float strength = .68f*(1.f-.66f*carbon_daynight_night());
    return sun_post(world,camera_depth,surface,platform,
        (simd_float3){direction[0],direction[1],direction[2]},strength,&lighting,0);
}
#endif

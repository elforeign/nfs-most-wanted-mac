#include "render_internal.h"
#include "old_kit.h"
#include "rt_osgate.h"
#include "rt_scene.h"
#include "rt_shadow.h"
#include "rt_shadow_msl.h"
#include "rt_vehicles.h"
#include "rt_world.h"

extern int postfx_look_variant(const char *);
extern int postfx_look_listed(const char *);

int rt_shadow_requested(void) {
    static dispatch_once_t once;
    static int requested;
    dispatch_once(&once, ^{
        const char *option = getenv("NFS_RT_SHADOWS");
        if (option ? strcmp(option,"1") && strcmp(option,"on") : !rt_osgate_default()) return;
        // World archives can open before D3D9 creates its device.
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        requested = rt_scene_supported(device) && device.supportsRaytracingFromRender;
    });
    return requested;
}

int rt_shadow_supported(void) {
    return rt_shadow_requested() && rt_scene_supported(mtl) && mtl.supportsRaytracingFromRender;
}

static id<MTLBuffer> empty_atlas;
static uint64_t attempted_frame;
static int ready, gpu_failed;

// Every world BLAS is reached through the TLAS, so each must be resident for a ray pass. Listing them per encoder
// (useResources, thousands of placements) stalls the GPU before each encoder; a residency set made once per world
// generation and attached once per command buffer covers every ray pass of the frame (measured: the beam pair's
// 0.8 ms stall went to 0.01 ms). Systems without residency sets keep the per-encoder list.
static id world_set;                    // id<MTLResidencySet> covering world_set_children
static NSArray *world_set_children;
static __weak id<MTLCommandBuffer> world_set_cmd;

static id world_residency(NSArray<id<MTLAccelerationStructure>> *children) {
    if (!children.count) return nil;
    if (children == world_set_children) return world_set;
    world_set = nil;
    world_set_children = children;
    world_set = rt_world_make_residency(mtl,children);
    return world_set;
}

static id<MTLFunction> shadow_filter(void) {
    static dispatch_once_t once;
    static id<MTLFunction> function;
    dispatch_once(&once, ^{
        NSError *error = nil;
        id<MTLLibrary> library = pipeline_library_source(@(RT_OPACITY_INTERSECTION_MSL),"ray shadow alpha",&error);
        function = [library newFunctionWithName:@"world_cutout"];
        if (!function) fprintf(stderr,"ray shadow alpha: %s\n",error.localizedDescription.UTF8String);
    });
    return function;
}

int rt_shadow_link(MTLRenderPipelineDescriptor *pipeline) {
    id<MTLFunction> function = shadow_filter();
    if (!function) return 0;
    pipeline.fragmentLinkedFunctions = [MTLLinkedFunctions new];
    pipeline.fragmentLinkedFunctions.functions = @[function];
    return 1;
}

int rt_shadow_prepare(void) {
    if (!rt_shadow_supported() || __atomic_load_n(&gpu_failed,__ATOMIC_RELAXED) ||
        (diag_on && postfx_look_variant("rtshadowoff"))) return 0;
    if (attempted_frame == frame_serial) return ready;
    attempted_frame = frame_serial;
    ready = 0;
    if (!rt_world_tlas() || !rt_vehicles_enabled() || q_active) return 0;
    if (!empty_atlas)
        empty_atlas = [mtl newBufferWithLength:1 options:MTLResourceStorageModeShared];
    if (!empty_atlas || !shadow_filter()) return 0;
    end_encoder(); // Building the TLAS does not observe the queued swapchain clear.
    ensure_cmd();
    ready = rt_vehicles_prepare_shadows(cmd);
    if (ready) {
        // The streamed world can publish a new generation while this frame
        // is recorded or in flight. Hold the indirect resources through GPU use.
        id residency = world_residency(rt_world_blas());
        if (residency) {
            if (@available(macOS 15.0, *)) [(id)cmd useResidencySet:residency];
            world_set_cmd = cmd;
        }
        NSArray *resources = @[rt_world_tlas(),rt_world_blas(),rt_world_opacity_atlas(),
                               rt_vehicles_tlas(),rt_vehicles_blas(),rt_vehicles_opacity_atlas() ?: empty_atlas,
                               residency ?: empty_atlas];
        [cmd addCompletedHandler:^(id<MTLCommandBuffer> completed) {
            (void)resources.count;
            if (completed.status == MTLCommandBufferStatusError &&
                !__atomic_exchange_n(&gpu_failed,1,__ATOMIC_RELAXED))
                fprintf(stderr,"ray shadows: using raster visibility after GPU error: %s\n",
                        completed.error.localizedDescription.UTF8String);
        }];
    }
    return ready;
}

static void use_blas(id<MTLRenderCommandEncoder> encoder, NSArray<id<MTLAccelerationStructure>> *blas) {
    // Bound the stack size independently of the number of placements.
    id<MTLResource> __unsafe_unretained resources[256];
    for (NSUInteger i = 0; i < blas.count; i += 256) {
        NSUInteger count = MIN(256,blas.count-i);
        [blas getObjects:(id __unsafe_unretained *)resources range:NSMakeRange(i,count)];
        [encoder useResources:resources count:count usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
    }
}

void rt_shadow_world_resources(id<MTLRenderCommandEncoder> encoder) {
    NSArray *children = rt_world_blas();
    int changed = children != world_set_children;
    id set = world_residency(children);
    if (set) {
        if (changed || world_set_cmd != cmd) {
            if (@available(macOS 15.0, *)) [(id)cmd useResidencySet:set];
            world_set_cmd = cmd;
        }
    } else use_blas(encoder, children);
}

@interface RTShadowTables : NSObject {
@public
    id<MTLBuffer> atlas[2];
    id<MTLIntersectionFunctionTable> table[2];
}
@end
@implementation RTShadowTables
@end

uint32_t rt_shadow_layers(void) {
    uint32_t layers = 3;
    if (diag_on) {
        if (postfx_look_variant("rtshadowopen")) layers = 0;
        if (postfx_look_variant("rtshadownocar") || postfx_look_variant("rtlampnocar") ||
            postfx_look_variant("carblobnorays")) layers = 1;
        if (postfx_look_variant("rtshadownowall") || postfx_look_variant("rtlampnowall")) layers = 2;
    }
    if (!rt_world_has_cutouts()) layers |= 4;
    if (!rt_vehicles_has_cutouts()) layers |= 8;
    if ((layers&2) && rt_vehicles_has_moving_props() &&
        !(diag_on && (postfx_look_variant("rtlamporig") || postfx_look_listed("rtlamporigall"))))
        layers |= 16;
    return layers;
}

int rt_shadow_bind(id<MTLRenderCommandEncoder> encoder, id<MTLRenderPipelineState> pipeline) {
    static NSMapTable *cache;
    if (!cache) cache = [NSMapTable strongToStrongObjectsMapTable];
    RTShadowTables *tables = [cache objectForKey:pipeline];
    uint32_t layers = rt_shadow_layers();
    id<MTLBuffer> world_atlas = (layers&4) ? empty_atlas : rt_world_opacity_atlas();
    id<MTLBuffer> vehicle_atlas = (layers&8) ? empty_atlas : rt_vehicles_opacity_atlas();
    if (!tables || tables->atlas[0] != world_atlas || tables->atlas[1] != vehicle_atlas) {
        tables = [RTShadowTables new];
        tables->atlas[0] = world_atlas;
        tables->atlas[1] = vehicle_atlas;
        MTLIntersectionFunctionTableDescriptor *descriptor = [MTLIntersectionFunctionTableDescriptor new];
        descriptor.functionCount = 1;
        id<MTLFunctionHandle> handle = [pipeline functionHandleWithFunction:shadow_filter() stage:MTLRenderStageFragment];
        if (!handle) return 0;
        for (unsigned i=0; i<2; ++i) {
            tables->table[i] = [pipeline newIntersectionFunctionTableWithDescriptor:descriptor stage:MTLRenderStageFragment];
            if (!tables->table[i]) return 0;
            [tables->table[i] setFunction:handle atIndex:0];
            [tables->table[i] setBuffer:tables->atlas[i] offset:0 atIndex:0];
        }
        [cache setObject:tables forKey:pipeline];
    }
    // A command buffer retains neither a bound function table nor the atlas inside it, and a grown atlas replaces
    // the cached tables while the previous frame can still be running.
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> completed) { (void)completed; (void)tables; }];
    [encoder setFragmentIntersectionFunctionTable:tables->table[0] atBufferIndex:12];
    [encoder setFragmentIntersectionFunctionTable:tables->table[1] atBufferIndex:13];
    [encoder setFragmentAccelerationStructure:rt_world_tlas() atBufferIndex:10];
    [encoder setFragmentAccelerationStructure:rt_vehicles_tlas() atBufferIndex:11];
    [encoder setFragmentBytes:&layers length:sizeof layers atIndex:14];
    id<MTLResource> __unsafe_unretained atlases[] = {world_atlas,vehicle_atlas};
    [encoder useResources:atlases count:2 usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
    id<MTLCommandBuffer> covered = world_set_cmd;
    if ((layers&1) && !(covered == cmd && world_set && world_set_children == rt_world_blas()))
        use_blas(encoder,rt_world_blas());
    if (layers&2)
        use_blas(encoder,rt_vehicles_blas());
    return 1;
}

enum { BEAM_MAP_WIDTH = 512, BEAM_MAP_HEIGHT = 384 };
static id<MTLTexture> beam_depth[2];
static id<MTLRenderPipelineState> beam_pipeline;
static id<MTLDepthStencilState> beam_write;

id<MTLTexture> rt_shadow_beam_map(unsigned light) { return beam_depth[light]; }

void rt_shadow_beam_prewarm(void) {
    static int attempted;
    if (!attempted && rt_shadow_supported()) {
        attempted = 1;
        NSString *source = [NSString stringWithFormat:@"%s%s",rt_shadow_msl,rt_shadow_beam_msl];
        NSError *error = nil;
        id<MTLLibrary> library = pipeline_library_source(source,"ray beam depth",&error);
        MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
        p.vertexFunction = [library newFunctionWithName:@"vs_beam"];
        p.fragmentFunction = [library newFunctionWithName:@"fs_beam_depth"];
        p.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        if (p.fragmentFunction && rt_shadow_link(p)) beam_pipeline = pipeline_build(p,"ray beam depth",&error);
        if (!beam_pipeline) {
            fprintf(stderr,"ray beam depth: %s\n",error.localizedDescription.UTF8String ?: "no pipeline");
            return;
        }
        MTLDepthStencilDescriptor *write = [MTLDepthStencilDescriptor new];
        write.depthCompareFunction = MTLCompareFunctionAlways;
        write.depthWriteEnabled = YES;
        beam_write = [mtl newDepthStencilStateWithDescriptor:write];
    }
}

int rt_shadow_beams(const HLGpuLamp lamps[2]) {
    if (!rt_shadow_prepare()) return 0;
    rt_shadow_beam_prewarm();
    if (!beam_pipeline || !beam_write) return 0;
    for (unsigned i=0; i<2; ++i) {
        if (!beam_depth[i]) {
            // The beam spans 90 degrees horizontally and 30 vertically. A lamp .65 m above the road sees the
            // lane beyond 20 m inside 2 degrees: rows set how far one texel reaches along it.
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                       width:BEAM_MAP_WIDTH height:BEAM_MAP_HEIGHT mipmapped:NO];
            d.storageMode = MTLStorageModePrivate;
            d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            beam_depth[i] = [mtl newTextureWithDescriptor:d];
        }
        if (!beam_depth[i]) return 0;
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
        p.depthAttachment.texture = beam_depth[i];
        p.depthAttachment.loadAction = MTLLoadActionClear;
        p.depthAttachment.clearDepth = 1;
        p.depthAttachment.storeAction = MTLStoreActionStore;
        if (gpt_on) gpt_render(p,"ray beam depth %s",i ? "right" : "left");
        id<MTLRenderCommandEncoder> e = [cmd renderCommandEncoderWithDescriptor:p];
        if (!e) return 0;
        if (gpt_on) gpt_name(e);
        [e setRenderPipelineState:beam_pipeline];
        [e setDepthStencilState:beam_write];
        [e setFragmentBytes:&lamps[i] length:4*4*sizeof(float) atIndex:0];
        int bound = rt_shadow_bind(e,beam_pipeline);
        if (bound) [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        if (!bound) return 0;
    }
    return 1;
}

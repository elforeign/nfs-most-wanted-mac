// Diagnostic diffuse transport workload. The result is read only by diagnostics.
#include "render_internal.h"
#include "render_gbuffer.h"
#include "daynight.h"
#include "particles_physical.h"
#include "pipeline_cache.h"
#include "report_position.h"
#include "rt_bounce.h"
#include "rt_bounce_msl.h"
#include "rt_native.h"
#include "rt_raycost.h"
#include "rt_scene.h"
#include "rt_shadow_msl.h"
#include "rt_vehicles.h"
#include "rt_world.h"
#include <math.h>
#include <simd/simd.h>

extern int daynight_bounce_live(void);

enum {
    RAY_WIDTH = 1920, RAY_HEIGHT = 1080, RAY_PIXELS = RAY_WIDTH*RAY_HEIGHT,
    TILE = 8, COUNT_GROUPS = 135, COUNT_THREADS = 128,
};
_Static_assert(RAY_PIXELS % (COUNT_GROUPS*COUNT_THREADS) == 0, "ray count grid");

static const char raycost_msl[] = RT_BOUNCE_MATERIAL_MSL
"struct RaycostParams { float4x4 inverse, view; float4 light; uint4 grid; };\n"
"struct CarInstance { packed_float3 x,y,z,position; uint fields[5]; };\n"
"struct CarPrimitive { WorldOpacity opacity; uint normal,albedo; };\n"
"static uint raycost_hash(uint x) { x^=x>>16; x*=0x7feb352du; x^=x>>15; x*=0x846ca68bu; return x^(x>>16); }\n"
"static float3 raycost_cosine(float3 n,uint seed) {\n"
" float u=float(raycost_hash(seed)>>8)*0x1p-24f;\n"
" float v=float(raycost_hash(seed^0x9e3779b9u)>>8)*0x1p-24f;\n"
" float3 tangent=normalize(cross(abs(n.z)<.999f?float3(0,0,1):float3(0,1,0),n));\n"
" float c; float s=sincos(6.28318531f*v,c);\n"
" return sqrt(u)*(c*tangent+s*cross(n,tangent))+sqrt(1.f-u)*n;\n"
"}\n"
"static ray raycost_ray(float3 p,float3 d,float distance) {\n"
" ray r; r.origin=p; r.direction=d; r.min_distance=.012f; r.max_distance=distance; return r;\n"
"}\n"
"static float3 raycost_depth_normal(depth2d<float,access::read> z,uint2 p,float d,float3 origin,\n"
"                                   constant RaycostParams &k) {\n"
" uint2 size=uint2(z.get_width(),z.get_height());\n"
" uint2 lo=max(p,1u)-1u,hi=min(p+1u,size-1u);\n"
" float left=z.read(uint2(lo.x,p.y)), right=z.read(uint2(hi.x,p.y));\n"
" float up=z.read(uint2(p.x,lo.y)), down=z.read(uint2(p.x,hi.y));\n"
" bool l=hi.x==p.x || (lo.x!=p.x && abs(left-d)<abs(right-d));\n"
" bool u=hi.y==p.y || (lo.y!=p.y && abs(up-d)<abs(down-d));\n"
" float2 step=2.f/float2(size);\n"
" float4 x=k.inverse*float4(l?-step.x:step.x,0,(l?left:right)-d,0);\n"
" float4 y=k.inverse*float4(0,u?step.y:-step.y,(u?up:down)-d,0);\n"
" float3 n=cross(x.xyz-x.w*origin,y.xyz-y.w*origin);\n"
" return dot(n,n)>1e-20f?normalize(n):float3(0,0,1);\n"
"}\n"
"kernel void raycost_trace(device uint2 *out [[buffer(0)]],constant RaycostParams &k [[buffer(1)]],\n"
" const device BounceInstance *instances [[buffer(2)]],const device BounceGeometry *geometry [[buffer(3)]],\n"
" const device uint *normals [[buffer(4)]],const device CarInstance *car_instances [[buffer(5)]],\n"
" RT_SHADOW_BINDINGS,depth2d<float,access::read> depth [[texture(0)]],\n"
"#if RAYCOST_MS\n"
" texture2d_ms<uint,access::read> gb [[texture(1)]],depth2d_ms<float,access::read> samples [[texture(2)]],\n"
"#else\n"
" texture2d<uint,access::read> gb [[texture(1)]],\n"
"#endif\n"
" uint2 pixel [[thread_position_in_grid]]) {\n"
" uint2 size=uint2(depth.get_width(),depth.get_height());\n"
" uint2 p=min(uint2((float2(pixel)+.5f)*float2(size)/float2(k.grid.xy)),size-1u);\n"
" float2 clip=(float2(p)+.5f)/float2(size)*float2(2,-2)+float2(-1,1);\n"
" float d=depth.read(p);\n"
" bool sky=d>=1.f;\n"
" float4 near=k.inverse*float4(clip,0,1),h=near+k.inverse[2]*(sky?0.f:d);\n"
" float3 origin=h.xyz/h.w, n=float3(0,0,1);\n"
" if(!sky) {\n"
"#if RAYCOST_MS\n"
"  uint2 record=gb_depth_sample(gb,samples,p,d);\n"
"#else\n"
"  uint2 record=gb.read(p).xy;\n"
"#endif\n"
"  n=gb_class(record)?normalize((transpose(k.view)*float4(gb_normal(record),0)).xyz):\n"
"                     raycost_depth_normal(depth,p,d,origin,k);\n"
"  if(dot(n,near.xyz-near.w*origin)<0.f)n=-n;\n"
" }\n"
" // Sky has no surface. Its ray starts on the near plane in the upper hemisphere.\n"
" uint id=pixel.y*k.grid.x+pixel.x;\n"
" ray r=raycost_ray(origin+.03f*n,raycost_cosine(n,id),100.f);\n"
" intersector<triangle_data,instancing> q; q.assume_geometry_type(geometry_type::triangle);\n"
" uint source=0,albedo=0,packed=uint(sky)<<31; float distance=r.max_distance; float3 normal=0;\n"
" if(shadow_layers&1u) {\n"
"  auto hit=q.intersect(r,shadow_world,k.grid.z,shadow_world_alpha);\n"
"  if(hit.type!=intersection_type::none) {\n"
"   source=1; distance=hit.distance;\n"
"   const device BounceInstance &i=instances[hit.instance_id];\n"
"   BounceGeometry g=geometry[i.geometry.x+hit.geometry_id];\n"
"   albedo=g.albedo; normal=bounce_normal(i,normals[g.normal+hit.primitive_id]);\n"
"   r.max_distance=distance;\n"
"  }\n"
" }\n"
" auto car=q.intersect(r,shadow_cars,k.grid.w,shadow_cars_alpha);\n"
" if(car.type!=intersection_type::none) {\n"
"  source=2; distance=car.distance;\n"
"  const device CarPrimitive &material=*(const device CarPrimitive *)car.primitive_data;\n"
"  const device CarInstance &i=car_instances[car.instance_id];\n"
"  albedo=material.albedo; normal=bounce_transform_normal(i.x,i.y,i.z,material.normal);\n"
" }\n"
" if(source) {\n"
"  if(!all(isfinite(normal)))normal=-r.direction;\n"
"  float3 light=k.light.xyz;\n"
"  float side=dot(normal,light)>=0.f?1.f:-1.f;\n"
"  ray shadow=raycost_ray(r.origin+distance*r.direction+.03f*side*normal,light,200.f);\n"
"  bool blocked=((shadow_layers&1u) && rt_shadow_hit(shadow,shadow_world,shadow_world_alpha,k.grid.z)) ||\n"
"               rt_shadow_hit(shadow,shadow_cars,shadow_cars_alpha,k.grid.w);\n"
"  uint3 bits=uint3(round(saturate(normal*.5f+.5f)*1023.f));\n"
"  packed|=bits.x|(bits.y<<10)|(bits.z<<20)|(uint(!blocked)<<30);\n"
" }\n"
" out[id]=uint2(albedo|(source<<30),packed);\n"
"}\n"
"kernel void raycost_count(const device uint2 *results [[buffer(0)]],device uint4 *counts [[buffer(1)]],\n"
" constant uint2 &size [[buffer(2)]],uint id [[thread_position_in_grid]],\n"
" uint lane [[thread_index_in_simdgroup]],uint width [[threads_per_simdgroup]]) {\n"
" uint4 total=0;\n"
" for(uint p=id;p<size.x;p+=size.y) {\n"
"  uint2 result=results[p]; uint source=result.x>>30;\n"
"  total+=uint4(source==1u,source==2u,(result.y>>30)&1u,result.y>>31);\n"
" }\n"
" total=uint4(simd_sum(total.x),simd_sum(total.y),simd_sum(total.z),simd_sum(total.w));\n"
" if(lane==0)counts[id/width]=total;\n"
"}\n";

typedef struct {
    simd_float4x4 inverse, view;
    simd_float4 light;
    simd_uint4 grid;
} RaycostParams;

@interface RaycostPipeline : NSObject {
@public
    id<MTLComputePipelineState> trace, count;
    id<MTLFunction> cutout;
    NSArray<id<MTLBuffer>> *atlases;
    NSArray<id<MTLIntersectionFunctionTable>> *filters;
}
@end
@implementation RaycostPipeline
@end

static id<MTLBuffer> results, empty_atlas;
static unsigned gpu_failed;

static RaycostPipeline *raycost_pipeline(BOOL msaa) {
    static RaycostPipeline *pipelines[2];
    static BOOL tried[2];
    if (tried[msaa]) return pipelines[msaa];
    tried[msaa] = YES;
    NSString *source = [NSString stringWithFormat:@"#define GB_COMPACT %d\n#define RAYCOST_MS %d\n%s%s%s%s%s",
        render_gbuffer_compact,msaa,rt_shadow_msl,RT_OPACITY_INTERSECTION_MSL,GBUFFER_READ_MSL,
        GBUFFER_SAMPLE_MSL,raycost_msl];
    NSError *error = nil;
    id<MTLLibrary> library = pipeline_library_source(source,"ray cost probe",&error);
    RaycostPipeline *p = [RaycostPipeline new];
    p->cutout = [library newFunctionWithName:@"world_cutout"];
    id<MTLFunction> trace = [library newFunctionWithName:@"raycost_trace"];
    id<MTLFunction> count = [library newFunctionWithName:@"raycost_count"];
    if (trace && count && p->cutout) {
        MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
        d.label = @"Ray cost trace";
        d.computeFunction = trace;
        d.linkedFunctions = [MTLLinkedFunctions new];
        d.linkedFunctions.functions = @[p->cutout];
        p->trace = [mtl newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&error];
        if (p->trace) p->count = [mtl newComputePipelineStateWithFunction:count error:&error];
    }
    if (p->trace && p->count && COUNT_THREADS % p->count.threadExecutionWidth == 0)
        return pipelines[msaa] = p;
    fprintf(stderr,"ray cost pipeline: %s\n",error.localizedDescription.UTF8String ?: "missing Metal pipeline");
    return nil;
}

static BOOL raycost_filters(RaycostPipeline *p, id<MTLBuffer> world, id<MTLBuffer> cars) {
    if (p->filters && p->atlases[0] == world && p->atlases[1] == cars) return YES;
    id<MTLIntersectionFunctionTable> w = rt_scene_probe_filters(p->trace,p->cutout,world);
    id<MTLIntersectionFunctionTable> c = cars == world ? w : rt_scene_probe_filters(p->trace,p->cutout,cars);
    if (!w || !c) return NO;
    p->filters = @[w,c];
    p->atlases = @[world,cars];
    return YES;
}

static void raycost_residency(id<MTLComputeCommandEncoder> e, NSArray *children) {
    id<MTLResource> __unsafe_unretained batch[256];
    for (NSUInteger i=0; i<children.count; i+=256) {
        NSUInteger count = MIN(children.count-i,256);
        [children getObjects:(id __unsafe_unretained *)batch range:NSMakeRange(i,count)];
        [e useResources:batch count:count usage:MTLResourceUsageRead];
    }
}

typedef struct {
    RaycostParams params;
    uint64_t frame;
    NSUInteger counter_index;
    double tick_ns;
    float sim, position[3];
    uint32_t layers;
    BOOL msaa, sample;
} RaycostFrame;

enum {
    TRACE_STATE, COUNT_STATE, RESULTS, DEPTH, SURFACE, DEPTH_MS, MATERIALS, CAR_INSTANCES,
    WORLD, CARS, FILTERS, ATLASES, WORLD_CHILDREN, CAR_CHILDREN, COUNTERS
};

static void raycost_encode(id<MTLCommandBuffer> cb, const void *bytes, size_t size, NSArray *r) {
    if (size != sizeof(RaycostFrame)) abort();
    const RaycostFrame *f = bytes;
    MTLComputePassDescriptor *pass = [MTLComputePassDescriptor computePassDescriptor];
    id<MTLCounterSampleBuffer> counters = r.count > COUNTERS ? r[COUNTERS] : nil;
    if (counters) {
        pass.sampleBufferAttachments[0].sampleBuffer = counters;
        pass.sampleBufferAttachments[0].startOfEncoderSampleIndex = f->counter_index;
        pass.sampleBufferAttachments[0].endOfEncoderSampleIndex = f->counter_index+1;
    }
    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoderWithDescriptor:pass];
    e.label = @"Ray cost trace";
    [e setComputePipelineState:r[TRACE_STATE]];
    [e setBuffer:r[RESULTS] offset:0 atIndex:0];
    [e setBytes:&f->params length:sizeof f->params atIndex:1];
    NSArray *materials = r[MATERIALS], *tables = r[FILTERS], *atlases = r[ATLASES];
    for (unsigned i=0; i<3; ++i) [e setBuffer:materials[i] offset:0 atIndex:2+i];
    [e setBuffer:r[CAR_INSTANCES] offset:0 atIndex:5];
    [e setAccelerationStructure:r[WORLD] atBufferIndex:10];
    [e setAccelerationStructure:r[CARS] atBufferIndex:11];
    [e setIntersectionFunctionTable:tables[0] atBufferIndex:12];
    [e setIntersectionFunctionTable:tables[1] atBufferIndex:13];
    [e setBytes:&f->layers length:sizeof f->layers atIndex:14];
    [e useResource:atlases[0] usage:MTLResourceUsageRead];
    [e useResource:atlases[1] usage:MTLResourceUsageRead];
    raycost_residency(e,r[WORLD_CHILDREN]);
    raycost_residency(e,r[CAR_CHILDREN]);
    [e setTexture:r[DEPTH] atIndex:0];
    [e setTexture:r[SURFACE] atIndex:1];
    if (f->msaa) [e setTexture:r[DEPTH_MS] atIndex:2];
    [e dispatchThreadgroups:MTLSizeMake(RAY_WIDTH/TILE,RAY_HEIGHT/TILE,1)
        threadsPerThreadgroup:MTLSizeMake(TILE,TILE,1)];
    [e endEncoding];

    if (!f->sample || !counters) return;
    id<MTLComputePipelineState> count = r[COUNT_STATE];
    NSUInteger rows = COUNT_GROUPS*COUNT_THREADS/count.threadExecutionWidth;
    id<MTLBuffer> readback = [mtl newBufferWithLength:rows*sizeof(simd_uint4) options:MTLResourceStorageModeShared];
    if (!readback) return;
    id<MTLComputeCommandEncoder> reduction = [cb computeCommandEncoder];
    reduction.label = @"Ray cost hit counts";
    [reduction setComputePipelineState:count];
    [reduction setBuffer:r[RESULTS] offset:0 atIndex:0];
    [reduction setBuffer:readback offset:0 atIndex:1];
    const simd_uint2 dims = {RAY_PIXELS,COUNT_GROUPS*COUNT_THREADS};
    [reduction setBytes:&dims length:sizeof dims atIndex:2];
    [reduction dispatchThreadgroups:MTLSizeMake(COUNT_GROUPS,1,1)
        threadsPerThreadgroup:MTLSizeMake(COUNT_THREADS,1,1)];
    [reduction endEncoding];

    RaycostFrame snapshot = *f;
    [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        if (completed.status != MTLCommandBufferStatusCompleted) {
            if (!__atomic_exchange_n(&gpu_failed,1,__ATOMIC_RELAXED))
                fprintf(stderr,"ray cost GPU error: %s\n",completed.error.localizedDescription.UTF8String);
            return;
        }
        NSData *samples = [counters resolveCounterRange:NSMakeRange(snapshot.counter_index,2)];
        const MTLCounterResultTimestamp *t = samples.bytes;
        if (samples.length != 2*sizeof *t || !t[0].timestamp || t[1].timestamp <= t[0].timestamp ||
            t[0].timestamp == MTLCounterErrorValue || t[1].timestamp == MTLCounterErrorValue) return;
        double ns = (t[1].timestamp-t[0].timestamp)*snapshot.tick_ns;
        const simd_uint4 *row = readback.contents;
        simd_uint4 total = {0};
        for (NSUInteger i=0; i<rows; ++i) total += row[i];
        unsigned hits = total.x+total.y, rays = RAY_PIXELS+hits;
        diag_event("rt-raycost frame=%llu sim=%.3f scene=%s pos=%.2f,%.2f,%.2f primary=%u shadow=%u "
                   "world=%u cars=%u lit=%u sky=%u ns=%.0f ns_per_ray=%.4f hit_rate=%.5f",
            (unsigned long long)snapshot.frame,snapshot.sim,snapshot.layers&1 ? "full" : "cars",
            snapshot.position[0],snapshot.position[1],snapshot.position[2],RAY_PIXELS,hits,
            total.x,total.y,total.z,total.w,ns,ns/rays,(double)hits/RAY_PIXELS);
    }];
}

void rt_raycost_post(uint32_t platform, int mode) {
    static uint64_t last_frame = UINT64_MAX;
    static BOOL announced;
    if (!gpt_on || !rt_scene_supported(mtl) || q_active || M32(0x00925E90u) != 6 ||
        M32(0x008EF998u) != 1 || !daynight_bounce_live() ||
        last_frame == frame_serial || __atomic_load_n(&gpu_failed,__ATOMIC_RELAXED)) return;
    BOOL full = mode == RAYCOST_SCENE;
    id<MTLAccelerationStructure> world = full ? rt_world_tlas() : nil;
    NSArray *materials = full ? rt_world_bounce_payload() : nil;
    id<MTLTexture> depth = ad_rt.tex, ms = ad_rt.ms;
    id<MTLTexture> surface = render_gbuffer_for_scene(render_primary_world_attachment(),ms ?: depth);
    if ((full && (!world || !materials)) || !depth || !surface) {
        if (frame_serial%120 == 0)
            diag_event("rt-raycost waiting frame=%llu world=%d materials=%d depth=%d surface=%d",
                (unsigned long long)frame_serial,world!=nil,materials!=nil,depth!=nil,surface!=nil);
        return;
    }
    simd_float4x4 vp;
    memcpy(&vp,G+platform+0x80,sizeof vp);
    float determinant = simd_determinant(vp);
    if (!isfinite(determinant) || fabsf(determinant)<1e-6f) return;
    RaycostFrame f = {.frame=frame_serial,.layers=full?3:2,.msaa=surface.sampleCount>1};
    f.params.inverse = simd_inverse(vp);
    memcpy(&f.params.view,G+platform,sizeof f.params.view);
    float ambient[3], sun[3], light[3];
    lighting_particle_scene(ambient,sun,light);
    memcpy(&f.params.light,light,sizeof light);
    f.params.grid = (simd_uint4){RAY_WIDTH,RAY_HEIGHT,RT_WORLD_DIRECTIONAL_MASK,full?0xff:0x7f};
    f.sample = frame_serial%24 == 0;
    if (f.sample) {
        float speed;
        f.sample = diag_car_state(f.position,&speed);
        f.sim = MF32(0x009885D8u);
    }
    end_pass();
    ensure_cmd();
    if (!rt_vehicles_prepare_shadows(cmd)) return;
    id<MTLAccelerationStructure> cars = rt_vehicles_tlas();
    id<MTLBuffer> transforms = rt_vehicles_raycost_instances();
    if (!cars || !transforms) return;
    if (!empty_atlas) empty_atlas = [mtl newBufferWithLength:1 options:MTLResourceStorageModeShared];
    id<MTLBuffer> car_atlas = rt_vehicles_opacity_atlas() ?: empty_atlas;
    if (!car_atlas) return;
    RaycostPipeline *p = raycost_pipeline(f.msaa);
    if (!p || !raycost_filters(p,full ? rt_world_opacity_atlas() : car_atlas,car_atlas)) return;
    if (!results) results = [mtl newBufferWithLength:RAY_PIXELS*sizeof(simd_uint2) options:MTLResourceStorageModePrivate];
    if (!results) return;
    msaa_resolve(&ad_rt);
    if (!announced) {
        announced = YES;
        diag_event("rt-raycost begin grid=%ux%u depth=%lux%lu samples=%lu sun=%.5f,%.5f,%.5f scene=%s",
            RAY_WIDTH,RAY_HEIGHT,(unsigned long)depth.width,(unsigned long)depth.height,
            (unsigned long)surface.sampleCount,light[0],light[1],light[2],full?"full":"cars");
    }
    NSArray *resources = @[p->trace,p->count,results,depth,surface,ms ?: depth,
        materials ?: @[transforms,transforms,transforms],transforms,world ?: cars,cars,
        p->filters,p->atlases,full ? rt_world_blas() : @[],rt_vehicles_blas()];
    MTLComputePassDescriptor *pass = [MTLComputePassDescriptor computePassDescriptor];
    f.tick_ns = gpt_compute(pass,"ray cost trace");
    MTLComputePassSampleBufferAttachmentDescriptor *attachment = pass.sampleBufferAttachments[0];
    if (attachment.sampleBuffer) {
        f.counter_index = attachment.startOfEncoderSampleIndex;
        resources = [resources arrayByAddingObject:attachment.sampleBuffer];
    }
    rt_native_encode(cmd,raycost_encode,&f,sizeof f,resources);
    last_frame = frame_serial;
}

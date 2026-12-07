// Opt-in ray-traced wet-road reflection: NFS_RT_ROAD_REFLECTIONS=on (or nocars: the vehicle scene is left out
// of the reflection rays, the broken control), Off by default.
//
// Wet roads (worldreflect) sample the planar road reflection (view 4, x360.m) with texldp at the main view's screen
// position, so any texture laid out in main-view screen coordinates can stand in for it while the road shader keeps
// its own wetness, ripple offsets and Fresnel. At the main view's scenery stuffing (view 4 and its level-3 blur are
// drawn by then), on a screen-space grid: pass 1 traces a primary ray per texel into the opaque static world
// and vehicle scenes; pass 2 takes the surface normal from the neighbouring hit distances (the side that agrees
// best), and on up-facing world hits traces the reflection ray; per-quad derivative normals gave visible 2x2 steps.
// Radiance proxy: the planar image read where view 4's camera sees the ray's hit point, so the colour is the planar
// capture's own but the position comes from the ray. Pass 3 is a 3x3 distance- and normal-weighted filter. The
// planar pass keeps running. Ineligible texels and points the planar camera cannot see keep the planar texel.
#include "game_select.h"
#include "render_internal.h"
#include "rt_native.h"
#include "rt_road.h"
#include "rt_quality.h"
#include "rt_scene.h"
#include "rt_shadow.h"
#include "rt_vehicles.h"
#include "rt_world.h"
#include "pipeline_cache.h"
#include <simd/simd.h>
#include <stdio.h>

typedef struct {
    simd_float4x4 inverse, mirror;
    simd_uint4 size;                   // grid width, height, layers (1 world, 2 vehicles), world instance mask
} RoadParams;

static const char road_msl[] =
"#include <metal_stdlib>\n#include <metal_raytracing>\n"
"using namespace metal; using namespace metal::raytracing;\n"
"struct RoadParams { float4x4 inverse, mirror; uint4 size; };\n"
"struct RoadOut { float4 colour [[color(0)]]; uint2 id [[color(1)]]; };\n"
"vertex float4 road_triangle(uint v [[vertex_id]]) {\n"
" return float4(float2((v<<1)&2,v&2)*float2(2,-2)+float2(-1,1),0,1);\n"
"}\n"
"static uint road_oct(float3 n) {\n"
" float2 e=n.xy/(abs(n.x)+abs(n.y)+abs(n.z));\n"
" if(n.z<0)e=(1.f-abs(e.yx))*select(float2(1),float2(-1),e<0.f);\n"
" uint2 b=uint2(round((e*.5f+.5f)*255.f)); return b.x|(b.y<<8);\n"
"}\n"
"static float3 road_unoct(uint b) {\n"
" float2 e=float2(b&255u,(b>>8)&255u)*(2.f/255.f)-1.f; float3 n=float3(e,1.f-abs(e.x)-abs(e.y));\n"
" if(n.z<0)n.xy=(1.f-abs(n.yx))*select(float2(1),float2(-1),n.xy<0.f); return normalize(n);\n"
"}\n"
// Nearest opaque hit: x distance, y id (0 none, 1+world instance, 0x80000000|vehicle instance).
"static float2 road_nearest(ray r,instance_acceleration_structure world,instance_acceleration_structure cars,uint layers,uint mask) {\n"
" intersector<instancing> q; q.assume_geometry_type(geometry_type::triangle); q.force_opacity(forced_opacity::opaque);\n"
" uint id=0;\n"
" if(layers&1u){auto h=q.intersect(r,world,mask); if(h.type!=intersection_type::none){r.max_distance=h.distance;id=1u+h.instance_id;}}\n"
" if(layers&2u){auto h=q.intersect(r,cars,0xffu); if(h.type!=intersection_type::none){r.max_distance=h.distance;id=0x80000000u|h.instance_id;}}\n"
" return float2(r.max_distance,as_type<float>(id));\n"
"}\n"
"static float3 road_point(float2 cell,float t,constant RoadParams &k,thread float3 &d) {\n"
" float2 clip=(cell+.5f)/float2(k.size.xy)*float2(2,-2)+float2(-1,1);\n"
" float4 a=k.inverse*float4(clip,0,1), b=k.inverse*float4(clip,.5f,1);\n"
" float3 o=a.xyz/a.w; d=normalize(b.xyz/b.w-o); return o+d*t;\n"
"}\n"
"struct RoadPrimary { float t [[color(0)]]; uint id [[color(1)]]; };\n"
"fragment RoadPrimary road_primary(float4 v [[position]],constant RoadParams &k [[buffer(0)]],\n"
" instance_acceleration_structure world [[buffer(10)]],instance_acceleration_structure cars [[buffer(11)]]) {\n"
" float3 d; float3 o=road_point(floor(v.xy),0.f,k,d);\n"
" ray r; r.origin=o; r.direction=d; r.min_distance=.05f; r.max_distance=400.f;\n"
" float2 hit=road_nearest(r,world,cars,3u,k.size.w);\n"
" return {hit.x,as_type<uint>(hit.y)};\n"
"}\n"
"fragment RoadOut road_trace(float4 v [[position]],constant RoadParams &k [[buffer(0)]],\n"
" instance_acceleration_structure world [[buffer(10)]],instance_acceleration_structure cars [[buffer(11)]],\n"
" texture2d<float> planar [[texture(0)]],texture2d<float,access::read> depth [[texture(1)]],\n"
" texture2d<uint,access::read> primary [[texture(2)]]) {\n"
" constexpr sampler s(filter::linear,address::clamp_to_edge);\n"
" uint2 px=uint2(v.xy), last=k.size.xy-1; float2 uv=v.xy/float2(k.size.xy);\n"
" float t=depth.read(px).x; uint pid=primary.read(px).x;\n"
" float4 fallback=planar.sample(s,uv);\n"
" RoadOut out={float4(fallback.rgb,t),uint2(0,(pid&0x7fffu)|((pid>>16)&0x8000u)|(road_oct(float3(0,0,1))<<16))};\n"
" if(!pid || (pid&0x80000000u) || t>300.f)return out;\n"
// Normal from the neighbours on the side whose distance agrees best (keeps silhouettes out).
" uint2 l=uint2(max(px.x,1u)-1,px.y), r=uint2(min(px.x+1,last.x),px.y), u=uint2(px.x,max(px.y,1u)-1), w=uint2(px.x,min(px.y+1,last.y));\n"
" float tl=depth.read(l).x,tr=depth.read(r).x,tu=depth.read(u).x,tw=depth.read(w).x;\n"
" bool left=abs(tl-t)<abs(tr-t), up=abs(tu-t)<abs(tw-t);\n"
" float3 d,dx,dy; float3 p=road_point(float2(px),t,k,d);\n"
" float3 X=road_point(float2(left?l:r),left?tl:tr,k,dx)-p, Y=road_point(float2(up?u:w),up?tu:tw,k,dy)-p;\n"
" float3 n=cross(left?-X:X,up?-Y:Y); float n2=dot(n,n);\n"
" n=n2>1e-12f?n*rsqrt(n2):float3(0,0,1); if(dot(n,d)>0.f)n=-n;\n"
" out.id.y=(out.id.y&0xffffu)|(road_oct(n)<<16);\n"
" if(n.z<.8f)return out;\n"
" ray m; m.origin=p+n*.03f; m.direction=reflect(d,n); m.min_distance=.02f; m.max_distance=250.f;\n"
" float2 hit=road_nearest(m,world,cars,k.size.z,k.size.w);\n"
" uint hid=as_type<uint>(hit.y);\n"
" float3 h=m.origin+m.direction*(hid?hit.x:600.f);\n"
" float4 c=k.mirror*float4(h,1);\n"
" out.id.x=hid?hid:0x40000000u;\n"
" if(c.w<=0.f)return out;\n"
" float2 at=c.xy/c.w*float2(.5f,-.5f)+.5f;\n"
" if(any(at<0.f)||any(at>1.f))return out;\n"
" out.colour.rgb=planar.sample(s,at).rgb;\n"
" return out;\n"
"}\n"
"fragment float4 road_filter(float4 v [[position]],texture2d<float,access::read> traced [[texture(0)]],\n"
" texture2d<uint,access::read> ids [[texture(1)]],texture2d<float> planar [[texture(2)]]) {\n"
" constexpr sampler s(filter::linear,address::clamp_to_edge);\n"
" uint2 px=uint2(v.xy), limit=uint2(traced.get_width(),traced.get_height())-1;\n"
" float4 c=traced.read(px); uint2 id=ids.read(px).xy;\n"
" float alpha=planar.sample(s,(v.xy)/float2(limit+1)).a;\n"
" if(!id.x)return float4(c.rgb,alpha);\n"
" float3 n=road_unoct(id.y>>16); float3 sum=0; float total=0;\n"
" for(int y=-1;y<=1;++y) for(int x=-1;x<=1;++x) {\n"
"   uint2 q=uint2(clamp(int2(px)+int2(x,y),int2(0),int2(limit)));\n"
"   uint2 qi=ids.read(q).xy; if(!qi.x)continue;\n"
"   float4 tc=traced.read(q);\n"
"   float w=(x==0?2.f:1.f)*(y==0?2.f:1.f)*saturate(1.f-abs(tc.a-c.a)/(.04f*c.a+.05f))\n"
"     *saturate((dot(n,road_unoct(qi.y>>16))-.9f)*10.f);\n"
"   sum+=tc.rgb*w; total+=w;\n"
" }\n"
" return float4(total>1e-4f?sum/total:c.rgb,alpha);\n"
"}\n";

static id<MTLLibrary> library;
static id<MTLRenderPipelineState> primary_pipeline, trace_pipeline, filter_pipeline;
static MTLPixelFormat filter_pipeline_format;
static id<MTLTexture> distances, primary_ids, traced, ids, filtered[2];
static unsigned filtered_index;
static uint64_t active_frame;
static uint32_t active_guest;
static int gpu_failed, dumps;

int rt_road_requested(void) {
    static int requested = -1;
    if (requested < 0) {
        const char *e = getenv("NFS_RT_ROAD_REFLECTIONS");
        if (!e) requested = rt_quality_requested();
        else if (!strcmp(e,"nocars")) requested = 2;
        else requested = !strcmp(e,"1") || !strcmp(e,"on");
    }
    return requested;
}

static id<MTLRenderPipelineState> road_pipeline(id<MTLLibrary> library, const char *fragment,
                                                MTLPixelFormat first, MTLPixelFormat second) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"road_triangle"];
    d.fragmentFunction = [library newFunctionWithName:@(fragment)];
    d.colorAttachments[0].pixelFormat = first;
    if (second) d.colorAttachments[1].pixelFormat = second;
    NSError *error = nil;
    id<MTLRenderPipelineState> p = d.fragmentFunction ? [mtl newRenderPipelineStateWithDescriptor:d error:&error] : nil;
    if (!p) fprintf(stderr,"ray road reflection %s unavailable: %s\n",fragment,error.localizedDescription.UTF8String ?: "missing");
    return p;
}

static id<MTLTexture> road_texture(MTLPixelFormat format, NSUInteger w, NSUInteger h, const char *label) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> t = [mtl newTextureWithDescriptor:d];
    t.label = @(label);
    return t;
}

static void road_grid(unsigned *width, unsigned *height, int quality) {
    // Bound the two ray passes and the filter in the quality bundle. Keep the
    // planar capture at its native size and preserve the trace grid's aspect ratio.
    enum { MAX_WIDTH = 1280, MAX_HEIGHT = 720 };
    if (!quality || (*width <= MAX_WIDTH && *height <= MAX_HEIGHT)) return;
    uint64_t w = *width, h = *height;
    if (w * MAX_HEIGHT >= h * MAX_WIDTH) {
        *width = MAX_WIDTH;
        *height = (unsigned)(h * MAX_WIDTH / w);
        if (!*height) *height = 1;
    } else {
        *height = MAX_HEIGHT;
        *width = (unsigned)(w * MAX_HEIGHT / h);
        if (!*width) *width = 1;
    }
}

static int road_targets(id<MTLTexture> planar) {
    unsigned w = (unsigned)planar.width, h = (unsigned)planar.height;
    road_grid(&w, &h, rt_quality_requested());
    if (traced && traced.width == w && traced.height == h && filtered[0].pixelFormat == planar.pixelFormat) return 1;
    NSError *error = nil;
    if (!library) {
        library = pipeline_library_source(@(road_msl),"ray road reflection",&error);
        if (!library) { fprintf(stderr,"ray road reflection: %s\n",error.localizedDescription.UTF8String); gpu_failed = 1; return 0; }
        primary_pipeline = road_pipeline(library,"road_primary",MTLPixelFormatR32Float,MTLPixelFormatR32Uint);
        trace_pipeline = road_pipeline(library,"road_trace",MTLPixelFormatRGBA16Float,MTLPixelFormatRG32Uint);
    }
    if (!filter_pipeline || filter_pipeline_format != planar.pixelFormat) {
        filter_pipeline = road_pipeline(library,"road_filter",planar.pixelFormat,MTLPixelFormatInvalid);
        filter_pipeline_format = planar.pixelFormat;
    }
    if (!primary_pipeline || !trace_pipeline || !filter_pipeline) { gpu_failed = 1; return 0; }
    distances = road_texture(MTLPixelFormatR32Float,w,h,"Ray road primary distance");
    primary_ids = road_texture(MTLPixelFormatR32Uint,w,h,"Ray road primary ID");
    traced = road_texture(MTLPixelFormatRGBA16Float,w,h,"Ray road reflection trace");
    ids = road_texture(MTLPixelFormatRG32Uint,w,h,"Ray road reflection hit ID");
    filtered[0] = road_texture(planar.pixelFormat,w,h,"Ray road reflection");
    filtered[1] = road_texture(planar.pixelFormat,w,h,"Ray road reflection");
    if (diag_on)
        diag_event("ray_road: targets %lux%lu planar format %lu attachments %llu bytes",(unsigned long)w,(unsigned long)h,
                   (unsigned long)planar.pixelFormat,(unsigned long long)(distances.allocatedSize+primary_ids.allocatedSize+traced.allocatedSize+ids.allocatedSize+
                   filtered[0].allocatedSize+filtered[1].allocatedSize));
    return distances && primary_ids && traced && ids && filtered[0] && filtered[1];
}

static id<MTLRenderCommandEncoder> road_pass(id<MTLTexture> first, id<MTLTexture> second, const char *label) {
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = first;
    p.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (second) {
        p.colorAttachments[1].texture = second;
        p.colorAttachments[1].loadAction = MTLLoadActionDontCare;
        p.colorAttachments[1].storeAction = MTLStoreActionStore;
    }
    if (gpt_on) gpt_render(p,"%s",label);
    id<MTLRenderCommandEncoder> e = [cmd renderCommandEncoderWithDescriptor:p];
    if (gpt_on) gpt_name(e);
    return e;
}

// Diagnostic hit-ID dump on requested frames, or every 240th frame without a shot list (at most 8):
// header (magic, width, height, frame),
// RG32Uint texels, then the vehicle instances' guest owners (count, then one per instance).
typedef struct { uint64_t frame; uint32_t owners; uint32_t owner[255]; char path[480]; } RoadDump;
static void road_dump_encode(id<MTLCommandBuffer> command, const void *bytes, size_t size, NSArray *resources) {
    RoadDump d = *(const RoadDump *)bytes; (void)size;
    id<MTLTexture> t = resources[0];
    NSUInteger row = t.width * 8, length = row * t.height;
    id<MTLBuffer> out = [mtl newBufferWithLength:length options:MTLResourceStorageModeShared];
    id<MTLBlitCommandEncoder> b = [command blitCommandEncoder];
    [b copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(t.width,t.height,1)
              toBuffer:out destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:length];
    [b endEncoding];
    uint32_t w = (uint32_t)t.width, h = (uint32_t)t.height;
    [command addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status != MTLCommandBufferStatusCompleted) return;
        FILE *f = fopen(d.path,"wb");
        if (!f) return;
        uint32_t header[4] = {0x44415252u,w,h,(uint32_t)d.frame};
        fwrite(header,4,4,f);
        fwrite(out.contents,1,length,f);
        fwrite(&d.owners,4,1,f);
        fwrite(d.owner,4,d.owners,f);
        fclose(f);
    }];
}

static void road_bind(id<MTLRenderCommandEncoder> e, const RoadParams *k, id<MTLAccelerationStructure> world,
                      id<MTLAccelerationStructure> vehicles, NSArray *vehicle_blas) {
    [e setFragmentBytes:k length:sizeof *k atIndex:0];
    [e setFragmentAccelerationStructure:world atBufferIndex:10];
    [e setFragmentAccelerationStructure:vehicles atBufferIndex:11];
    id<MTLResource> __unsafe_unretained resources[256];
    for (NSUInteger i = 0; i < vehicle_blas.count; i += 256) {
        NSUInteger count = MIN(256,vehicle_blas.count-i);
        [vehicle_blas getObjects:(id __unsafe_unretained *)resources range:NSMakeRange(i,count)];
        [e useResources:resources count:count usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
    }
}

void rt_road_prepare(uint32_t view, uint32_t flags) {
    int mode = rt_road_requested();
    if (!mode || view != 0x00919650u || flags != 0x20 || __atomic_load_n(&gpu_failed,__ATOMIC_RELAXED)) return;
    if (active_frame == frame_serial || q_active || !mtl.supportsRaytracingFromRender) return;
    uint32_t platform = M32(view), mirror_platform = M32(0x009197A0u);
    // The level-3 separable blur writes through 00982A74 and back into 00982A6C.
    // The road shader samples 00982A6C at every detail level.
    uint32_t guest = M32(0x00982A6Cu);
    Obj *o = obj(guest);
    RenderTex *g = o ? gpu_tex(o) : NULL;
    id<MTLTexture> planar = g ? g->tex : nil;
    if (!platform || !mirror_platform || !planar || planar.width < 2 || !M32(0x009017D4u)) return;
    if (!rt_shadow_prepare()) return;   // builds the vehicle scene and attaches the world residency set
    id<MTLAccelerationStructure> world = rt_world_tlas(), vehicles = rt_vehicles_tlas();
    if (!world || !vehicles || !road_targets(planar)) return;
    simd_float4x4 vp, mirror;
    memcpy(&vp,G+platform+0x80,sizeof vp);
    memcpy(&mirror,G+mirror_platform+0x80,sizeof mirror);
    float determinant = simd_determinant(vp);
    if (!isfinite(determinant) || fabsf(determinant) < 1e-9f) return;
    RoadParams k = {.inverse = simd_inverse(vp), .mirror = mirror,
        .size = {(unsigned)traced.width,(unsigned)traced.height,mode == 2 ? 1u : 3u,RT_WORLD_DIRECTIONAL_MASK}};
    end_encoder();
    ensure_cmd();
    NSArray *vehicle_blas = rt_vehicles_blas();
    id<MTLRenderCommandEncoder> e = road_pass(distances,primary_ids,"ray road primary");
    if (!e) return;
    [e setRenderPipelineState:primary_pipeline];
    road_bind(e,&k,world,vehicles,vehicle_blas);
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    e = road_pass(traced,ids,"ray road trace");
    if (!e) return;
    [e setRenderPipelineState:trace_pipeline];
    road_bind(e,&k,world,vehicles,vehicle_blas);
    [e setFragmentTexture:planar atIndex:0];
    [e setFragmentTexture:distances atIndex:1];
    [e setFragmentTexture:primary_ids atIndex:2];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    unsigned next = filtered_index ^ 1;
    e = road_pass(filtered[next],nil,"ray road filter");
    if (!e) return;
    [e setRenderPipelineState:filter_pipeline];
    [e setFragmentTexture:traced atIndex:0];
    [e setFragmentTexture:ids atIndex:1];
    [e setFragmentTexture:planar atIndex:2];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    NSArray *held = @[world,vehicles,vehicle_blas,distances,primary_ids,traced,ids,filtered[next],planar];
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        (void)held.count;
        if (completed.status == MTLCommandBufferStatusError && !__atomic_exchange_n(&gpu_failed,1,__ATOMIC_RELAXED))
            fprintf(stderr,"ray road reflection disabled: %s\n",completed.error.localizedDescription.UTF8String);
    }];
    filtered_index = next;
    active_frame = frame_serial;
    active_guest = guest;
    int shot = diag_on && diag_shot_due(frame_serial);
    if (diag_on && diag_dir && dumps < 8 && (shot || (frame_serial % 240 == 0 && !getenv("BOOT_DIAG_SHOTS")))) {
        RoadDump d = {.frame = frame_serial};
        while (d.owners < 255 && (d.owner[d.owners] = rt_vehicles_instance_owner(d.owners)) != UINT32_MAX) ++d.owners;
        snprintf(d.path,sizeof d.path,"%s/rt_road_ids_%llu.bin",diag_dir,(unsigned long long)frame_serial);
        ++dumps;
        rt_native_encode(cmd,road_dump_encode,&d,sizeof d,@[ids]);
    }
    if (diag_on && (frame_serial % 600 == 0 || shot))
        diag_event("ray_road: frame=%llu grid=%lux%lu rays<=%lu mode=%d",(unsigned long long)frame_serial,
                   (unsigned long)traced.width,(unsigned long)traced.height,(unsigned long)(traced.width*traced.height*2),mode);
}

id<MTLTexture> rt_road_substitute(uint32_t guest) {
    if (!guest || active_frame != frame_serial || guest != active_guest) return nil;
    uint32_t target = M32(0x00982A20u);  // current render-target table entry
    if (!target || target != M32(0x00919650u + 0x60u)) return nil;
    return filtered[filtered_index];
}

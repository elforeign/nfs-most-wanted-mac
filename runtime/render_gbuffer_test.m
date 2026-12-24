// Unlit wall green with daylight 14 before, 0 without additive sky. Protected car stays 0.
// Dusk split 0.922896 separately, 0.631205 summed. Traffic bypass gives zero.
// Lamp receivers, legacy control and enabled. Raster car 207/32, above
// bulb 44/32, below bulb 44/44. Ray-resolved car 52/32.
// At 1x and 2x, compact matches all 4,806 covered normals and classes.
// Original diffuse fails the compact white-capture check at all 4,806 pixels.
// Post completion marks the current frame with detach On and zero frames with it Off.
#define GBUFFER_TEST 1
#include "render_gbuffer.m"
#include "gbuffer_contact.inc"
#include "lamp_pools.h"
#include "daynight.h"

#if NFS_GAME != NFS_GAME_MW
#error Test the MW lamp shader
#endif
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "%d: %s\n", __LINE__, #x); exit(1); } } while (0)

static id<MTLDevice> device;
static id<MTLCommandQueue> proof_queue;
uint64_t frame_serial;
static NSString *const fixture_vertex =
@"#include <metal_stdlib>\nusing namespace metal;\n"
 "struct V {float4 position [[position]];float4 texcoord0 [[user(texcoord0)]];float4 texcoord1 [[user(texcoord1)]];};\n"
 "vertex V sm_main(uint i [[vertex_id]], constant float4 *clip [[buffer(0)]], constant float2 &fix [[buffer(1)]]){"
 " V v={clip[i],float4(.75,.75,0,0),float4(.25,.25,0,0)};v.position.xy+=fix*v.position.w;return v;}\n";
static NSString *const fixture_fragment =
@"#include <metal_stdlib>\nusing namespace metal;\n"
 "struct V {float4 position [[position]];float4 texcoord0 [[user(texcoord0)]];float4 texcoord1 [[user(texcoord1)]];};\n"
 "struct SmPSAux {float keep;};\n"
 "fragment float4 sm_main(V i [[stage_in]],texture2d<float> tex0 [[texture(0)]],sampler smp0 [[sampler(0)]],"
 " constant SmPSAux &aux [[buffer(0)]]){float4 base=tex0.sample(smp0,i.texcoord1.xy);if(aux.keep<.5f)discard_fragment();return base*.75f;}\n";
static id<MTLLibrary> library(NSString *src) {
    NSError *error = nil;
    id<MTLLibrary> lib = [device newLibraryWithSource:src options:nil error:&error];
    if (!lib) fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
    CHECK(lib);
    return lib;
}
static id<MTLRenderPipelineState> pipeline(id<MTLFunction> vertex, id<MTLFunction> fragment, int mode, unsigned samples) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = vertex; d.fragmentFunction = fragment;
    d.rasterSampleCount = samples;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    render_gbuffer_formats(d,mode);
    d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    NSError *error = nil;
    id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (!pso) fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
    CHECK(pso);
    return pso;
}
static id<MTLTexture> texture(MTLPixelFormat format, unsigned w, unsigned h, unsigned samples) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModePrivate;
    if (samples > 1) { d.textureType = MTLTextureType2DMultisample; d.sampleCount = samples; }
    return [device newTextureWithDescriptor:d];
}
static void shared_depth_targets(void) {
    id<MTLTexture> display=texture(MTLPixelFormatBGRA8Unorm,4,4,1);
    id<MTLTexture> scene=texture(MTLPixelFormatRGBA16Float,4,4,1);
    id<MTLTexture> depth=texture(MTLPixelFormatDepth32Float,4,4,1);
    id<MTLTexture> display_side=texture(GBUFFER_FORMAT,4,4,1);
    id<MTLTexture> scene_side=texture(GBUFFER_FORMAT,4,4,1);
    CHECK(display && scene && depth && display_side && scene_side);
    frame_serial=1;
    render_gbuffer_on=1;
    targets[0]=(GBufferTarget){.color=display,.depth=depth,.surface=display_side,.cleared=frame_serial};
    targets[1]=(GBufferTarget){.color=scene,.depth=depth,.surface=scene_side,.cleared=frame_serial};
    CHECK(render_gbuffer_for_scene(scene,depth)==scene_side);
    CHECK(render_gbuffer_for_scene(display,depth)==display_side);
    targets[1].incomplete=frame_serial;
    CHECK(!render_gbuffer_for_scene(scene,depth));
    targets[0]=(GBufferTarget){0};
    targets[1]=(GBufferTarget){0};
}
typedef struct { simd_float4x4 previous; simd_float4 raster; } Vertex;
typedef struct { simd_float4 motion, geometry; uint32_t roughness, allow_motion, material; } Pixel;
typedef struct {
    id<MTLTexture> colour, depth, side, diffuse;
    id<MTLSamplerState> sampler;
    id<MTLRenderPipelineState> plain, packed, invalid;
    id<MTLDepthStencilState> depth_state;
    unsigned w,h,samples;
} Fixture;
static const SmResult vref = {.shader_type=SM_VERTEX}, fref = {.shader_type=SM_PIXEL};
static Fixture fixture(unsigned w, unsigned h, unsigned samples) {
    Fixture f = {.w=w, .h=h, .samples=samples};
    f.colour = texture(MTLPixelFormatBGRA8Unorm,w,h,samples);
    f.depth = texture(MTLPixelFormatDepth32Float,w,h,samples);
    f.side = texture(render_gbuffer_format(),w,h,samples);
    CHECK(f.colour && f.depth && f.side);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
        width:2 height:2 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared;
    f.diffuse = [device newTextureWithDescriptor:d];
    const uint8_t diffuse[] = {29,94,201,255, 80,110,70,255, 20,50,222,255, 220,130,89,255};
    [f.diffuse replaceRegion:MTLRegionMake2D(0,0,2,2) mipmapLevel:0 withBytes:diffuse bytesPerRow:8];
    f.sampler = [device newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
    id<MTLFunction> v = [library(fixture_vertex) newFunctionWithName:@"sm_main"];
    id<MTLFunction> px = [library(fixture_fragment) newFunctionWithName:@"sm_main"];
    id<MTLFunction> sv = [library(render_gbuffer_source(fixture_vertex,&vref,GBUFFER_SURFACE)) newFunctionWithName:@"sm_main"];
    id<MTLFunction> sp = [library(render_gbuffer_source(fixture_fragment,&fref,GBUFFER_SURFACE)) newFunctionWithName:@"sm_main"];
    id<MTLFunction> hole = [library(render_gbuffer_source(fixture_fragment,&fref,GBUFFER_INVALIDATE)) newFunctionWithName:@"sm_main"];
    f.plain = pipeline(v,px,0,samples);
    f.packed = pipeline(sv,sp,GBUFFER_SURFACE,samples);
    f.invalid = pipeline(v,hole,GBUFFER_INVALIDATE,samples);
    MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
    z.depthCompareFunction = MTLCompareFunctionLess;
    z.depthWriteEnabled = YES;
    f.depth_state = [device newDepthStencilStateWithDescriptor:z];
    return f;
}
static simd_float4x4 projection(void) {
    return (simd_float4x4){{{1.2f,0,0,0},{0,1.4f,0,0},{0,0,100.f/99.f,1.f},{0,0,-100.f/99.f,0}}};
}
static void rect(id<MTLRenderCommandEncoder> e, Pixel pixel, simd_float4 viewport, float left, float top,
                 float right, float bottom, float z, simd_float2 displacement, float keep, int history, float slope) {
    simd_float4x4 p = projection();
    simd_float2 fixup = {1.f/viewport.z,-1.f/viewport.w};
    Vertex v = {.previous=matrix_identity_float4x4, .raster=fixup.xyxy};
    v.previous.columns[3].x = 2.f*displacement.x/viewport.z;
    v.previous.columns[3].y = -2.f*displacement.y/viewport.w;
    simd_float4 vertices[6];
    float x[] = {left,right,left,right,left,right};
    float y[] = {top,top,bottom,top,bottom,bottom};
    for (unsigned i=0;i<6;++i) {
        float w = z + (x[i] == right ? slope : 0);
        vertices[i] = (simd_float4){(2.f*x[i]-1.f)*w,(1.f-2.f*y[i])*w,p.columns[2].z*w+p.columns[3].z,w};
    }
    pixel.allow_motion = history;
    float cx=viewport.x+.5f*viewport.z+.5f, cy=viewport.y+.5f*viewport.w+.5f;
    pixel.geometry = (simd_float4){.6f*viewport.z,-.7f*viewport.w,cx,cy};
    pixel.motion = (simd_float4){2.f*viewport.z,-2.f*viewport.w,4.f*cx,4.f*cy};
    [e setVertexBytes:vertices length:sizeof vertices atIndex:0];
    [e setVertexBytes:&fixup length:sizeof fixup atIndex:1];
    [e setVertexBytes:&v length:sizeof v atIndex:24];
    [e setFragmentBytes:&pixel length:sizeof pixel atIndex:22];
    [e setFragmentBytes:&keep length:sizeof keep atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
}
static void scene(Fixture f, id<MTLCommandBuffer> cb, int side, int motion_control, int wide) {
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = f.colour;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (side) {
        p.colorAttachments[4].texture = f.side;
        p.colorAttachments[4].loadAction = MTLLoadActionClear;
        p.colorAttachments[4].storeAction = MTLStoreActionStore;
    }
    p.depthAttachment.texture = f.depth;
    p.depthAttachment.loadAction = MTLLoadActionClear;
    p.depthAttachment.clearDepth = 1;
    p.depthAttachment.storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:side?f.packed:f.plain];
    [e setDepthStencilState:f.depth_state];
    [e setFragmentTexture:f.diffuse atIndex:0];
    [e setFragmentSamplerState:f.sampler atIndex:0];
    Pixel pixel = {.roughness=1};
    vector_float4 r = wide ? (simd_float4){0,0,f.w,f.h} : (simd_float4){3,5,f.w-6,f.h-10};
    [e setViewport:(MTLViewport){r.x,r.y,r.z,r.w,0,1}];
    rect(e,pixel,r,-.1f,-.1f,1.1f,1.1f,20,(simd_float2){0,0},1,1,0); // far wall
    rect(e,pixel,r,.44f,.1f,.451f,.9f,6,(simd_float2){0,0},1,1,0);    // nearby wall, one pixel across in the fixture
    pixel.roughness = 2;
    rect(e,pixel,r,.52f,.2f,.86f,.65f,5,motion_control?(simd_float2){0,0}:(simd_float2){7.37f,-3.11f},1,1,0);
    rect(e,pixel,r,.1f,.1f,.2f,.2f,4,(simd_float2){0,0},0,1,0);      // cutout fragment
    rect(e,pixel,r,.1f,.3f,.2f,.4f,4,(simd_float2){0,0},1,0,0);      // uncovered history
    rect(e,pixel,r,.1f,.7f,.2f,.8f,4,(simd_float2){0,0},1,1,3);      // sloped wall, 4 m to 7 m
    if (side) [e setRenderPipelineState:f.invalid];
    rect(e,pixel,r,.1f,.5f,.2f,.6f,4,(simd_float2){0,0},1,1,0);      // unsupported depth winner
    [e endEncoding];
}
typedef struct { uint32_t lo,hi; float raw, old_incidence; } Read;
static id<MTLBuffer> sample_output(Fixture f, id<MTLCommandBuffer> cb) {
    BOOL ms = f.samples > 1;
    NSString *source = [NSString stringWithFormat:@"#define GB_COMPACT %d\n%s%s%s%s"
        "kernel void inspect(%@ g[[texture(0)]],%@ z[[texture(1)]],"
        "device uint4 *b[[buffer(0)]],constant AK &k [[buffer(1)]],uint2 i[[thread_position_in_grid]]){"
        "uint2 wh=uint2(g.get_width(),g.get_height());if(any(i>=wh))return;"
        "float2 vp=float2(wh)-float2(6,10), uv=(float2(i)+.5f-float2(3,5))/vp;"
        "float raw=%@;"
        "b[i.y*wh.x+i.x]=uint4(gb_capture_record(%@),as_type<uint>(raw),as_type<uint>(%@));}",
        render_gbuffer_compact,lamp_pool_vertex,ssao_legacy_src,GBUFFER_READ_MSL,ms ? GBUFFER_SAMPLE_MSL : "",
        ms ? @"texture2d_ms<uint,access::read>" : @"texture2d<uint,access::read>",
        ms ? @"depth2d_ms<float,access::read>" : @"depth2d<float>",
        ms ? @"z.read(i,0)" : @"ao_depth(z,uv,k)",
        ms ? @"gb_depth_sample(g,z,i,raw)" : @"g.read(i).xy",
        ms ? @"0.f" : @"max(dot(normalize(float3(-1,2,3)-ao_point(uv,raw,k)),ao_normal(z,uv,k)),0.f)"];
    NSError *error = nil;
    id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:
        [library(source) newFunctionWithName:@"inspect"] error:&error];
    CHECK(state);
    id<MTLBuffer> values = [device newBufferWithLength:f.w*f.h*sizeof(Read) options:MTLResourceStorageModeShared];
    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:state];[e setTexture:f.side atIndex:0];[e setTexture:f.depth atIndex:1];
    [e setBuffer:values offset:0 atIndex:0];
    const float viewport_w = f.w - 6.f, viewport_h = f.h - 10.f;
    const float half_x = .5f / f.w, half_y = .5f / f.h;
    LampPoolParams k = {.proj={1.f/1.2f,1.f/1.4f,1.f,100.f}, .size={1.f/viewport_w,1.f/viewport_h},
        .rect={3.f/f.w,5.f/f.h,viewport_w/f.w,viewport_h/f.h}, .bounds={half_x,half_y,1.f-half_x,1.f-half_y}};
    [e setBytes:&k length:sizeof k atIndex:1];
    [e dispatchThreads:MTLSizeMake(f.w,f.h,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];[e endEncoding];
    return values;
}
static void wait_cmd(id<MTLCommandBuffer> cb) {
    [cb commit];[cb waitUntilCompleted];
    if (cb.error) fprintf(stderr,"%s\n",cb.error.localizedDescription.UTF8String);
    CHECK(cb.status == MTLCommandBufferStatusCompleted);
}
static void roadmask_proof(unsigned samples) {
    roadmask_seconds = 20;
    Fixture f = fixture(320,80,samples);
    id<MTLCommandBuffer> cb = [proof_queue commandBuffer];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = f.colour;
    p.colorAttachments[4].texture = f.side;
    p.colorAttachments[4].loadAction = MTLLoadActionClear;
    p.colorAttachments[4].storeAction = MTLStoreActionStore;
    p.depthAttachment.texture = f.depth;
    p.depthAttachment.loadAction = MTLLoadActionClear;
    p.depthAttachment.clearDepth = 1;
    p.depthAttachment.storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:f.packed];
    [e setDepthStencilState:f.depth_state];
    [e setFragmentTexture:f.diffuse atIndex:0];
    [e setFragmentSamplerState:f.sampler atIndex:0];
    const simd_float4 viewport = {0,0,f.w,f.h};
    const simd_float2 still = {0,0};
    const Pixel road = {.roughness=1,.material=513};
    const Pixel car = {.roughness=2,.material=3};
    rect(e,road,viewport,0,.2f,1,.8f,12,still,1,0,60);
    rect(e,car,viewport,.5f,.4f,.75f,.6f,8,still,1,0,0);
    [e endEncoding];

    id<MTLRenderPipelineState> reader = gb_roadmask_pipeline(device,library(gb_roadmask_reader(samples>1)),nil);
    id<MTLTexture> tile = texture(MTLPixelFormatR8Unorm,f.w,f.h,1);
    typedef struct { uint32_t material; float raw; uint32_t survey, reserved; } Sample;
    id<MTLBuffer> values = [device newBufferWithLength:f.w*f.h*sizeof(Sample) options:MTLResourceStorageModeShared];
    CHECK(reader && tile && values);
    gb_roadmask_read(cb,reader,tile,f.side,f.depth,values);
    wait_cmd(cb);

    const Sample *pixels = values.contents;
    CHECK(pixels[10*f.w+10].material == 0);
    CHECK(pixels[40*f.w+180].material == car.material);
    simd_float4x4 proj = projection();
    float a = proj.columns[2].z, b = proj.columns[3].z;
    unsigned near = 0, far = 0, count = 0;
    float error = 0, shifted = 0;
    for (unsigned x=0;x<f.w;++x) {
        const Sample *point = &pixels[24*f.w+x];
        if (point->material != road.material) continue;
        float depth = b/(point->raw-a);
        if (depth < 20 || depth > 60) continue;
        ++count;
        if (depth > 21 && depth < 59) continue;
        near += depth <= 21;
        far += depth >= 59;
        float survey = point->survey/64.f;
        float control = b/(pixels[24*f.w+x-32].raw-a);
        error = fmaxf(error,fabsf(depth-survey));
        shifted = fmaxf(shifted,fabsf(control-survey));
    }
    CHECK(count && near && far && error <= 1 && shifted > 1);
    printf("road mask %ux: %u road pixels, %u/%u near/far checks, max error %.3f m, shifted %.3f m\n",
        samples,count,near,far,error,shifted);
    roadmask_seconds = 0;
}
static void post_detach(void) {
    frame_serial = 7;
    render_gbuffer_post_done();
    CHECK(post_done_frame != frame_serial);
    detach_after_post = 1;
    render_gbuffer_post_done();
    CHECK(post_done_frame == frame_serial);
    ++frame_serial;
    CHECK(post_done_frame != frame_serial);
    detach_after_post = 0;
}
static vector_float3 decode_normal(Read v) {
    float x=2.f*(v.lo&255u)/255.f-1.f, y=2.f*((v.lo>>8)&255u)/255.f-1.f, z=1-fabsf(x)-fabsf(y);
    if (z<0) {
        float t=x; x=copysignf(1-fabsf(y),x);y=copysignf(1-fabsf(t),y);
    }
    return simd_normalize((vector_float3){x,y,z});
}
static unsigned roughness(Read v) { return (v.hi>>8)&3u; }
static float motion_error(Read v) {
    vector_float2 actual={((int32_t)(v.hi<<11)>>21)*.25f,((int32_t)v.hi>>21)*.25f};
    return simd_distance(actual,(vector_float2){7.37f,-3.11f});
}
static id<MTLBuffer> colour_output(Fixture f,id<MTLCommandBuffer> cb) {
    NSUInteger stride = (f.w*4 + 255) & ~255u;
    id<MTLBuffer> out = [device newBufferWithLength:stride*f.h options:MTLResourceStorageModeShared];
    CHECK(out);
    id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
    [e copyFromTexture:f.colour sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
        sourceSize:MTLSizeMake(f.w,f.h,1) toBuffer:out destinationOffset:0
        destinationBytesPerRow:stride destinationBytesPerImage:stride*f.h];
    [e endEncoding];
    return out;
}

static id<MTLRenderPipelineState> lamp_pipeline(id<MTLLibrary> lib, NSString *fragment, MTLPixelFormat format) {
    MTLRenderPipelineDescriptor *d=[MTLRenderPipelineDescriptor new];
    d.vertexFunction=[lib newFunctionWithName:@"vs_full"];
    d.fragmentFunction=[lib newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat=format;
    NSError *error=nil;
    id<MTLRenderPipelineState> p=[device newRenderPipelineStateWithDescriptor:d error:&error];
    if (!p) fprintf(stderr,"%s\n",error.localizedDescription.UTF8String);
    CHECK(p);
    return p;
}
static void lamp_receivers(Fixture f,id<MTLLibrary> library) {
    id<MTLRenderPipelineState> p=lamp_pipeline(library,@"fs_lamplight",f.colour.pixelFormat);
    id<MTLTexture> mask=texture(MTLPixelFormatR8Unorm,1,1,1);
    LampPoolParams k={.proj={1.f/1.2f,1.f/1.4f,1,100},.size={1.f/f.w,1.f/f.h},
        .rect={0,0,1,1},.tune={1,8,.73,0},.receiver_up={0,1,0,0}};
    k.lamps[0]=(LampPoolLight){.position={0,0,3,2500},.rgb={1,1,1,1},.range={70,18,625,1}};
    k.bounds[0]=.5f/f.w;k.bounds[1]=.5f/f.h;k.bounds[2]=1-k.bounds[0];k.bounds[3]=1-k.bounds[1];
    unsigned car[2], upper[2], lower[2], mouth[2];
    for(unsigned on=0;on<4;++on) {
        k.receiver_up[3]=on!=0;
        // Repeat on a black wall with no local lights, first legacy then bounce enabled.
        if(on>=2) {
            k.tune[0]=k.tune[1]=0;
            k.size[3]=1;
            k.tunnel[3]=on==3;
        }
        id<MTLCommandBuffer> cb=[proof_queue commandBuffer];
        MTLRenderPassDescriptor *pass=[MTLRenderPassDescriptor renderPassDescriptor];
        MTLRenderPassColorAttachmentDescriptor *c=pass.colorAttachments[0];
        c.texture=mask;c.loadAction=MTLLoadActionClear;c.storeAction=MTLStoreActionStore;
        c.clearColor=MTLClearColorMake(1,1,1,1);
        [[cb renderCommandEncoderWithDescriptor:pass] endEncoding];
        c.texture=f.colour;
        c.clearColor=on<2 ? MTLClearColorMake(.125,.125,.125,1) : MTLClearColorMake(0,0,0,1);
        id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:p];
        [e setFragmentBytes:&k length:sizeof k atIndex:0];
        [e setFragmentTexture:f.depth atIndex:1];
        [e setFragmentTexture:mask atIndex:3];
        [e setFragmentTexture:mask atIndex:7];[e setFragmentTexture:mask atIndex:8];
        [e setFragmentTexture:f.side atIndex:4];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        id<MTLBuffer> result=colour_output(f,cb);wait_cmd(cb);
        NSUInteger pitch=(f.w*4+255)&~255u;
        const uint8_t *bytes=result.contents;
        if(on>=2) {
            mouth[on-2]=bytes[12*pitch+84*4+1];
            CHECK(bytes[25*pitch+60*4+1]==0);
            continue;
        }
        car[on]=bytes[25*pitch+60*4+1];
        upper[on]=bytes[12*pitch+84*4+1];
        lower[on]=bytes[51*pitch+84*4+1];
    }
    printf("tunnel wall legacy/bounce green %u/%u\n",mouth[0],mouth[1]);
    CHECK(mouth[0]==0 && mouth[1]==0);
    printf("lamp receivers Off/On: car %u/%u above bulb %u/%u below bulb %u/%u\n",
           car[0],car[1],upper[0],upper[1],lower[0],lower[1]);
    CHECK(car[0]>40 && car[1]==32);
    CHECK(upper[0]>40 && upper[1]==32 && lower[0]>40 && lower[1]==lower[0]);
}

static unsigned lamp_edge(Fixture f,id<MTLRenderPipelineState> p,unsigned x,unsigned y,float sample_depth,float normal_y,
                          int protect_cars) {
    const unsigned scale=LAMP_SHADOW_SCALE;
    id<MTLTexture> mask=texture(LAMP_SHADOW_FORMAT,f.w/scale,f.h/scale,1);
    id<MTLCommandBuffer> cb=[proof_queue commandBuffer];
    MTLRenderPassDescriptor *pass=[MTLRenderPassDescriptor renderPassDescriptor];
    MTLRenderPassColorAttachmentDescriptor *colour=pass.colorAttachments[0];
    colour.texture=mask;
    colour.loadAction=MTLLoadActionClear;
    colour.storeAction=MTLStoreActionStore;
    colour.clearColor=MTLClearColorMake(1,sample_depth,1,normal_y);
    [[cb renderCommandEncoderWithDescriptor:pass] endEncoding];
    colour.texture=f.colour;
    colour.clearColor=MTLClearColorMake(.125,.125,.125,1);
    id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:pass];
    LampPoolParams k={.proj={1/1.2f,1/1.4f,1,100},.size={1.f/f.w,1.f/f.h},
        .rect={0,0,1,1},.tune={1,1,1,0}};
    k.receiver_up[3]=protect_cars;
    k.bounds[0]=.5f/f.w;
    k.bounds[1]=.5f/f.h;
    k.bounds[2]=1.f-k.bounds[0];
    k.bounds[3]=1.f-k.bounds[1];
    k.lamps[0].rgb[0]=k.lamps[0].rgb[1]=k.lamps[0].rgb[2]=1;
    LampShadowGrid grid={.rect={0,0,f.w,f.h},.tiles_w=1,.tile_shift=7,.scale=scale};
    uint32_t tiles=1;
    [e setRenderPipelineState:p];
    [e setFragmentTexture:f.depth atIndex:1];
    [e setFragmentTexture:mask atIndex:3];
    [e setFragmentTexture:f.side atIndex:4];
    [e setFragmentTexture:mask atIndex:6];
    [e setFragmentTexture:mask atIndex:7];[e setFragmentTexture:mask atIndex:8];
    [e setFragmentBytes:&k length:sizeof k atIndex:0];
    [e setFragmentBytes:&grid length:sizeof grid atIndex:2];
    [e setFragmentBytes:&tiles length:sizeof tiles atIndex:3];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    id<MTLBuffer> result=colour_output(f,cb);
    wait_cmd(cb);
    return ((const uint8_t *)result.contents)[((f.w*4+255)&~255u)*y+x*4+1];
}

static void lamp_filter(id<MTLLibrary> library) {
    const unsigned side=5, size=side*LAMP_SHADOW_SCALE;
    MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:LAMP_SHADOW_FORMAT
                                                                              width:side height:side mipmapped:NO];
    d.storageMode=MTLStorageModeShared;
    d.usage=MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget;
    id<MTLTexture> raw=[device newTextureWithDescriptor:d], filtered=[device newTextureWithDescriptor:d];
    __fp16 samples[5][5][4];
    for (unsigned y=0;y<side;++y) for (unsigned x=0;x<side;++x) {
        samples[y][x][0]=(x==2 && y==2);
        samples[y][x][1]=6;
        samples[y][x][2]=1;
        samples[y][x][3]=(x<=2);
    }
    MTLRegion region=MTLRegionMake2D(0,0,side,side);
    [raw replaceRegion:region mipmapLevel:0 withBytes:samples bytesPerRow:sizeof samples[0]];
    id<MTLRenderPipelineState> pipeline=lamp_pipeline(library,@"fs_lamp_filter",LAMP_SHADOW_FORMAT);
    id<MTLCommandBuffer> cb=[proof_queue commandBuffer];
    MTLRenderPassDescriptor *pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=filtered;
    pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:pass];
    LampPoolParams k={.proj={1,1,1,100},.size={1.f/size,1.f/size}};
    LampShadowGrid grid={.rect={0,0,size,size},.scale=LAMP_SHADOW_SCALE};
    [e setRenderPipelineState:pipeline];
    [e setFragmentTexture:raw atIndex:6];
    [e setFragmentBytes:&k length:sizeof k atIndex:0];
    [e setFragmentBytes:&grid length:sizeof grid atIndex:2];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    wait_cmd(cb);
    [filtered getBytes:samples bytesPerRow:sizeof samples[0] fromRegion:region mipmapLevel:0];
    float centre=samples[2][2][0],fold=samples[2][3][0];
    printf("shadow mask impulse peak %.3f bypass=1.000 across normal edge %.3f\n",centre,fold);
    CHECK(fabsf(centre-.1f)<.001f && fold==0);
}

static void correctness(id<MTLLibrary> lamp_forward,id<MTLLibrary> lamp_shadow) {
    Fixture f=fixture(96,64,1);
    id<MTLCommandBuffer> cb=[proof_queue commandBuffer];
    scene(f,cb,1,0,0);
    id<MTLBuffer> values=sample_output(f,cb), on_colour=colour_output(f,cb);
    wait_cmd(cb);
    cb=[proof_queue commandBuffer];scene(f,cb,0,0,0);
    id<MTLBuffer> off_colour=colour_output(f,cb);wait_cmd(cb);
    NSUInteger stride = (f.w*4 + 255) & ~255u;
    for (unsigned y=0;y<f.h;++y)
        CHECK(!memcmp((const uint8_t *)on_colour.contents+y*stride,(const uint8_t *)off_colour.contents+y*stride,f.w*4));
    printf("forward colour: %u pixels identical\n",f.w*f.h);
    const Read *v=values.contents;
    Read wall={0}; unsigned wx=0,wy=30;
    for(unsigned x=35;x<50;++x) {
        Read r=v[wy*f.w+x];
        if(r.raw>.82f && r.raw<.85f) {wall=r;wx=x;break;}
    }
    CHECK(wx && roughness(wall)==1);
    lamp_receivers(f,lamp_forward);
    if (lamp_shadow) {
        id<MTLRenderPipelineState> p=lamp_pipeline(lamp_shadow,@"fs_lamplight",f.colour.pixelFormat);
        unsigned deep=lamp_edge(f,p,wx,wy,20,1,0),turned=lamp_edge(f,p,wx,wy,6,0,0),same=lamp_edge(f,p,wx,wy,6,1,0);
        printf("shadow mask edge: depth mismatch=%u, normal mismatch=%u, matching surface=%u\n",deep,turned,same);
        CHECK(deep==32 && turned==32 && same>40);
        unsigned car_old=lamp_edge(f,p,60,25,5,1,0),car_new=lamp_edge(f,p,60,25,5,1,1);
        printf("shadow composite car Off/On: %u/%u\n",car_old,car_new);
        CHECK(car_old>40 && car_new==32);
        lamp_filter(lamp_shadow);
    }
    vector_float3 n=decode_normal(wall);
    const vector_float3 reference={0,0,-1};
    float z=6, ndc_x=2.f*(wx+.5f-3)/90.f-1.f, ndc_y=1.f-2.f*(wy+.5f-5)/54.f;
    vector_float3 p={(ndc_x*z/1.2f),(ndc_y*z/1.4f),z};
    vector_float3 lamp=simd_normalize((vector_float3){-1,2,3}-p);
    float expected=simd_dot(reference,lamp);
    float error=fabsf(expected-fmaxf(simd_dot(n,lamp),0.f));
    float broken=fabsf(expected-wall.old_incidence);
    printf("wall Lambert error normal %.6f depth control %.6f\n",error,broken);
    CHECK(error<.01f && broken>.2f);
    float dqdu = (1.f/7.f - 1.f/4.f)/.1f;
    vector_float3 sloped = simd_normalize((vector_float3){-.6f*dqdu,0,-(1.f/4.f+.4f*dqdu)});
    Read slope = v[46*f.w+16];
    float slope_error = acosf(fminf(1,simd_dot(decode_normal(slope),sloped)))*180.f/(float)M_PI;
    CHECK(roughness(slope)==2 && slope_error<1.f);
    printf("sloped wall normal error %.6f degrees\n",slope_error);
    Read car=v[25*f.w+60];
    CHECK(roughness(car)==2);
    if (render_gbuffer_compact) {
        CHECK((car.lo>>16)==65535u && (car.hi&255u)==255u);
    } else {
        CHECK(((car.lo>>16)&255u)==29 && (car.lo>>24)==94 && (car.hi&255u)==201);
    }
    CHECK(roughness(v[12*f.w+16])==1); // alpha reject preserves underlying material
    CHECK((v[24*f.w+16].hi>>10)==0x200400u); // camera cut
    CHECK(roughness(v[34*f.w+16])==0); // depth winner invalidates the old material
    float good=motion_error(car);
    cb=[proof_queue commandBuffer];scene(f,cb,1,1,0);
    id<MTLBuffer> wrong=sample_output(f,cb);wait_cmd(cb);
    float missing=motion_error(((const Read *)wrong.contents)[25*f.w+60]);
    printf("rigid car motion error %.6f px, missing transform %.6f px\n",good,missing);
    CHECK(good<1 && missing>1);
}
static void compact_samples(unsigned samples) {
    const unsigned w = 96, h = 64;
    id<MTLBuffer> output[2];
    for (int compact=0; compact<=1; ++compact) {
        render_gbuffer_compact = compact;
        Fixture f = fixture(w,h,samples);
        CHECK(f.side.pixelFormat == (compact ? MTLPixelFormatR32Uint : MTLPixelFormatRG32Uint));
        id<MTLCommandBuffer> cb = [proof_queue commandBuffer];
        scene(f,cb,1,0,0);
        output[compact] = sample_output(f,cb);
        wait_cmd(cb);
    }
    render_gbuffer_compact = 0;
    const Read *full=output[0].contents, *compact=output[1].contents;
    unsigned receivers=0, original_diffuse=0;
    for (unsigned i=0; i<w*h; ++i) {
        CHECK(full[i].raw == compact[i].raw);
        CHECK((full[i].lo & 65535u) == (compact[i].lo & 65535u));
        CHECK(roughness(full[i]) == roughness(compact[i]));
        CHECK(((full[i].hi >> 10) == 0x200400u) == ((compact[i].hi >> 10) == 0x200400u));
        if (roughness(full[i])) {
            ++receivers;
            original_diffuse += (full[i].lo >> 16) != 65535u;
            CHECK((compact[i].lo >> 16) == 65535u && (compact[i].hi & 255u) == 255u);
        }
    }
    CHECK(receivers > 4000 && original_diffuse == receivers);
    const unsigned car = 25*w+60;
    CHECK(roughness(compact[car]) == 2 && motion_error(compact[car]) < .5f);
    printf("compact %ux: %u receivers match normals and classes, full diffuse control fails %u; car motion error %.6f px\n",
        samples,receivers,original_diffuse,motion_error(compact[car]));
}
static double frame_ms(Fixture f, int count) {
    id<MTLCommandBuffer> cb=[proof_queue commandBuffer];
    for(int i=0;i<MAX(1,count);++i)scene(f,cb,count!=0,0,1);
    wait_cmd(cb);
    return 1000*(cb.GPUEndTime-cb.GPUStartTime);
}
static int compare(const void *a,const void *b) { return (*(const double *)a>*(const double *)b)-(*(const double *)a<*(const double *)b); }
static void timing(unsigned samples) {
    Fixture f=fixture(3840,2160,samples);
    enum { pairs=13 };
    double change[pairs], replay[pairs], base[pairs], on[pairs];
    for(int i=-3;i<pairs;++i) {
        double a=0,b=0;
        if(i&1) {b=frame_ms(f,1);a=frame_ms(f,0);} else {a=frame_ms(f,0);b=frame_ms(f,1);}
        double broken=frame_ms(f,4);
        if(i>=0) {base[i]=a;on[i]=b;change[i]=b-a;replay[i]=broken-a;}
    }
    qsort(base,pairs,sizeof(double),compare);qsort(on,pairs,sizeof(double),compare);
    qsort(change,pairs,sizeof(double),compare);qsort(replay,pairs,sizeof(double),compare);
    printf("4K %ux paired GPU median off %.6f on %.6f delta %.6f ms, four-pass control delta %.6f ms\n",
        samples,base[pairs/2],on[pairs/2],change[pairs/2],replay[pairs/2]);
    CHECK(base[pairs/2]>0 && replay[pairs/2]>.5);
}
static void retail(NSString *root) {
    NSArray<NSString *> *files=@[@"world/t0_world_p0_vs_1_1.bin", @"world/t0_world_p0_ps_1_1.bin",
        @"world/t1_world_p0_ps_2_0.bin",@"worldreflect/t0_world_reflect_noshadow_2_0_p0_vs_1_1.bin",
        @"worldreflect/t0_world_reflect_noshadow_2_0_p0_ps_2_0.bin",
        @"car/t0_car_p0_vs_1_1.bin",@"car/t1_car_p0_ps_2_0.bin"];
    for(NSString *file in files) {
        NSString *path=[[root stringByAppendingPathComponent:@"host/shaders/testdata"] stringByAppendingPathComponent:file];
        NSData *tokens=[NSData dataWithContentsOfFile:path];
        CHECK(tokens.length);
        SmResult r={0};CHECK(!sm_translate(tokens.bytes,tokens.length/4,NULL,&r));
        NSString *out=render_gbuffer_source(@(r.msl),&r,GBUFFER_SURFACE);
        CHECK(out && [library(out) newFunctionWithName:@"sm_main"]);
        if([file isEqualToString:@"car/t1_car_p0_ps_2_0.bin"]) CHECK([out containsString:@"tex0.sample(smp0,pi.texcoord1.xy"]);
        sm_result_free(&r);
    }
}

// Round 2 R-B +.02963, wall at 5 m .03050. Coast R-B -.00498, wall .14393.
// Saturated bounce / modelled road 1.082769 before, .299992 after.
// Same synthetic view and lamp in both passes. Build the same cell mask and road hit as the renderer.
static void portal_proof(id<MTLComputePipelineState> state,id<MTLTexture> wall) {
    id<MTLBuffer> result=[device newBufferWithLength:32 options:MTLResourceStorageModeShared];
    LampPoolParams k={.tune={1,13,NIGHT_LIGHT_KNEE},.receiver_up={0,1,0},
                      .tunnel={1.8f,.85f,.3f,1},.size={0,0,0,.5f}};
    // A straight tunnel along Z, from the origin to 400 m.
    k.west[2]=1;
    k.east[2]=-1;
    k.east[3]=400;
    k.crossroad[0]=1;
    k.lamps[0]=(LampPoolLight){.position={0,4,0,225},.rgb={1,1,1,1},.range={7,18,56.25,0}};
    for(int pass=0;pass<4;++pass) {
        int coast=pass&1;
        k.coast[0]=coast;
        if(pass>=2) {
            k.size[3]=0;
            k.lamps[0].rgb[3]=100;
        }
        tunnel_bounce(&k,1);
        CHECK(k.bounce_mask[8]==1 && k.bounce_mask[15*16+8]==0);
        CHECK(fabsf(k.bounce[0][1]-7.f*k.lamps[0].rgb[3]/(2*5.7f*5.7f+18))<1e-5f);
        id<MTLCommandBuffer> cb=[proof_queue commandBuffer];
        id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder];
        [e setComputePipelineState:state];[e setBytes:&k length:sizeof k atIndex:0];
        [e setBuffer:result offset:0 atIndex:1];[e setTexture:wall atIndex:0];
        [e dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];
        [e endEncoding];wait_cmd(cb);
        float *v=result.contents;
        if(pass>=2) {
            printf("coast %d saturated bounce/road %.6f midnight wall %.5f\n",coast,v[4],v[5]);
            CHECK(v[5]==0 && v[6]==0 && v[7]==0);
            CHECK(coast ? v[4]>.29f && v[4]<=.3001f : v[4]>.3f);
            continue;
        }
        printf("coast %d R-B %.5f wall 5/30/out %.5f %.5f %.5f\n",coast,v[4],v[5],v[6],v[7]);
        CHECK(coast ? v[4]<0 : v[4]>0);
        CHECK(v[5]==0 && v[6]==0 && v[7]==0);
    }
}

// Quarter contact passes .5625 -> .9776 of the beam. Core transmission stays below .01.
// Six metres down the beam behind a wall at two metres, 0.401099 before, 0 after.
static void lamp_proof(void) {
    id<MTLTexture> wall=[device newTextureWithDescriptor:[MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:1 height:1 mipmapped:NO]];
    float depth=2;
    [wall replaceRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0 withBytes:&depth bytesPerRow:4];
    NSString *light_test_source=
        @"kernel void light_test(texture2d<float> wall[[texture(0)]],constant LK &c[[buffer(0)]],device float *out[[buffer(1)]]){"
        "float a=c.beams[0].w*c.k.tune.y;"
        "out[0]=night_lamp_shoulder(1.46f,c.k.tune.z);"
        "out[1]=night_lamp_shoulder(a+a,c.k.tune.z);"
        "out[2]=traffic_colour(float4(0),float3(0,-.33f,6),c,0.f,wall).r;"
        "out[3]=traffic_colour(float4(0),float3(0,-.33f,6),c,.94f,wall).r;"
        "out[4]=traffic_colour(float4(0),float3(0,-.33f,6),c,.25f,wall).r;" // the tunnel cases below overwrite it
        "if(c.tunnel.w>0){float3 t=c.tunnel.rgb;"
        "float3 b=tunnel_light(float3(.2f),float3(0,5,0),float3(0,-1,0),c,t);"
        "out[4]=b.r-b.b;"
        "if(c.k.size.w==0){"
        "float3 f=tunnel_light(float3(0),float3(0,5,0),float3(0,-1,0),c,t);"
        "float h=5.7f,lux=night_lamp_incident(h*h,700,18,56.25,225,1);"
        "float road=.06f*1.12f/1.25f*c.k.tune.y*night_lamp_shoulder(lux,c.k.tune.z);"
        "out[4]=dot(f,float3(.2126f,.7152f,.0722f))/road;}"
        "out[5]=tunnel_light(float3(0),float3(0,0,5),float3(1,0,0),c,t).r;"
        "out[6]=tunnel_light(float3(0),float3(0,0,30),float3(1,0,0),c,t).r;"
        "out[7]=tunnel_light(float3(0),float3(0,0,-5),float3(1,0,0),c,t).r;}}\n";
    id<MTLLibrary> lamp_forward=nil, lamp_shadow=nil;
    for(unsigned mode=0;mode<3;++mode) {
        NSString *src=[NSString stringWithFormat:@"#define GB_MODE %u\n#define GB_COMPACT %d\n%s%s%s",
            mode,render_gbuffer_compact,lamp_pool_vertex,ssao_legacy_src,lamp_pool_shader];
        if(mode==1) src=[src stringByAppendingString:light_test_source];
        id<MTLLibrary> forward=library(src);
        CHECK([forward newFunctionWithName:@"fs_lamplight"]);
        if (mode==1) lamp_forward=forward;
        if (device.supportsRaytracingFromRender) {
            src=[NSString stringWithFormat:@"%s%@%s%s",rt_shadow_msl,src,lamp_shadow_shader,RT_OPACITY_INTERSECTION_MSL];
            id<MTLLibrary> shadow=library(src);
            if (mode==1) lamp_shadow=shadow;
            CHECK([shadow newFunctionWithName:@"fs_lamplight"]);
            MTLRenderPipelineDescriptor *mask=[MTLRenderPipelineDescriptor new];
            mask.vertexFunction=[shadow newFunctionWithName:@"vs_full"];
            mask.fragmentFunction=[shadow newFunctionWithName:@"fs_lamp_mask"];
            mask.fragmentLinkedFunctions=[MTLLinkedFunctions new];
            mask.fragmentLinkedFunctions.functions=@[[shadow newFunctionWithName:@"world_cutout"]];
            mask.colorAttachments[0].pixelFormat=LAMP_SHADOW_FORMAT;
            NSError *error=nil;
            id<MTLRenderPipelineState> p=[device newRenderPipelineStateWithDescriptor:mask error:&error];
            if (!p) fprintf(stderr,"%s\n",error.localizedDescription.UTF8String);
            CHECK(p);
        }
    }
    id<MTLComputePipelineState> state=[device newComputePipelineStateWithFunction:
        [lamp_forward newFunctionWithName:@"light_test"] error:nil];
    CHECK(state);
    id<MTLBuffer> result=[device newBufferWithLength:20 options:MTLResourceStorageModeShared];
    for(int pass=0;pass<3;++pass) {
        float level=pass ? 1.f : .5f;
        NightLightScale scale=night_light_scale(level==1 ? NIGHT_LIGHT_UNIT : 2048.75f, level);
        LampPoolParams k={.tune={0,scale.strength/scale.unit,NIGHT_LIGHT_KNEE},.traffic={0,1,0,1},.beams={{0,0,0,.73f/level,0,0,1}}};
        if(pass==2) k.beams[0][7]=1;
        id<MTLCommandBuffer> cb=[proof_queue commandBuffer];
        id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder];
        [e setComputePipelineState:state];[e setBytes:&k length:sizeof k atIndex:0];
        [e setBuffer:result offset:0 atIndex:1];[e setTexture:wall atIndex:0];
        [e dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];
        [e endEncoding];wait_cmd(cb);
        float *v=result.contents;
        if(pass==2) {
            fprintf(stderr,"road behind blocker %.6f\n",v[2]);
            CHECK(v[2]==0);
            continue;
        }
        printf("level %.1f single %.6f split %.6f traffic %.6f\n",level,v[0],v[1],v[2]);
        printf("following beam open %.6f core %.6f\n",v[2],v[3]);
        printf("beam at skirt %.6f\n",v[4]/v[2]);
        CHECK(v[4]>.9f*v[2]);
        CHECK(v[3]>0 && v[3]<.01f*v[2]);
        CHECK(fabsf(scale.pool-scale.unit*level/314.159265359f)<.001f && v[2]>.39f && fabsf(v[0]-.6312f)<.001f && fabsf(v[1]-v[0])<.001f);
    }
    portal_proof(state,wall);
    correctness(lamp_forward,lamp_shadow);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        device=MTLCreateSystemDefaultDevice();
        if(!device)return 3;
        proof_queue=[device newCommandQueue];CHECK(proof_queue && argc==2);
        shared_depth_targets();
        post_detach();
        retail(@(argv[1]));
        roadmask_proof(1);
        if([device supportsTextureSampleCount:2])roadmask_proof(2);
        lamp_proof();
        render_gbuffer_compact = 1;
        lamp_proof();
        compact_samples(1);
        if([device supportsTextureSampleCount:2])compact_samples(2);
        timing(1);
        if([device supportsTextureSampleCount:2])timing(2);
        if([device supportsTextureSampleCount:4])timing(4);
    }
}

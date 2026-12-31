// Rival at zero direct light, no strip: 1.0000 with NFS_DUSK_GROUND=off, 0.2784 enabled.
// Grounded partial pixels 15 -> 5. Bumper transmission .2471 with the old caster fixture, >.85 isolated.
// Old edges -> filtered, parked contact .07528 -> .00000, 2x sky error .20088 -> .05186.
// Car ramp 1/1 -> 3/5 pixels, dark pixels at (500,4550) over 16 headings 29952 -> 0.
// Metal fixture luma: world .23922, vehicle .32157, open 1.00000.
// With HDR active, 2/2 directional composite pipelines are ready at startup.
// The former lazy composite path leaves 0/2 ready (exit 1).
// Penumbra of a 100 m caster on a vehicle body: 5 partial pixels, 1 with the one fixed ray (old edges).
// A vehicle-surface receiver reads .32157 under the world caster (no contact
// term) and 1.00000 under a vehicle caster; without the receiver test it
// reads .23529 and .32157.
// Motion-frame contact change .007207 with history, .035149 without it.
// The foliage checkerboard dark cell reads .57129 after reconstruction or
// .00000 through the original raw grid. The adjacent hard shadow, receiver
// depth step and contact channel retain their values.
// Coverage leaves the sky at 1.00000; depth alone shades it to .23922.
// Side-buffer car receivers keep the world shadow (.32157) and reject the
// vehicle caster (1.00000). Disabling car classification restores the
// vehicle shadow, as on the original side-buffer path.
// Forward lighting keeps clear pixels at 1.00000 and a vehicle shadow at
// .60000 in daylight or .90980 under overcast light; legacy gives .32157.
// The directional mask keeps proxy-covered pixels at 1.00000 vs .25882.
// A black decal over uniform shaded road leaves 1 - alpha of the open light.
// At 0.59 m the old decal alpha was .92157, the fade gives .13333.
// Zero sun at 4 m: 1.0000 open, .9490 under the airborne car.
// Two metres up, the projected edge has 17 partial pixels (point light 1).
// Without a decal, raised strip .6196 -> .0431, road .7137 -> .0353.
// Under/open with ray sun: .58824 when contact replaces the decal, .07843 fixed.
// No contact leaves the road bright, no fade darkens the road beside the car.
// Inside one world shadow a right-angle ridge reads .32157 like its faces
// (1.00000 when a pixel no cell agrees with takes the open value), and a
// vehicle fold across the terminator reads .70980 like its face (.76863 when
// cells facing away from the light skip the trace).
// A near face toward the eye in a world shadow reads .32157 at the world
// origin and 4 km out (1.00000 out there when the normal comes from the
// difference of two unprojected positions).
// Side panel vs exposed road in 255 at 90 degrees: 0 vs 102 on the
// original floor projection, 154 vs 0 with body clearance.
#include "rt_sun.m"
#include "car_shadow_msl.h"
#include "hdrclip.h"

id<MTLDevice> mtl;
id<MTLCommandBuffer> cmd;
id<MTLCommandQueue> queue;
static NSArray *world_scene, *vehicle_scene;
static id<MTLTexture> surface;
static const char *variant;
static const SunLighting *lighting;
static id<MTLBuffer> depth_image;
static float zoom=1, origin;
static int downward;
uint64_t frame_serial;
uint32_t q_active;
uint8_t *G;
int diag_on = 1, gpt_on;
int car_shadow_enabled;
int car_shadow_roll = 1;
RenderTex ad_rt, bb_rt;
static simd_float4x4 wall_view;
static simd_float3 sun={.6,0,-.8};
static simd_float4 player;
CarGround car_shadow_player(void) {
    const char *ground=getenv("NFS_CAR_GROUND_SHADOW");
    if (ground && !strcmp(ground,"off")) return (CarGround){0};
    return (CarGround){player,{1,0,0,2},{0,1,0,.9f}};
}

int postfx_look_variant(const char *v) { return variant && !strcmp(variant,v); }
int postfx_look_listed(const char *v) { return 0; }
int probe_shadows_raster(void) { return 0; }
uint64_t diag_current_frame(void) { return frame_serial; }
int diag_shot_due(uint64_t frame) { return 0; }
void diag_event(const char *fmt, ...) {}
void gpt_render(MTLRenderPassDescriptor *p, const char *fmt, ...) { abort(); }
void gpt_name(id<MTLCommandEncoder> e) { abort(); }
id<MTLLibrary> pipeline_library_source(NSString *s, const char *pass, NSError **err) {
    return [mtl newLibraryWithSource:s options:nil error:err];
}
id<MTLRenderPipelineState> pipeline_build(MTLRenderPipelineDescriptor *d, const char *pass, NSError **err) {
    return [mtl newRenderPipelineStateWithDescriptor:d error:err];
}
int rt_scene_supported(id<MTLDevice> d) { return d.supportsRaytracingFromRender; }
id<MTLAccelerationStructure> rt_world_tlas(void) { return world_scene[0]; }
id<MTLAccelerationStructure> rt_vehicles_tlas(void) { return vehicle_scene[0]; }
NSArray *rt_world_blas(void) { return @[world_scene[1]]; }
NSArray *rt_vehicles_blas(void) { return @[vehicle_scene[1]]; }
id<MTLBuffer> rt_world_opacity_atlas(void) { return nil; }
id<MTLBuffer> rt_vehicles_opacity_atlas(void) { return nil; }
int rt_world_has_cutouts(void) { return 0; }
RTWorldHitLogger rt_world_hit_logger(void) { abort(); }
void rt_native_encode(id<MTLCommandBuffer> buffer, RTNativeEncode fn, const void *bytes, size_t size, NSArray *resources) { abort(); }
int rt_vehicles_has_cutouts(void) { return 0; }
int rt_vehicles_prepare_shadows(id<MTLCommandBuffer> command) { return 1; }
void car_shadow_prepare_sun(void) { abort(); }
static int dusk;
int daynight_bounce_live(void) { return dusk; }
static CarGround rolled_rival = {{0,0,-4.94f,1},{1,0,0,2},{0,1,0,.9f}};
unsigned car_shadow_nearby(const CarGround **cars) {
    *cars = &rolled_rival;
    return 1;
}
float daynight_lamp_level(void) { return 0; }
void lighting_particle_scene(float ambient[3], float sun[3], float direction[3]) { abort(); }
void end_pass(void) {}
void msaa_resolve(RenderTex *r) { if (r->stale) abort(); }
void ensure_cmd(void) { if (!cmd) abort(); }
Obj *obj(uint32_t a) { return NULL; }
RenderTex *gpu_tex(Obj *o) { return NULL; }

static int failures;
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"line %d: %s\n",__LINE__,#x); ++failures; } } while (0)

static void finish(void) {
    [cmd commit];
    [cmd waitUntilCompleted];
    if (cmd.status != MTLCommandBufferStatusCompleted) {
        NSLog(@"Metal fixture: %@",cmd.error);
        exit(1);
    }
    cmd = nil;
}

static id<MTLAccelerationStructure> build(MTLAccelerationStructureDescriptor *d) {
    MTLAccelerationStructureSizes sizes = [mtl accelerationStructureSizesWithDescriptor:d];
    id<MTLAccelerationStructure> a = [mtl newAccelerationStructureWithSize:sizes.accelerationStructureSize];
    id<MTLBuffer> scratch = [mtl newBufferWithLength:sizes.buildScratchBufferSize options:MTLResourceStorageModePrivate];
    id<MTLAccelerationStructureCommandEncoder> e = [cmd accelerationStructureCommandEncoder];
    [e buildAccelerationStructure:a descriptor:d scratchBuffer:scratch scratchBufferOffset:0];
    [e endEncoding];
    return a;
}

// Each plane is {centre x, width, z}.
static NSArray *mesh(const float (*xyz)[3], unsigned triangles, unsigned mask) {
    id<MTLBuffer> vertices = [mtl newBufferWithBytes:xyz length:triangles*3*sizeof xyz[0] options:MTLResourceStorageModeShared];
    MTLAccelerationStructureTriangleGeometryDescriptor *g = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    g.vertexBuffer = vertices;
    g.vertexStride = sizeof xyz[0];
    g.triangleCount = triangles;
    g.opaque = YES;
    MTLPrimitiveAccelerationStructureDescriptor *d = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
    d.geometryDescriptors = @[g];
    cmd = [queue commandBuffer];
    id<MTLAccelerationStructure> blas = build(d);
    MTLAccelerationStructureInstanceDescriptor row = {0};
    row.transformationMatrix.columns[0].x = row.transformationMatrix.columns[1].y = row.transformationMatrix.columns[2].z = 1;
    row.options = MTLAccelerationStructureInstanceOptionDisableTriangleCulling;
    row.mask = mask;
    MTLInstanceAccelerationStructureDescriptor *i = [MTLInstanceAccelerationStructureDescriptor descriptor];
    i.instancedAccelerationStructures = @[blas];
    i.instanceCount = 1;
    i.instanceDescriptorBuffer = [mtl newBufferWithBytes:&row length:sizeof row options:MTLResourceStorageModeShared];
    id<MTLAccelerationStructure> tlas = build(i);
    finish();
    return @[tlas,blas];
}

static NSArray *planes(const float (*plane)[3], unsigned count, unsigned mask) {
    float xyz[2][6][3];
    for (unsigned i=0; i<count; ++i) {
        float a=plane[i][0]-plane[i][1]/2, b=plane[i][0]+plane[i][1]/2, z=plane[i][2];
        float quad[6][3] = {{a,-2,z},{b,-2,z},{a,2,z},{a,2,z},{b,-2,z},{b,2,z}};
        memcpy(xyz[i],quad,sizeof quad);
    }
    return mesh(xyz[0],2*count,mask);
}

static NSArray *blocker(float x, float width, float z, unsigned mask) {
    const float plane[1][3] = {{x,width,z}};
    return planes(plane,1,mask);
}

enum { WIDTH=96, HEIGHT=64, PLATFORM=256 };
static id<MTLTexture> texture(MTLPixelFormat format) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:WIDTH height:HEIGHT mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    return [mtl newTextureWithDescriptor:d];
}

static void frame(RenderTex *scene, RenderTex *depth, id<MTLBuffer> result, float eye) {
    ++frame_serial;
    simd_float4x4 vp = {.columns={{zoom,0,0,0},{0,zoom,0,0},{0,0,1,1},{-eye-zoom*origin,0,-.5,0}}};
    if (wall_view.columns[2].y) vp=wall_view;
    if (downward) vp.columns[2] *= -1;
    memcpy(G+PLATFORM+0x80,&vp,sizeof vp);
    cmd = [queue commandBuffer];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = scene->tex;
    p.colorAttachments[0].clearColor = MTLClearColorMake(depth->ms?.59:1,1,1,1);
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.depthAttachment.texture = depth->tex;
    p.depthAttachment.clearDepth = .9;
    p.depthAttachment.loadAction = MTLLoadActionClear;
    p.depthAttachment.storeAction = MTLStoreActionStore;
    [[cmd renderCommandEncoderWithDescriptor:p] endEncoding];
    if (depth_image) {
        id<MTLBlitCommandEncoder> b = [cmd blitCommandEncoder];
        [b copyFromBuffer:depth_image sourceOffset:0 sourceBytesPerRow:WIDTH*4 sourceBytesPerImage:WIDTH*HEIGHT*4
            sourceSize:MTLSizeMake(WIDTH,HEIGHT,1) toTexture:depth->tex destinationSlice:0 destinationLevel:0
            destinationOrigin:MTLOriginMake(0,0,0)];
        [b endEncoding];
    }
    CHECK(sun_post(scene,depth,surface,PLATFORM,dusk==2?(simd_float3){.14f,0,.99f}:dusk?(simd_float3){1,0,0}:downward?(simd_float3){.6,0,.8}:sun,.68f,lighting,0));
    id<MTLBlitCommandEncoder> b = [cmd blitCommandEncoder];
    [b copyFromTexture:scene->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
        sourceSize:MTLSizeMake(WIDTH,HEIGHT,1) toBuffer:result destinationOffset:0
        destinationBytesPerRow:WIDTH*4 destinationBytesPerImage:WIDTH*HEIGHT*4];
    [b endEncoding];
    finish();
}

static float pixel(id<MTLBuffer> result, unsigned x, unsigned y) {
    return ((const uint8_t *)result.contents)[(y*WIDTH+x)*4]/255.f;
}

static void foliage_fixture(int raw) {
    enum { columns=32, rows=16 };
    typedef struct { _Float16 direct, contact, depth, normal; } Sample;
    Sample input[rows][columns];
    for (unsigned y=0; y<rows; ++y) for (unsigned x=0; x<columns; ++x) {
        float z=x<16?4.f:8.f;
        float hard=x>=24?1024.f:0.f;
        float direct=x>=24?0.f:x>=16?1.f:(float)((x+y)&1u);
        input[y][x]=(Sample){direct,.375f,z,528.f+hard};
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
        width:columns height:rows mipmapped:NO];
    d.storageMode=MTLStorageModeShared;
    d.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> source=[mtl newTextureWithDescriptor:d];
    [source replaceRegion:MTLRegionMake2D(0,0,columns,rows) mipmapLevel:0 withBytes:input bytesPerRow:sizeof input[0]];
    id<MTLBuffer> result=[mtl newBufferWithLength:sizeof(input) options:MTLResourceStorageModeShared];
    foliage_mask=nil;
    cmd=[queue commandBuffer];
    id<MTLTexture> filtered=raw?source:sun_foliage_mask(source,1);
    id<MTLBlitCommandEncoder> blit=[cmd blitCommandEncoder];
    [blit copyFromTexture:filtered sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
        sourceSize:MTLSizeMake(columns,rows,1) toBuffer:result destinationOffset:0
        destinationBytesPerRow:sizeof input[0] destinationBytesPerImage:sizeof input];
    [blit endEncoding];
    finish();
    const Sample (*output)[columns]=result.contents;
    Sample foliage=output[4][4], step=output[4][16], hard=output[4][24];
    printf("foliage grid: direct %.5f contact %.5f depth step %.5f hard shadow %.5f\n",
        (double)foliage.direct,(double)foliage.contact,(double)step.direct,(double)hard.direct);
    CHECK(foliage.direct>.55f && foliage.direct<.59f);
    CHECK(foliage.contact==.375f && step.direct==1.f && hard.direct==0.f);
    foliage_mask=nil;
}

static void car_contact_fixture(int mode, int beam, float height) {
    static const char source[] =
        "struct In { float4 pos [[position]]; };\n"
        "struct Out { float4 c0 [[color(0)]]; };\n"
        "vertex In car_triangle(uint v [[vertex_id]]) {\n"
        "    return { float4(float2((v<<1)&2,v&2)*float2(2,-2)+float2(-1,1),0,1) };\n"
        "}\n"
        "static bool alpha_test(uint, float, float) { return true; }\n"
        "fragment Out sm_main(In pi [[stage_in]]) {\n"
        "    struct {uint alpha_func; float alpha_ref;} aux = {0,0};\n"
        "    Out o = { float4(0,0,0,.92f) };\n"
        "    if (aux.alpha_func && !alpha_test(aux.alpha_func, o.c0.w, aux.alpha_ref)) discard_fragment();\n"
        "    return { float4(o.c0.www,1) };\n"
        "}\n";
    NSError *error = nil;
    NSString *patched = car_shadow_source(source);
    if (!patched) { CHECK(patched); return; }
    id<MTLLibrary> library = pipeline_library_source(patched,"contact fixture",&error);
    if (!library) { NSLog(@"car contact library: %@",error); CHECK(library); return; }
    MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = [library newFunctionWithName:@"car_triangle"];
    desc.fragmentFunction = [library newFunctionWithName:@"sm_main"];
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    id<MTLRenderPipelineState> pipeline = [mtl newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!pipeline) { NSLog(@"car contact pipeline: %@",error); CHECK(pipeline); return; }
    NSArray *car = blocker(0,1,height,0x7f);
    id<MTLTexture> mask = texture(MTLPixelFormatRGBA8Unorm);
    id<MTLBuffer> readback = [mtl newBufferWithLength:WIDTH*HEIGHT*4 options:MTLResourceStorageModeShared];
    CarShadowParams params = {.inverse=matrix_identity_float4x4,
        .viewport={2.f/WIDTH,-2.f/HEIGHT,-1,1}, .control={mode==5?1:2,0,1,mode}};
    params.inverse.columns[0].x = 2;
    if (beam) {
        params.control.x = 0;
        params.beams[0][0] = (simd_float4){0,-4,.45f,1};
        params.beams[0][1] = (simd_float4){1,0,0,60};
        params.beams[0][2] = (simd_float4){0,0,1,.268f};
        params.beams[0][3] = (simd_float4){0,1,0,1};
    }
    cmd = [queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = mask;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [cmd renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:pipeline];
    [e useResource:car[1] usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
    [e setFragmentAccelerationStructure:car[0] atBufferIndex:19];
    [e setFragmentBytes:&params length:sizeof params atIndex:18];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    id<MTLBlitCommandEncoder> b = [cmd blitCommandEncoder];
    [b copyFromTexture:mask sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
             sourceSize:MTLSizeMake(WIDTH,HEIGHT,1) toBuffer:readback destinationOffset:0
        destinationBytesPerRow:WIDTH*4 destinationBytesPerImage:WIDTH*HEIGHT*4];
    [b endEncoding];
    finish();
    float under = pixel(readback,WIDTH/2,HEIGHT/2), beside = pixel(readback,WIDTH-2,HEIGHT/2);
    printf("car contact mode %d: under %.5f beside %.5f beam %d\n",mode,under,beside,beam);
    if (height > .5f) {
        CHECK(under > .01f && under < .35f);
        return;
    }
    if (!beam) printf("under/open %.5f (limit < .12)\n",1.f-under);
    CHECK((beam ? under>.20f && under<.65f : 1.f-under<.12f) && beside<.05f);
}

static float movement(RenderTex *scene, RenderTex *depth, id<MTLBuffer> result, const char *mode) {
    variant=mode;
    float previous[16]={0}, change=0;
    rt_sun_reset();
    for (unsigned t=0; t<42; ++t) {
        frame(scene,depth,result,.028f*sinf(t*.27f));
        for (unsigned i=0; i<16; ++i) {
            float now = pixel(result,26+(i%4),22+i/4);
            if (t>=10) change+=fabsf(now-previous[i]);
            previous[i]=now;
        }
    }
    return change/(32*16);
}

// Vertical wall ending at the centre of column 48. One sample each of .38 wall and .80 sky.
static id<MTLTexture> edge_depth(void) {
    MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
        width:WIDTH height:HEIGHT mipmapped:NO];
    d.textureType=MTLTextureType2DMultisample;
    d.sampleCount=2;
    d.storageMode=MTLStorageModePrivate;
    d.usage=MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget;
    id<MTLTexture> z=[mtl newTextureWithDescriptor:d];
    NSString *src=@"#include <metal_stdlib>\nusing namespace metal;\n"
        "vertex float4 vs(uint v[[vertex_id]]) {return float4(1.f/96-(v==1?4:0),v==2?3:-1,.9,1);}";
    NSError *error=nil;
    id<MTLLibrary> lib=[mtl newLibraryWithSource:src options:nil error:&error];
    MTLRenderPipelineDescriptor *pipe=[MTLRenderPipelineDescriptor new];
    pipe.vertexFunction=[lib newFunctionWithName:@"vs"];
    pipe.rasterSampleCount=2;
    pipe.depthAttachmentPixelFormat=d.pixelFormat;
    id<MTLRenderPipelineState> ps=[mtl newRenderPipelineStateWithDescriptor:pipe error:&error];
    MTLDepthStencilDescriptor *ds=[MTLDepthStencilDescriptor new];
    ds.depthWriteEnabled=YES;
    MTLRenderPassDescriptor *pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.depthAttachment.texture=z;
    pass.depthAttachment.loadAction=MTLLoadActionClear;
    pass.depthAttachment.clearDepth=1;
    pass.depthAttachment.storeAction=MTLStoreActionStore;
    cmd=[queue commandBuffer];
    id<MTLRenderCommandEncoder> e=[cmd renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:ps];
    [e setDepthStencilState:[mtl newDepthStencilStateWithDescriptor:ds]];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    finish();
    return z;
}

static void shadow_edges(RenderTex *scene, RenderTex *depth, id<MTLBuffer> result) {
    SunLighting terms={{0,0,0},{1,1,1}};
    lighting=&terms;
    variant=NULL;
    world_scene=blocker(100,1,3,0xff);
    vehicle_scene=blocker(0,2,4.6,0xbf);
    float last[16],change=0;
    for(int i=0;i<=32;i++) {
        frame(scene,depth,result,0);
        for(int j=0;j<16;j++) {
            float a=pixel(result,57,24+j);
            if(i) change+=fabsf(a-last[j]);
            last[j]=a;
        }
    }
    change/=512;
    printf("parked contact change %.5f\n",change);
    CHECK(change<=.01f);

    terms=(SunLighting){{1,1,1},{.288f,.288f,.288f}};
    vehicle_scene=blocker(100,1,3,0xff);
    world_scene=blocker(1,12,2,0xff);
    depth->ms=edge_depth();
    frame(scene,depth,result,0);
    float error=fabsf(pixel(result,48,32)-(.8f+.38f*.5f)*.5f);
    printf("2x wall against sky error %.5f\n",error);
    CHECK(error<.1f);
    depth->ms=nil;

    world_scene=blocker(100,1,3,0xff);
    terms=(SunLighting){{1,1,1},{0,0,0}};
    lighting=&terms;
    zoom=24;
    int width[2]={0};
    for(int i=0;i<2;i++) {
        float gap=i?2.f:.4f;
        vehicle_scene=blocker(.5f+.75f*(gap-.035f),1,5-gap,0xff);
        frame(scene,depth,result,0);
        for(int x=32;x<64;x++) {
            float a=pixel(result,x,32);
            width[i]+=a>.39f && a<.93f;
        }
    }
    printf("vehicle 10-90 ramp %d to %d pixels\n",width[0],width[1]);
    CHECK(width[0]>=2 && width[0]<=4 && width[1]>width[0]);
    zoom=1;

    vehicle_scene=blocker(100,1,3,0xff);
    depth_image=[mtl newBufferWithLength:WIDTH*HEIGHT*4 options:MTLResourceStorageModeShared];
    int dark=0;
    for(int i=0;i<16;i++) {
        float c=cosf(i*.39f),s=sinf(i*.39f),w=-500*c-4550*s;
        wall_view=(simd_float4x4){.columns={{-s,0,c,c},{c,0,s,s},{0,1,0,0},
            {500*s-4550*c,0,w-.5f,w}}};
        sun=(simd_float3){-c,-s,0};
        float x=500+160*c,y=4550+160*s;
        float a=x-400*s,b=y+400*c,h=x+400*s,k=y-400*c;
        float wall[6][3]={{a,b,-400},{h,k,-400},{a,b,400},{a,b,400},{h,k,-400},{h,k,400}};
        world_scene=mesh(wall,2,0xff);
        for(int j=0;j<WIDTH*HEIGHT;j++) ((float *)depth_image.contents)[j]=1-.5f/160;
        frame(scene,depth,result,0);
        for(int j=0;j<WIDTH*HEIGHT;j++) dark+=pixel(result,j%WIDTH,j/WIDTH)<.93f;
    }
    printf("far wall dark pixels %d across 16 headings\n",dark);
    CHECK(!dark);
    depth_image=nil;
    lighting=NULL;
}

int main(int argc, char **argv) { @autoreleasepool {
    mtl = MTLCreateSystemDefaultDevice();
    if (!mtl.supportsRaytracingFromRender) {
        puts("SKIP: GPU proof requires the offline GPU runner");
        return 3;
    }
    CHECK(rt_sun_requested());                 // Most Wanted default On (owner 12-05); the fixture builds MW
    queue = [mtl newCommandQueue];
    const char *look = getenv("BOOT_DIAG_LOOK_AB");
    car_shadow_roll = !look || strcmp(look,"rollbaseline") != 0;
    if (argc > 1 && atoi(argv[1]) == 4) {
        foliage_fixture(1);
        return failures != 0;
    }
    car_contact_fixture(argc > 1 ? atoi(argv[1]) : 1,0,.26f);
    car_contact_fixture(argc > 1 ? atoi(argv[1]) : 1,0,.59f);
    if (argc > 1) return failures != 0;
    car_contact_fixture(1,1,.26f);
    G = calloc(1,1024);
    float_scene_on = 1;
    rt_sun_warm();
    if (!trace_pipelines[0]) return 1;
    const MTLPixelFormat scene_formats[] = {MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA16Float};
    unsigned ready = 0;
    for (unsigned i = 0; i < 2; ++i) {
        id state = apply_pipelines[@((scene_formats[i] << 10) | (1 << 2))];
        ready += state && state != NSNull.null;
    }
    printf("sun composite: %u/2 scene pipelines ready before first draw\n",ready);
    CHECK(ready == 2);
    world_scene = blocker(-1.7,1.6,4.60,0xff);
    vehicle_scene = blocker(2,1,3,0xff);
    RenderTex scene={.tex=texture(MTLPixelFormatRGBA8Unorm)}, depth={.tex=texture(MTLPixelFormatDepth32Float)};
    id<MTLBuffer> result = [mtl newBufferWithLength:WIDTH*HEIGHT*4 options:MTLResourceStorageModeShared];
    for (unsigned i=0; i<32; ++i) frame(&scene,&depth,result,0);
    float world=pixel(result,27,32), vehicle=pixel(result,53,32), clear=pixel(result,72,32);
    variant="rtsunopen";
    frame(&scene,&depth,result,0);
    float broken_world=pixel(result,27,32), broken_vehicle=pixel(result,53,32);
    printf("directional: world %.5f vehicle %.5f clear %.5f; casters removed %.5f %.5f\n",
           world,vehicle,clear,broken_world,broken_vehicle);
    CHECK(clear>.99f && world<.28f && vehicle<.4f);
    CHECK(broken_world>.99f && broken_vehicle>.99f);
    // Fill the static history while the vehicle shadows the road, then move
    // the vehicle clear. The vacated road must be lit on the very next frame.
    NSArray *casters = vehicle_scene;
    variant = NULL;
    for (unsigned i=0; i<16; ++i) frame(&scene,&depth,result,0);
    vehicle_scene = blocker(100,1,3,0xff);
    frame(&scene,&depth,result,0);
    float vacated = pixel(result,53,32);
    printf("road after moving caster: %.5f\n",vacated);
    CHECK(vacated>.95f);

    // The receiver under both shadows is itself a vehicle surface. Its contact
    // term and vehicle casters have no usable history once the vehicle moves.
    const float body[2][3] = {{2,1,3},{-.75f,4.5f,5}};
    vehicle_scene = planes(body,2,0xff);
    rt_sun_reset();
    variant = NULL;
    for (unsigned i=0; i<32; ++i) frame(&scene,&depth,result,0);
    float body_world=pixel(result,27,32), body_vehicle=pixel(result,53,32);
    printf("vehicle receiver: world caster %.5f vehicle caster %.5f\n",body_world,body_vehicle);
    CHECK(body_world>.30f && body_world<.34f && body_vehicle>.99f);

    // A caster 100 m up the light softens over 1.2 m on the body. One fixed ray gives a hard edge.
    NSArray *near_casters = world_scene;
    world_scene = blocker(68,16,-75,0xff);
    vehicle_scene = planes((const float[1][3]){{-40,80,5}},1,0xff);
    rt_sun_reset();
    frame(&scene,&depth,result,0);
    unsigned soft=0; float body_dark=1, body_lit=0;
    for (unsigned x=4; x<WIDTH-4; ++x) {
        float v=pixel(result,x,32);
        body_dark=fminf(body_dark,v); body_lit=fmaxf(body_lit,v);
        soft+=v>.40f && v<.94f;
    }
    printf("vehicle receiver penumbra: %u partial pixels, %.5f to %.5f\n",soft,body_dark,body_lit);
    CHECK(body_dark<.34f && body_lit>.99f);
    CHECK(soft>=4);
    world_scene = near_casters;
    vehicle_scene = casters;
    float smooth=movement(&scene,&depth,result,NULL), raw=movement(&scene,&depth,result,"rtsunraw");
    printf("contact motion mean absolute change: history %.6f raw %.6f\n",smooth,raw);
    CHECK(raw>.005f && smooth<.70f*raw);

    sun_make_shaders(1);
    sun_make_shaders(2);
    foliage_fixture(0);
    CHECK(trace_pipelines[1] && trace_pipelines[2]);
    MTLTextureDescriptor *coverage = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:GBUFFER_FORMAT
        width:WIDTH height:HEIGHT mipmapped:NO];
    coverage.usage = MTLTextureUsageShaderRead;
    surface = [mtl newTextureWithDescriptor:coverage];
    uint32_t samples[HEIGHT][WIDTH][2];
    memset(samples,0,sizeof samples);
    for (unsigned y=0; y<HEIGHT; ++y) for (unsigned x=40; x<WIDTH; ++x) samples[y][x][1]=1u<<8;
    [surface replaceRegion:MTLRegionMake2D(0,0,WIDTH,HEIGHT) mipmapLevel:0 withBytes:samples bytesPerRow:sizeof samples[0]];
    variant=NULL;
    frame(&scene,&depth,result,0);
    float sky=pixel(result,27,32), ground=pixel(result,53,32);
    printf("receiver coverage: sky %.5f ground %.5f; depth-only sky %.5f\n",sky,ground,world);
    CHECK(sky>.99f && ground<.4f);

    const SunLighting daylight = {.direct={.5f,.5f,.5f},.ambient={.6f,.6f,.6f}};
    const SunLighting overcast = {.direct={.075f,.075f,.075f},.ambient={.6f,.6f,.6f}};
    lighting=&daylight;
    frame(&scene,&depth,result,0);
    float lit=pixel(result,72,32), shade=pixel(result,53,32);
    lighting=&overcast;
    frame(&scene,&depth,result,0);
    float overcast_shade=pixel(result,53,32);
    variant="rtsunlegacy";
    frame(&scene,&depth,result,0);
    float legacy_shade=pixel(result,53,32);
    printf("forward terms: lit %.5f daylight shade %.5f overcast shade %.5f legacy %.5f\n",
           lit,shade,overcast_shade,legacy_shade);
    CHECK(lit>.97f && fabsf(shade-.60f)<.02f && fabsf(overcast_shade-.909f)<.02f);
    CHECK(legacy_shade<.4f);

    // Both receiver classes see each blocker. Only the car row should
    // ignore the vehicle blocker.
    for (unsigned y=0; y<HEIGHT; ++y) for (unsigned x=0; x<WIDTH; ++x)
        samples[y][x][1]=(y<HEIGHT/2?2u:1u)<<8;
    [surface replaceRegion:MTLRegionMake2D(0,0,WIDTH,HEIGHT) mipmapLevel:0 withBytes:samples bytesPerRow:sizeof samples[0]];
    lighting=NULL;
    variant=NULL;
    rt_sun_reset();
    frame(&scene,&depth,result,0);
    float tagged_world=pixel(result,27,24), tagged_vehicle=pixel(result,53,24);
    float road_vehicle=pixel(result,53,40);
    variant="rtsunnobody";
    frame(&scene,&depth,result,0);
    float unclassified=pixel(result,53,24);
    printf("side-buffer car receiver: world caster %.5f vehicle caster %.5f; road %.5f, car without class %.5f\n",
           tagged_world,tagged_vehicle,road_vehicle,unclassified);
    CHECK(tagged_world>.30f && tagged_world<.34f && tagged_vehicle>.99f);
    CHECK(road_vehicle<.4f && unclassified<.4f);

    variant=NULL;
    surface=nil;
    world_scene=blocker(-1.7,1.6,4.60,RT_WORLD_PROXY_MASK);
    frame(&scene,&depth,result,0);
    float local=pixel(result,27,32);
    variant="rtsunpan";
    frame(&scene,&depth,result,0);
    float panorama=pixel(result,27,32);
    printf("panorama witness: directional mask %.5f legacy full mask %.5f\n",local,panorama);
    CHECK(local>.99f && panorama<.4f);

    // Crease: two faces at right angles meet in a ridge toward the eye
    // (Z=4+|Y|), both inside one world shadow, seen through a narrow lens.
    world_scene=blocker(1,12,2,0xff);
    vehicle_scene=blocker(100,1,3,0xff);
    variant=NULL;
    zoom=8;
    depth_image=[mtl newBufferWithLength:WIDTH*HEIGHT*4 options:MTLResourceStorageModeShared];
    float *zbuf=depth_image.contents;
    for (unsigned y=0; y<HEIGHT; ++y) for (unsigned x=0; x<WIDTH; ++x) {
        float a=fabsf(1-(y+.5f)/(HEIGHT/2))/zoom, Z=4/(1-a);
        zbuf[y*WIDTH+x]=(Z-.5f)/Z;
    }
    rt_sun_reset();
    for (unsigned i=0; i<32; ++i) frame(&scene,&depth,result,0);
    float ridge=0, ridge_face=pixel(result,48,20);
    for (unsigned x=8; x<88; ++x) ridge=fmaxf(ridge,fmaxf(pixel(result,x,31),pixel(result,x,32)));
    // A vehicle surface folds across the terminator (faces Z=4-X and Z=4-1.8X,
    // light cosines +.14 and -.14, 16 degrees apart) inside a world shadow.
    const float slope[2]={-1,-1.8f};
    float body_tris[4][3][3];
    for (unsigned f=0; f<2; ++f) {
        float x0=f?0:-1, x1=f?1:0, z0=4+slope[f]*x0, z1=4+slope[f]*x1;
        float quad[2][3][3]={{{x0,-1,z0},{x1,-1,z1},{x0,1,z0}},{{x0,1,z0},{x1,-1,z1},{x1,1,z1}}};
        memcpy(body_tris[2*f],quad,sizeof quad);
    }
    vehicle_scene=mesh(body_tris[0],4,0xff);
    for (unsigned y=0; y<HEIGHT; ++y) for (unsigned x=0; x<WIDTH; ++x) {
        float a=((x+.5f)/(WIDTH/2)-1)/zoom, Z=4/(1-slope[a>0]*a);
        zbuf[y*WIDTH+x]=(Z-.5f)/Z;
    }
    rt_sun_reset();
    for (unsigned i=0; i<32; ++i) frame(&scene,&depth,result,0);
    float fold_face=pixel(result,20,32), fold=0;
    for (unsigned x=40; x<48; ++x) fold=fmaxf(fold,pixel(result,x,32));
    printf("crease in world shade: ridge %.5f face %.5f; terminator fold %.5f face %.5f\n",ridge,ridge_face,fold,fold_face);
    CHECK(ridge<ridge_face+.04f && fold<fold_face+.04f);
    depth_image=nil;
    // Far from the world origin: a face tilted a little from the eye (Z=5+.3X+.2Y,
    // 0.8 mm between pixels) inside a world shadow reads the same 4 km out as at the origin.
    zoom=128;
    depth_image=[mtl newBufferWithLength:WIDTH*HEIGHT*4 options:MTLResourceStorageModeShared];
    zbuf=depth_image.contents;
    for (unsigned y=0; y<HEIGHT; ++y) for (unsigned x=0; x<WIDTH; ++x) {
        float a=((x+.5f)/(WIDTH/2)-1)/zoom, b=(1-(y+.5f)/(HEIGHT/2))/zoom, Z=5/(1-.3f*a-.2f*b);
        zbuf[y*WIDTH+x]=(Z-.5f)/Z;
    }
    float flat[2];
    for (unsigned far=0; far<2; ++far) {
        origin=far?4000:0;
        world_scene=blocker(1+origin,12,2,0xff);
        rt_sun_reset();
        for (unsigned i=0; i<32; ++i) frame(&scene,&depth,result,0);
        flat[far]=0;
        for (unsigned y=2; y<HEIGHT-2; ++y) for (unsigned x=2; x<WIDTH-2; ++x) flat[far]=fmaxf(flat[far],pixel(result,x,y));
    }
    printf("flat face in world shade: brightest pixel at the origin %.5f, 4 km out %.5f\n",flat[0],flat[1]);
    CHECK(flat[1]<flat[0]+.04f);
    depth_image=nil;
    origin=0;
    // Project a caster two metres above the road. Count partial coverage at
    // a magnification where the original point light spans just one grid cell.
    world_scene=blocker(100,1,2,0xff);
    vehicle_scene=blocker(2,1,3,0xbf);
    zoom=12;
    int partial[2]={0};
    for (int on=0;on<2;++on) {
        player=(simd_float4){2,0,3,on};
        frame(&scene,&depth,result,0);
        for(unsigned x=0;x<WIDTH;++x) {
            float v=pixel(result,x,32);
            partial[on]+=v>.36f && v<.96f;
        }
        CHECK(pixel(result,80,32)<.4f && pixel(result,10,32)>.98f);
    }
    printf("airborne edge pixels old %d new %d\n",partial[0],partial[1]);
    CHECK(partial[1]>partial[0]+2);

    // Same caster, but the player's lower face now lies on the receiver.
    // Offset it sideways so the contact footprint misses the scan line.
    player=(simd_float4){2,2,5,1};
    frame(&scene,&depth,result,0);
    int grounded=0;
    for(unsigned x=0;x<WIDTH;++x) {
        float v=pixel(result,x,32);
        grounded+=v>.36f && v<.96f;
    }
    printf("grounded partial pixels %d vs filter %d\n",grounded,partial[0]);
    CHECK(grounded==partial[0]);

    // No strip is submitted. A 10 cm raised strip crosses the road beneath
    // the car. In shade, even a frame without direct light needs contact.
    downward=1;
    zoom=4;
    depth_image=[mtl newBufferWithLength:WIDTH*HEIGHT*4 options:MTLResourceStorageModeShared];
    zbuf=depth_image.contents;
    for(int y=0;y<HEIGHT;++y) for(int x=0;x<WIDTH;++x)
        zbuf[y*WIDTH+x]=1.f-.5f/(x>=42 && x<54 ? 4.9f : 5.f);
    vehicle_scene=blocker(0,1.8f,-4.68f,0xbf);
    float kerb[2],road[2];
    variant="rtsuncontact";
    for(int on=0;on<2;++on) {
        player=(simd_float4){0,0,-4.94f,on};
        frame(&scene,&depth,result,0);
        kerb[on]=pixel(result,48,32);
        road[on]=pixel(result,36,32);
    }
    printf("kerb %.4f -> %.4f road without strip %.4f -> %.4f\n",kerb[0],kerb[1],road[0],road[1]);
    CHECK(kerb[0]>.5f && kerb[1]<.15f);
    CHECK(road[0]>.5f && road[1]<.15f);
    CHECK(fabsf(kerb[1]-road[1])<.05f);
    vehicle_scene=blocker(100,1,-2,0xbf);
    player.x=2.05f;
    frame(&scene,&depth,result,0);
    float bumper=pixel(result,48,32);
    printf("bumper %.4f\n",bumper);
    CHECK(bumper>.85f);
    vehicle_scene=blocker(0,1.8f,-4.68f,0xbf);
    player=(simd_float4){0,0,-4.25f,1};
    frame(&scene,&depth,result,0);
    float landing=pixel(result,48,32);
    player.z=-3.5f;
    frame(&scene,&depth,result,0);
    float flight=pixel(result,48,32);
    printf("flight %.4f landing %.4f grounded %.4f\n",flight,landing,kerb[1]);
    CHECK(flight>landing+.1f && landing>kerb[1]+.1f);
    // An airborne car blocks sky even with zero direct light. Remove the
    // mesh so the old short contact ray cannot masquerade as sky occlusion.
    vehicle_scene=blocker(100,1,-2,0xbf);
    player=(simd_float4){0,0,-.9f,0};
    frame(&scene,&depth,result,0);
    float open_sky=pixel(result,48,32);
    player.w=1;
    frame(&scene,&depth,result,0);
    float blocked_sky=pixel(result,48,32);
    printf("sky at 4 m %.4f -> %.4f\n",open_sky,blocked_sky);
    CHECK(blocked_sky<open_sky-.03f && blocked_sky>open_sky-.15f);
    // With the player away, a rival still blocks sky at the horizon.
    // No strip, direct light or mesh contact can darken this receiver.
    player=(simd_float4){10,0,-4.94f,1};
    lighting=&daylight;
    dusk=1;
    frame(&scene,&depth,result,0);
    float rival=pixel(result,36,32);
    printf("dusk rival %.4f\n",rival);
    CHECK(rival<.4f);
    // Moon or shaded noon: the light is high and gives this road nothing. The sky the car blocks is the same as at
    // dusk (it was dropped above 43 degrees, which left cars floating at night). Half of it is blocked at the bumper.
    const SunLighting moonlit={.direct={0,0,0},.ambient={.6f,.6f,.6f}};
    float high[3];
    lighting=&moonlit; dusk=2;
    frame(&scene,&depth,result,0); high[0]=pixel(result,36,32);
    CarGround upright=rolled_rival;
    rolled_rival.center.x=100.f;
    frame(&scene,&depth,result,0); high[2]=pixel(result,36,32);
    rolled_rival=upright;
    variant="contactlow"; frame(&scene,&depth,result,0); high[1]=pixel(result,36,32); variant="rtsuncontact";
    printf("high light rival %.4f, only at low sun %.4f, no car %.4f\n",high[0],high[1],high[2]);
    CHECK(high[0]<.4f && high[1]>.9f && high[2]>.9f);
    // The same by day. In the shade of a wall the road has sky light only, so the car darkens it by the same share as
    // under the moon. In the sun the direct light stays whole: only the sky's part goes.
    float day[4];
    lighting=&daylight; variant=NULL;
    frame(&scene,&depth,result,0); day[0]=pixel(result,36,32);
    world_scene=blocker(0,12,-1,0xff);
    frame(&scene,&depth,result,0); day[1]=pixel(result,36,32);
    rolled_rival.center.x=100.f;
    frame(&scene,&depth,result,0); day[3]=pixel(result,36,32);
    world_scene=blocker(100,1,2,0xff);
    frame(&scene,&depth,result,0); day[2]=pixel(result,36,32);
    rolled_rival=upright; variant="rtsuncontact";
    printf("day rival: sun %.4f of %.4f, shade %.4f of %.4f\n",day[0],day[2],day[1],day[3]);
    CHECK(day[3]<day[2]-.2f && fabsf(day[1]/day[3]-high[0]/high[2])<.03f);
    CHECK(day[0]>day[2]-day[3]);
    lighting=&daylight; dusk=1;
    // Flat road, no mesh or decal. Roll about -Y. Move the two probes
    // over the same receiver so raster phase and clearance are identical.
    depth_image=nil;
    for (int angle=0; angle<=180; angle+=45) {
        float s=sinf(angle*M_PI/180), c=cosf(angle*M_PI/180);
        for (int h=0; h<3; ++h) {
            float lift=h==0 ? 0 : h==1 ? .3f : 1.f;
            int dark[2];
            for (int side=0; side<2; ++side) {
                float x=angle==90 ? (side ? .55f : -.625f) :
                    (side ? .7f : -.7f)*c - (angle>90 ? 1.25f*s : 0);
                float z=lift+.9f*s+1.25f*fmaxf(-c,0);
                rolled_rival=(CarGround){{-x,0,z-5,angle ? 2.25f : 1},{0,-1,0,2},{c,0,s,.9f}};
                frame(&scene,&depth,result,0);
                dark[side]=255-lroundf(127.5f*(pixel(result,47,32)+pixel(result,48,32)));
            }
            printf("roll %d lift %.1f near %d far %d\n",angle,lift,dark[0],dark[1]);
            if (angle==90 && !h) CHECK(dark[0]>dark[1]+50);
        }
    }
    dusk=0;
    lighting=NULL;
    player=(simd_float4){0};
    zoom=1;
    downward=0;
    depth_image=nil;
    shadow_edges(&scene,&depth,result);
    free(G);
    return failures!=0;
} }

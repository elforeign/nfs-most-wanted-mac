// Real Metal traversal: both adapters/direct/recorded 0/256 wrong second-frame
// bits; frozen old instance transform 16/256. First frame: 16 hits, 0/256 wrong.
// Headlight at 10 m beside a wall: minimum 0.000 with reflection/panorama casters, 1.000 filtered. Wall leakage 0.000.
#include <time.h>
#define RT_SCENE_TEST 1
#include "render_thread.m"
#ifndef RT_SCENE_SOURCE
#define RT_SCENE_SOURCE "rt_scene.m"
#endif
#include RT_SCENE_SOURCE
#include "rt_world.m"
#include "rt_vehicles.m"
#if NFS_GAME == NFS_GAME_MW
#include "rt_shadow_msl.h"
#endif

int rt_sun_requested(void) { return 0; }

#ifndef RT_SCENE_BOUNCE_FIXTURE
int postfx_look_variant(const char *s) { return 0; }
int rt_bounce_enabled(void) { return 0; }
uint32_t rt_bounce_pack_rgb(const float v[3]) { abort(); }
uint32_t rt_bounce_texture_average(uint32_t f, unsigned w, unsigned h, const void *data, size_t size) { abort(); }
#endif

id<MTLDevice> mtl;
id<MTLCommandQueue> queue;
Device dev;
uint8_t *G;
int diag_on;
int rt_path_requested(void) { return 0; }
int rt_path_materials(void) { return 0; }
RenderTex *gpu_tex(Obj *texture) { (void)texture; abort(); }
#if NFS_GAME == NFS_GAME_MW
int rt_gi_requested(void) { return 0; }
int rt_shadow_requested(void) { return 0; }
int night_lamps_fixture_name(const void *name, size_t size) { abort(); }
#endif
const char *diag_dir;
uint64_t host_ticks(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
void diag_event(const char *fmt, ...) { (void)fmt; }
int is_dxt(uint32_t format) { return (format&0xffffffu) == 0x545844u; }
static Obj objects[5];
Obj *obj(uint32_t address) {
    for (unsigned i=0;i<5;++i) if (objects[i].guest==address && address) return &objects[i];
    return NULL;
}
static unsigned checks, failures;
#define CHECK(x) do { ++checks; if (!(x)) { ++failures; fprintf(stderr,"FAIL %d: %s\n",__LINE__,#x); } } while (0)

static void identity(float *m) { for (int i=0;i<16;++i) m[i]=i%5==0; }
static uint32_t platform;
static float initial_world[16];
static void upload_world(const float *w, const float *vp) {
    for (int i=0;i<4;++i) for (int j=0;j<4;++j) {
        dev.vsc[j][i]=0;
        for (int k=0;k<4;++k) dev.vsc[j][i]+=w[4*i+k]*vp[4*k+j];
    }
}
static void constants(float x) {
    float w[16]; memcpy(w,initial_world,sizeof w); w[12]=x;
    upload_world(w,(const float *)(G+platform+0x80));
}

// Full inverse: 8683.465 mm worst, affine solve: 0.692 mm. Both accepted 864/864.
static void chase_placements(void) {
    double worst=0;
    unsigned dropped=0, total=0;
    RTSceneView view={0};
    float w[16], got[16];
    identity(w);
    w[0]=w[5]=.8f; w[1]=.6f; w[4]=-.6f;
    // 1.6 m above the road, pitched down, near .5 m and far 10 km.
    const float q=10000.f/9999.5f, p=.08f, h=sqrtf(1-p*p);
    for (int r=500;r<=6000;r+=500) for (int n=0;n<72;++n) {
        float a=n*.08726646f, c=cosf(a), s=sinf(a);
        float x=.8f*r, y=.6f*r, z=61.6f;
        float d=(x*c+y*s)*h-z*p;
        float vp[16]={-s,2*p*c,q*h*c,h*c, c,2*p*s,q*h*s,h*s,
                      0,2*h,-q*p,-p, x*s-y*c,-2*((x*c+y*s)*p+z*h),-q*(d+.5f),-d};
        memcpy(view.vp,vp,sizeof vp);
        w[12]=x+40*c; w[13]=y+40*s; w[14]=60;
        upload_world(w,vp);
        ++total;
        if (!world_matrix(&view,got)) { ++dropped; continue; }
        double error=0;
        for (int j=12;j<15;++j) error+=pow((double)got[j]-w[j],2);
        worst=fmax(worst,1000*sqrt(error));
    }
    printf("RT placement %.3f mm bad_transform=%u/%u\n",worst,dropped,total);
    CHECK(worst<5 && !dropped);
    w[3]=.1f; upload_world(w,view.vp);
    CHECK(!world_matrix(&view,got));
    w[3]=0; w[10]=0; upload_world(w,view.vp);
    CHECK(!world_matrix(&view,got));
    identity(view.vp);
    w[10]=1; upload_world(w,view.vp);
    CHECK(world_matrix(&view,got) && got[14]==60);
    view.vp[10]=0;
    CHECK(!world_matrix(&view,got));
}
static RTSceneElement position={.type=2};
static RTSceneDraw draw;
static uint64_t fixture_shader;
static void setup(void) {
    memset(&dev,0,sizeof dev); memset(objects,0,sizeof objects);
    objects[0]=(Obj){.kind=K_VB,.guest=0x1000,.resource_id=1,.mem={0x10000},.size=128,.buffer_generation=2};
    objects[1]=(Obj){.kind=K_IB,.guest=0x1100,.resource_id=2,.mem={0x20000},.size=12,.fmt=101,.buffer_generation=2};
    objects[2]=(Obj){.kind=K_SURFACE,.guest=0x1200,.resource_id=3};
    objects[3]=(Obj){.kind=K_SURFACE,.guest=0x1300,.resource_id=4};
    objects[4]=(Obj){.kind=K_DECL,.guest=0x1400,.resource_id=5};
    dev.stream[0]=0x1000; dev.stream_stride[0]=12; dev.stream_freq[0]=1;
    dev.indices=0x1100; dev.decl=0x1400; dev.rt[0]=0x1200; dev.ds=0x1300;
    dev.rs[7]=dev.rs[14]=dev.rs[168]=dev.rs[22]=1;
    platform=0x30000;
#if NFS_GAME == NFS_GAME_PRIVATE
    rt_scene_fixture_camera(platform);
#else
    M32(0x00925E90u)=6; M32(0x00982A20u)=0x40000;
    M32(0x40000)=0; M32(0x40004)=1; M32(0x00919650u+0x60)=0x40000; M32(0x00919650u)=platform;
#endif
    // Asymmetric perspective and inverted Y exercise matrix packing and clip
    // handedness independently of the simple world-space ray oracle.
    const float vp[16]={1.3f,0,0,0, 0,-0.7f,0,0, .2f,.3f,1.01f,1, .15f,-.4f,-.1f,0};
    memcpy(G+platform+0x80,vp,sizeof vp);
    const float w[16]={0,2,0,0, -1,0,0,0, 0,0,-1,0, 0,0,0,1};
    memcpy(initial_world,w,sizeof w); constants(0);
    // Local quad becomes [-2,2]^2 at world z=0 after the nontrivial world pose.
    const float points[12]={-1,-2,0, 1,-2,0, 1,2,0, -1,2,0};
    const uint16_t indices[6]={0,1,2,0,2,3};
    memcpy(G+objects[0].mem[0],points,sizeof points); memcpy(G+objects[1].mem[0],indices,sizeof indices);
    position=(RTSceneElement){.type=2};
    draw=(RTSceneDraw){.type=4,.prims=2,.indexed=1,.elements=&position,.element_count=1,.shader=fixture_shader};
}

static int off(void) {
    chase_placements();
    // Invalid draw/command/device arguments must never be inspected when Off.
    for (int i=0;i<1000;++i) { rt_scene_capture(NULL); rt_scene_flush(nil); rt_scene_forget(1); rt_scene_reset(); }
    CHECK(!cache && !packets && !placements && !last_tlas && !last_blas && !timings);
    RTSceneStats zero={0}, s=rt_scene_stats(); CHECK(!memcmp(&zero,&s,sizeof s));
    CHECK(!rt_vehicles_enabled() && !geometry_cache && !rt_vehicles_tlas());
    printf("OFF calls=4000 scene_allocations=0 encodes=0 failures=%u\n",failures);
    return failures!=0;
}

static void packing(void) {
    setup(); rt_scene_reset();
    // Actual indices, signed base and stream/element offsets determine bounds.
    float original[12]; memcpy(original,G+objects[0].mem[0],sizeof original);
    dev.stream_off[0]=8; dev.stream_stride[0]=20; position.offset=4;
    for (int i=0;i<4;++i) memcpy(G+objects[0].mem[0]+12+i*20,original+3*i,12);
    uint16_t idx[6]={2,3,4,2,4,5}; memcpy(G+objects[1].mem[0],idx,sizeof idx);
    draw.base_vertex=-2;
    RTSceneGeometry *g=geometry(&draw,&position); CHECK(g);
    CHECK(g->positions.length==sizeof original && !memcmp(g->positions.contents,original,sizeof original));
    const uint32_t expected[6]={0,1,2,0,2,3};
    CHECK(g->indices.length==sizeof expected && !memcmp(g->indices.contents,expected,sizeof expected));
    CHECK(geometry(&draw,&position)==g);
    ++objects[0].buffer_generation; CHECK(geometry(&draw,&position)!=g);
    objects[0].resource_id=6; CHECK(geometry(&draw,&position)->key.vb==6);
    CHECK(cache.count==3); rt_scene_forget(6); CHECK(cache.count==2);
    // UInt32, alternating strip winding, fan expansion and degenerates.
    objects[1].fmt=102; objects[1].size=24;
    uint32_t wide[6]={2,3,4,5,5,5}; memcpy(G+objects[1].mem[0],wide,sizeof wide);
    ++objects[1].buffer_generation; draw.type=5;
    g=geometry(&draw,&position); const uint32_t strip[6]={0,1,2,2,1,3};
    CHECK(g && g->indices.length==sizeof strip && !memcmp(g->indices.contents,strip,sizeof strip));
    draw.type=6; g=geometry(&draw,&position); const uint32_t fan[6]={0,1,2,0,2,3};
    CHECK(g && !memcmp(g->indices.contents,fan,sizeof fan));
    draw.type=4; g=geometry(&draw,&position); CHECK(g && g->indices.length==12);
    draw.base_vertex=-3; CHECK(!geometry(&draw,&position)); draw.base_vertex=-2;
    objects[0].size=40; ++objects[0].buffer_generation;
    CHECK(!geometry(&draw,&position)); objects[0].size=128;
    objects[0].kind=K_TEXTURE; CHECK(!geometry(&draw,&position)); objects[0].kind=K_VB;
    draw.start=UINT32_MAX; CHECK(!geometry(&draw,&position)); draw.start=0;
    draw.type=2; CHECK(!geometry(&draw,&position));
    draw.type=4; draw.base_vertex=1; position.offset=0;
    uint32_t overflow[6]={UINT32_MAX-2,UINT32_MAX-1,UINT32_MAX,UINT32_MAX-2,UINT32_MAX,UINT32_MAX-1};
    memcpy(G+objects[1].mem[0],overflow,sizeof overflow); ++objects[1].buffer_generation;
    objects[0].size=UINT32_MAX; dev.stream_off[0]=dev.stream_stride[0]=UINT32_MAX;
    CHECK(!geometry(&draw,&position)); // the unchecked end address would wrap to 11
    setup(); rt_scene_reset();
    draw.up_vertices=objects[0].mem[0]; draw.up_stride=12; draw.up_indices=objects[1].mem[0]; draw.up_index_fmt=101;
    g=geometry(&draw,&position); CHECK(g && geometry(&draw,&position)==g);
    MF32(draw.up_vertices)=8; CHECK(geometry(&draw,&position)!=g); // UP snapshot cannot follow mutable memory
    CHECK(((const float *)g->positions.contents)[0]==-1);
    setup(); rt_scene_reset();
    rt_scene_capture(&draw); CHECK(packets.count==1);
    rt_scene_capture(&draw); CHECK(packets.count==1); // duplicate material pass
    RTScenePacket *p=packets[0];
    double error=0; for (int i=0;i<16;++i) error=fmax(error,fabs(p->world[i]-initial_world[i]));
    CHECK(error<1e-5);
    rt_scene_reset();
    RTSceneStats before=stats;
    const unsigned unsupported[]={RT_SCENE_SKIN,RT_SCENE_MORPH,RT_SCENE_FOLIAGE,RT_SCENE_GLASS,RT_SCENE_ALPHA};
    for (int i=0;i<5;++i) { draw.unsupported=unsupported[i]; rt_scene_capture(&draw); }
    CHECK(stats.skinning==before.skinning+1 && stats.morphs==before.morphs+1 && stats.foliage==before.foliage+1 &&
        stats.glass==before.glass+1 && stats.alpha_test==before.alpha_test+1 && !packets.count);
    draw.unsupported=RT_SCENE_GLASS; dev.rs[14]=0; rt_scene_capture(&draw);
    CHECK(stats.glass==before.glass+2 && !packets.count); dev.rs[14]=1;
    RTSceneElement skin[2]={{.type=2},{.usage=1,.type=0}};
    draw.unsupported=0; draw.elements=skin; draw.element_count=2; rt_scene_capture(&draw);
    CHECK(stats.skinning==before.skinning+2 && !packets.count);
    skin[1].usage=0; skin[1].index=1; rt_scene_capture(&draw);
    CHECK(stats.morphs==before.morphs+2 && !packets.count);
    draw.elements=&position; draw.element_count=1;
    draw.unsupported=0; draw.shader=0; rt_scene_capture(&draw); CHECK(stats.unknown_program==before.unknown_program+1);
    draw.shader=fixture_shader; position.usage=9; rt_scene_capture(&draw); CHECK(!packets.count);
    position.usage=0; memset(dev.vsc,0,sizeof dev.vsc); rt_scene_capture(&draw); CHECK(stats.bad_transform==before.bad_transform+1);
    constants(0); dev.rt[0]=0; rt_scene_capture(&draw); CHECK(!packets.count);
    setup(); rt_scene_capture(&draw); CHECK(cache.count==1);
    dev.frames=121; [packets removeAllObjects];
    rt_scene_flush(nil); CHECK(cache.count==0 && !rt_scene_last_tlas());
    rt_scene_reset(); setup(); rt_scene_capture(&draw); CHECK(packets.count==1);
#if NFS_GAME == NFS_GAME_PRIVATE
    rt_scene_fixture_inactive();
#else
    M32(0x00925E90u)=0;
#endif
    rt_scene_flush(nil); CHECK(!cache && !packets && !rt_scene_last_tlas());
    printf("PACKING checks=%u failures=%u matrix_error=%.9g\n",checks,failures,error);
    rt_scene_reset();
}

static const char *ray_source=
"#include <metal_stdlib>\n#include <metal_raytracing>\nusing namespace metal;using namespace metal::raytracing;\n"
"kernel void grid(instance_acceleration_structure scene [[buffer(0)]],device uint *hits [[buffer(1)]],uint2 id [[thread_position_in_grid]]) {"
"ray r;r.origin=float3(float2(id)-7.5,-5);r.direction=float3(0,0,1);r.min_distance=0;r.max_distance=10;"
"intersector<triangle_data,instancing> query;query.assume_geometry_type(geometry_type::triangle);query.force_opacity(forced_opacity::opaque);"
"auto hit=query.intersect(r,scene,0xff);hits[id.y*16+id.x]=hit.type!=intersection_type::none;}";

static void trace(id<MTLCommandBuffer> command,const void *bytes,size_t size,NSArray *r) {
    (void)bytes; (void)size;
    id<MTLComputeCommandEncoder> e=[command computeCommandEncoder];
    [e setComputePipelineState:r[0]]; [e setAccelerationStructure:r[1] atBufferIndex:0];
    [e setBuffer:r[2] offset:0 atIndex:1];
    for (id<MTLAccelerationStructure> b in r[3]) [e useResource:b usage:MTLResourceUsageRead];
    [e dispatchThreads:MTLSizeMake(16,16,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)]; [e endEncoding];
}

static int gpu(int recorded, const char *output) {
    setup(); rt_scene_reset(); rt_on=recorded;
    NSError *error=nil;
    id<MTLLibrary> library=[mtl newLibraryWithSource:@(ray_source) options:nil error:&error];
    if (!library) { fprintf(stderr,"%s\n",error.localizedDescription.UTF8String); return 2; }
    id<MTLComputePipelineState> pipeline=[mtl newComputePipelineStateWithFunction:[library newFunctionWithName:@"grid"] error:&error]; CHECK(pipeline);
    id<MTLBuffer> outputs[2]; id<MTLCommandBuffer> commands[2];
    uint64_t old_blas=stats.blas_builds,old_tlas=stats.tlas_builds;
    __weak RTSceneGeometry *weak;
    @autoreleasepool {
        for (int frame=0;frame<2;++frame) {
            dev.frames=frame; constants(frame?20:0);
            commands[frame]=rt_command_buffer();
            rt_scene_capture(&draw); CHECK(packets.count==1);
            weak=((RTScenePacket *)packets[0])->geometry;
            // Capture must copy constants; replay must not inspect live dev/G.
            memset(dev.vsc,0,sizeof dev.vsc);
            rt_scene_flush(commands[frame]); CHECK(rt_scene_last_tlas());
            outputs[frame]=[mtl newBufferWithLength:256*4 options:MTLResourceStorageModeShared];
            rt_native_encode(commands[frame],trace,NULL,0,@[pipeline,rt_scene_last_tlas(),outputs[frame],rt_scene_last_blas()]);
        }
        // GPU ownership must survive source Release, cache eviction and reset.
        memset(G+objects[0].mem[0],0,objects[0].size); memset(G+objects[1].mem[0],0,objects[1].size);
        rt_scene_forget(objects[0].resource_id); rt_scene_reset();
    }
    CHECK(weak!=nil);
    CHECK(stats.blas_builds-old_blas==1 && stats.tlas_builds-old_tlas==2);
    for (int frame=0;frame<2;++frame) {
        if (recorded) replay((RTCmd *)commands[frame]); else [commands[frame] commit];
        [commands[frame] waitUntilCompleted];
        id<MTLCommandBuffer> real=recorded?((RTCmd *)commands[frame])->real:commands[frame];
        CHECK(real.status==MTLCommandBufferStatusCompleted);
        if (real.error) fprintf(stderr,"%s\n",real.error.localizedDescription.UTF8String);
    }
    unsigned first_bad=0,second_bad=0,first_hits=0;
    const uint32_t *a=outputs[0].contents,*b=outputs[1].contents;
    for (unsigned y=0;y<16;++y) for (unsigned x=0;x<16;++x) {
        unsigned i=y*16+x,expected=x>=6 && x<10 && y>=6 && y<10;
        first_bad+=a[i]!=expected; first_hits+=a[i]!=0; second_bad+=b[i]!=0;
    }
    CHECK(first_bad==0 && first_hits==16);
    CHECK(second_bad==0);
    @autoreleasepool { commands[0]=nil; commands[1]=nil; }
    CHECK(weak==nil);
    FILE *file=fopen(output,"wb"); CHECK(file);
    if (file) { fwrite(outputs[0].contents,4,256,file); fwrite(outputs[1].contents,4,256,file); fclose(file); }
    printf("GPU game=%d path=%s first_wrong=%u/256 first_hits=%u second_wrong=%u/256 blas=%llu tlas=%llu retained=%d failures=%u\n",
        NFS_GAME,recorded?"recorded":"direct",first_bad,first_hits,second_bad,stats.blas_builds-old_blas,stats.tlas_builds-old_tlas,weak!=nil,failures);
    return failures!=0;
}

static void trace_world(id<MTLCommandBuffer> command,const void *bytes,size_t size,NSArray *r) {
    (void)bytes; (void)size;
    RTWGeneration *g = r[0];
    id<MTLComputeCommandEncoder> e = [command computeCommandEncoder];
    [e setComputePipelineState:g->probe_pipeline];
    [e setAccelerationStructure:g->tlas atBufferIndex:0];
    [e setIntersectionFunctionTable:g->probe_filters atBufferIndex:1];
    [e setBuffer:r[1] offset:0 atIndex:2];
    [e setBuffer:r[2] offset:0 atIndex:3];
    for (id<MTLAccelerationStructure> child in g->children) [e useResource:child usage:MTLResourceUsageRead];
    [e useResource:g->catalog->opacity_buffer usage:MTLResourceUsageRead];
    [e dispatchThreads:MTLSizeMake(9,1,1) threadsPerThreadgroup:MTLSizeMake(9,1,1)];
    [e endEncoding];
}

#if NFS_GAME == NFS_GAME_MW
enum { LOCAL_SHADOW_SAMPLES=7, PENUMBRA_SAMPLES=81 };

static id<MTLAccelerationStructure> street_lamp_casters(RTWGeneration *vehicles) {
    float moved[12]; memcpy(moved,rtw_identity,sizeof moved);
    moved[9] = 1.2f;
    MTLAccelerationStructureInstanceDescriptor instances[2];
    rtw_instance(&instances[0],0,rtw_identity,NO);
    rtw_instance(&instances[1],0,moved,NO);
    instances[0].mask = 0x80;
    MTLInstanceAccelerationStructureDescriptor *desc = [MTLInstanceAccelerationStructureDescriptor descriptor];
    desc.instanceDescriptorBuffer = [mtl newBufferWithBytes:instances length:sizeof instances options:MTLResourceStorageModeShared];
    desc.instancedAccelerationStructures = vehicles->children;
    desc.instanceCount = 2;
    RTWBuild *build = [RTWBuild new]; build->descriptor = desc;
    RTWBuildCost cost = {0};
    id<MTLBuffer> scratch;
    return rtw_build(queue,@[build],vehicles->children,&scratch,&cost) ? build->compact : nil;
}

static float penumbra_width(const float rgba[PENUMBRA_SAMPLES][4],int channel,float fill) {
    unsigned start=0,end=0;
    while (start<PENUMBRA_SAMPLES && rgba[start][channel]>.9f+.1f*fill) ++start;
    end=start;
    while (end<PENUMBRA_SAMPLES && rgba[end][channel]>.1f+.9f*fill) ++end;
    CHECK(start>0 && end<PENUMBRA_SAMPLES);
    return .004f*(end-start);
}

// Each pixel reads the same receiver base (1/8) and adds 1/2 when the lamp
// is visible. The world fixture places a quad every four metres, plus a cutout.
static int local_shadow_draw(RTWGeneration *world, RTWGeneration *vehicles, BOOL recorded,
                             unsigned layers, BOOL test_clipping, BOOL self_control) {
    if (!mtl.supportsRaytracingFromRender) return 3;
    id<MTLAccelerationStructure> street_casters = test_clipping ? street_lamp_casters(vehicles) : nil;
    if (test_clipping && !street_casters) return 2;
    const char *fixture =
        "vertex float4 vs_shadow(uint id [[vertex_id]]) {"
        " return float4(id==1 ? 3 : -1,id==2 ? -3 : 1,0,1); }\n"
        "fragment float4 fs_shadow(float4 pixel [[position]],RT_SHADOW_BINDINGS,constant uint2 &fixtures [[buffer(15)]]) {"
        " uint i=uint(pixel.x);"
        // The vehicle plate starts at x=0. Scan the receiver one metre below
        // it, with a centre ray and all 16 phases of the lamp disk.
        " if(i>=7) {"
        "  float3 p=float3(.004f*(int(i)-47),.5f,-1), lamp=float3(0,.5f,4), n=float3(0,0,1);"
        "  float sum=0;"
        "  for(uint phase=0;phase<16;++phase) {"
        "   float2 pair=rt_shadow_lamp_samples(p,lamp,n,rt_shadow_disk(phase,uint2(0)),true,RT_SHADOW_ARGS);"
        "   sum+=pair.x+pair.y;"
        "  }"
        // Road ten metres ahead beside a wall, crossed by distant panorama
        // terrain. The second segment crosses the solid wall itself.
        "  float2 pool=0; if(i<13){"
        "   ray r;r.origin=float3(45-.05f*(i-6),0,.6);r.min_distance=.16f;"
        "   for(int j=0;j<2;++j){float3 d=float3(j,10,-.6);"
        "    r.direction=normalize(d);r.max_distance=length(d)-.037f;"
        "    bool beam=rt_shadow_blocker(r,RT_SHADOW_ARGS)>=r.max_distance,street=!rt_shadow_world_blocked(r,RT_SHADOW_ARGS);"
        "    pool[j]=float(j ? beam || street : beam && street);}}"
        "  return float4(sum/32,rt_shadow_visible(p,lamp,n,.20f,RT_SHADOW_ARGS),pool);"
        " }"
        " const float x[]={.25,2.25,4.25,8.25,12.25,28.25,28.75};"
        " float3 p=float3(x[i],.25,i==4 ? 0 : -2), lamp=float3(x[i],.25,i==3 ? -1 : 2);"
        " bool visible=rt_shadow_visible(p,lamp,float3(0,0,1),.2f,RT_SHADOW_ARGS);"
        " ray r;r.origin=lamp;r.direction=normalize(p-lamp);r.min_distance=.2f;r.max_distance=length(p-lamp)-.037f;"
        " bool depth_clear=rt_shadow_blocker(r,RT_SHADOW_ARGS)>=r.max_distance;"
        " float2 proof=0;"
        // Two plates 60 cm before their bulbs. The prop must be clear while
        // the car still blocks. The original prop ray transmits only 0.095.
        " if(i==0) {float3 up=float3(0,0,1), from=float3(.25f,.25f,-2), bulb=float3(.25f,.25f,.60f);"
        "   proof.x=rt_shadow_lamp_samples(from,bulb,up,0,false,RT_SHADOW_ARGS,true).x;"
        "   proof.y=rt_shadow_lamp_samples(from,bulb,up,0,false,RT_SHADOW_ARGS).x; }"
        " if(i==1) {"
        // The world plate is 60 cm from the lamp centre. One displaced ray
        // misses its edge, making the aperture leak without the housing test.
        "  float3 base=float3(4.04f,.5f,-3.6f),bulb=float3(4.04f,.5f,.6f),up=float3(0,0,1);"
        "  proof.x=dot(rt_shadow_lamp_samples(base,bulb,up,float2(1,0),true,RT_SHADOW_ARGS),float2(.5f));"
        "  float3 aperture=float3(rt_lamp_aperture,0,0);"
        "  proof.y=.5f*(rt_shadow_visible(base,bulb+aperture,up,.20f,RT_SHADOW_ARGS)+"
                      "rt_shadow_visible(base,bulb-aperture,up,.20f,RT_SHADOW_ARGS));"
        " }"
        " if(i==2) proof=float2(rt_shadow_accumulate(1,0,0),mix(1.f,.875f,.35f));"
        " if(i==3) proof=float2(rt_shadow_accumulate(.5f,1,1),rt_shadow_accumulate(.5f,0,1));"
        " if(i==4) proof.x=rt_shadow_lamp_samples(float3(1.45f,.25f,-2),float3(1.45f,.25f,.60f),"
        "   float3(0,0,1),0,false,RT_SHADOW_ARGS,true).x;"
        " if(i>=5) {"
        "  float3 up=float3(0,0,1),p=float3(36.5f,.5f,-2),bulb=float3(36.5f,.5f,.60f);"
        "  proof.x=rt_shadow_lamp_samples(p,bulb,up,float2(1,0),i==5,RT_SHADOW_ARGS,true,fixtures.x).x;"
        "  proof.y=rt_shadow_lamp_samples(p+float3(4,0,0),bulb+float3(4,0,.9f),up,0,false,"
        "   RT_SHADOW_ARGS,true,fixtures.y).x;"
        " }"
        " return float4(.125f+.5f*visible,.125f+.5f*depth_clear,proof); }\n";
    NSString *source = [NSString stringWithFormat:@"%s%s%s%s",rt_shadow_msl,RT_OPACITY_INTERSECTION_MSL,fixture,rt_shadow_beam_msl];
    NSError *error = nil;
    id<MTLLibrary> library = [mtl newLibraryWithSource:source options:nil error:&error];
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [library newFunctionWithName:@"vs_shadow"];
    pd.fragmentFunction = [library newFunctionWithName:@"fs_shadow"];
    id<MTLFunction> any_hit = [library newFunctionWithName:@"world_cutout"];
    if (!any_hit) { fprintf(stderr,"%s\n",error.localizedDescription.UTF8String); return 2; }
    pd.fragmentLinkedFunctions = [MTLLinkedFunctions new];
    pd.fragmentLinkedFunctions.functions = @[any_hit];
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
    id<MTLRenderPipelineState> pipeline = library ? [mtl newRenderPipelineStateWithDescriptor:pd error:&error] : nil;
    if (!pipeline) { fprintf(stderr,"%s\n",error.localizedDescription.UTF8String); return 2; }
    pd.vertexFunction=[library newFunctionWithName:@"vs_beam"];
    pd.fragmentFunction=[library newFunctionWithName:@"fs_beam_depth"];
    pd.colorAttachments[0].pixelFormat=MTLPixelFormatInvalid;
    pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
    if (![mtl newRenderPipelineStateWithDescriptor:pd error:&error]) {
        fprintf(stderr,"%s\n",error.localizedDescription.UTF8String);
        return 2;
    }
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
           width:LOCAL_SHADOW_SAMPLES+PENUMBRA_SAMPLES height:1 mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget;
    td.storageMode = MTLStorageModeShared;
    id<MTLTexture> target = [mtl newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> command = rt_command_buffer();
    id<MTLRenderCommandEncoder> e = [command renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:pipeline];
    [e setFragmentAccelerationStructure:world->tlas atBufferIndex:10];
    [e setFragmentAccelerationStructure:street_casters ?: vehicles->tlas atBufferIndex:11];
    MTLIntersectionFunctionTableDescriptor *desc = [MTLIntersectionFunctionTableDescriptor new];
    desc.functionCount = 1;
    id<MTLIntersectionFunctionTable> table = [pipeline newIntersectionFunctionTableWithDescriptor:desc stage:MTLRenderStageFragment];
    [table setFunction:[pipeline functionHandleWithFunction:any_hit stage:MTLRenderStageFragment] atIndex:0];
    [table setBuffer:world->catalog->opacity_buffer offset:0 atIndex:0];
    [e setFragmentIntersectionFunctionTable:table atBufferIndex:12];
    [e setFragmentIntersectionFunctionTable:table atBufferIndex:13];
    layers|=8; // The fixture's vehicle geometries are opaque.
    if (test_clipping) layers|=16;
    [e setFragmentBytes:&layers length:sizeof layers atIndex:14];
    rtw_current_generation=world;
    const uint32_t fixtures[] = {rt_world_lamp_instance((7u<<16)|1u),rt_world_lamp_instance((7u<<16)|3u)};
    CHECK(fixtures[0]==2 && fixtures[1]==3 && !rt_world_lamp_instance((7u<<16)|2u));
    rtw_current_generation=nil;
    const uint32_t absent[2]={0};
    [e setFragmentBytes:self_control ? absent : fixtures length:sizeof fixtures atIndex:15];
    id<MTLResource> __unsafe_unretained reads[] = {world->children[0],world->children[1],
        world->children[2],vehicles->children[0],world->catalog->opacity_buffer};
    [e useResources:reads count:5 usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    if (recorded) replay((RTCmd *)command); else [command commit];
    [command waitUntilCompleted];
    id<MTLCommandBuffer> real = recorded ? ((RTCmd *)command)->real : command;
    if (real.error) fprintf(stderr,"%s\n",real.error.localizedDescription.UTF8String);
    CHECK(real.status == MTLCommandBufferStatusCompleted);
    float rgba[LOCAL_SHADOW_SAMPLES+PENUMBRA_SAMPLES][4];
    [target getBytes:rgba bytesPerRow:sizeof rgba fromRegion:MTLRegionMake2D(0,0,LOCAL_SHADOW_SAMPLES+PENUMBRA_SAMPLES,1) mipmapLevel:0];
    CHECK(rgba[0][0] == .125f && rgba[1][0] == .625f);
    CHECK(rgba[2][0] - .125f == 0);
    CHECK(rgba[3][0] == .625f && rgba[4][0] == .625f);
    CHECK(rgba[5][0] == .125f && rgba[6][0] == .625f);
    for (unsigned i=0;i<LOCAL_SHADOW_SAMPLES;++i) CHECK(rgba[i][0]==rgba[i][1]);
    if (test_clipping) {
        printf("STREET BULB transmission prop=%.3f original=%.3f car=%.3f\n",rgba[0][2],rgba[0][3],rgba[4][2]);
        CHECK(rgba[0][2]==1.f && rgba[0][3]==.095f && rgba[4][2]==.095f);
    }
    if (layers&1) {
        float pool=1,leak=0;
        for(unsigned i=7;i<13;i++){pool=fminf(pool,rgba[i][2]);leak=fmaxf(leak,rgba[i][3]);}
        printf("BEAM AND LAMP 10m beside wall 5-30cm minimum=%.3f through wall=%.3f\n",pool,leak);
        CHECK(pool>.5f && leak==0);
        printf("LAMP HOUSING direct transmission=%.3f ungated=%.3f\n",rgba[1][2],rgba[1][3]);
        CHECK(rgba[1][2]==0.f && rgba[1][3]==.5f);
        printf("OWN FIXTURE transmission area=%.3f point=%.3f wall=%.3f\n",rgba[5][2],rgba[6][2],rgba[6][3]);
        CHECK(rgba[5][2]==1.f && rgba[6][2]==1.f && rgba[6][3]==0.f);
    }
    printf("LAMP HISTORY newly lit=%.4f c1cost2=%.4f penumbra=%.4f/%.4f\n",
           rgba[2][2],rgba[2][3],rgba[3][2],rgba[3][3]);
    CHECK(rgba[2][2]==1 && rgba[2][3]<.96f && rgba[3][2]>.6f && rgba[3][3]<.4f);
    if (layers&2) {
        const float (*samples)[4]=rgba+LOCAL_SHADOW_SAMPLES;
        float fill=samples[PENUMBRA_SAMPLES-1][0];
        float width=penumbra_width(samples,0,fill),point=penumbra_width(samples,1,0);
        printf("LAMP PENUMBRA path=%s 10-90 width=%.3f m point control=%.3f m\n",recorded?"recorded":"direct",width,point);
        CHECK(width>=.06f && width<=.11f && point==0);
        CHECK(fill>.07f && fill<.12f);
    }
    printf("LOCAL SHADOW path=%s under=%.3f beside=%.3f leak=%.3f beyond=%.3f receiver=%.3f cutout=%.3f/%.3f failures=%u\n",
           recorded?"recorded":"direct",rgba[0][0],rgba[1][0],rgba[2][0]-.125f,rgba[3][0],rgba[4][0],
           rgba[5][0],rgba[6][0],failures);
    return failures!=0;
}
#endif

static int world_fixture(int recorded, BOOL broken, unsigned local_test) {
    mtl = MTLCreateSystemDefaultDevice();
    if (!rt_scene_supported(mtl)) return 3;
    queue = [mtl newCommandQueue]; rt_on = recorded;
    RTWCatalog *c = [RTWCatalog new];
    c->build_queue = queue; c->units = [NSMutableArray new];
    RTWBatch *batch = [RTWBatch new];
    RTWUnit *unit = rtw_unit(c,batch,7);
    RTWCatalog *cars = nil;
    RTWBatch *car_batch = nil;
    RTWUnit *car_unit = nil;
    if (local_test) {
        cars = [RTWCatalog new];
        cars->build_queue = queue; cars->units = [NSMutableArray new];
        car_batch = [RTWBatch new]; car_unit = rtw_unit(cars,car_batch,7);
    }
    const float vertices[4][5] = {{0,0,0,0,0},{1,0,0,1,0},{1,1,0,1,1},{0,1,0,0,1}};
    const uint16_t indices[6] = {0,1,2,0,2,3};
    RTWSpan index_span = {(const uint8_t *)indices,sizeof indices,0};
    const unsigned char alpha[] = {255,0};
    c->opacity_buffer = [mtl newBufferWithBytes:alpha length:sizeof alpha options:MTLResourceStorageModeShared];
    RTWOmission omit = {.section=7,.placement=local_test ? 0 : 7,.submesh=0,.active=broken};
    for (unsigned i = 0; i < 8; ++i) {
        RTWPlacement place = {.section=7,.ordinal=i};
        if (rtw_omits(place,0,omit)) continue;
        float transform[12]; memcpy(transform,rtw_identity,sizeof transform); transform[9] = i*4;
        unsigned material = i==7 ? RTW_CUTOUT : (i==6 ? RTW_GLASS : RTW_OPAQUE);
        RTWCaster caster = {.section=7,.ordinal=i,.material=material};
        RTWOpacity opacity = {.width=material==RTW_OPAQUE ? 0 : 2,.height=1,.state=10,.reference=95};
        BOOL vehicle = local_test && (i==0 || i==6);  // retain a distant part in the removal control
        CHECK(rtw_append_draw(vehicle?cars:c,vehicle?car_batch:batch,vehicle?car_unit:unit,caster,(RTWTexture){0},transform,(const uint8_t *)vertices,
            sizeof vertices[0],4,index_span,0,6,0,12,opacity,NO,NULL,0));
    }
    if (local_test) {
        RTWPlacement proxy = {.section=7,.ordinal=8,.name="SHD_CT_Road"};
        if (local_test==3 || !rtw_shadow_proxy(proxy,(RTWSpan){0})) {
            float transform[12]; memcpy(transform,rtw_identity,sizeof transform); transform[9]=2;
            RTWCaster caster = {.section=7,.ordinal=8,.material=RTW_OPAQUE};
            CHECK(rtw_append_draw(c,batch,unit,caster,(RTWTexture){0},transform,(const uint8_t *)vertices,
                sizeof vertices[0],4,index_span,0,6,0,12,(RTWOpacity){0},NO,NULL,0));
        }
        RTWPlacement barrier = {.section=7,.ordinal=9,.name="XO_TrackBarrierPlayer_1"};
        if (local_test==5 || !rtw_race_barrier(barrier)) {
            float transform[12]; memcpy(transform,rtw_identity,sizeof transform); transform[9]=2;
            RTWCaster caster = {.section=7,.ordinal=9,.material=RTW_OPAQUE};
            CHECK(rtw_append_draw(c,batch,unit,caster,(RTWTexture){0},transform,(const uint8_t *)vertices,
                sizeof vertices[0],4,index_span,0,6,0,12,(RTWOpacity){0},NO,NULL,0));
        }
        RTWUnit *fixture = rtw_unit(c,batch,UINT32_MAX);
        RTWCaster caster = {.section=7,.material=RTW_OPAQUE};
        CHECK(rtw_append_draw(c,batch,fixture,caster,(RTWTexture){0},NULL,(const uint8_t *)vertices,
            sizeof vertices[0],4,index_span,0,6,0,12,(RTWOpacity){0},NO,NULL,0));
        float wall[12]; memcpy(wall,rtw_identity,sizeof wall); wall[9]=40; wall[11]=.3f;
        CHECK(rtw_append_draw(c,batch,unit,caster,(RTWTexture){0},wall,(const uint8_t *)vertices,
            sizeof vertices[0],4,index_span,0,6,0,12,(RTWOpacity){0},NO,NULL,0));
        const float side[4][3]={{45,0,0},{45,10,0},{45,10,1},{45,0,1}};
        CHECK(rtw_append_draw(c,batch,unit,caster,(RTWTexture){0},NULL,(const uint8_t *)side,
            sizeof side[0],4,index_span,0,6,0,0,(RTWOpacity){0},NO,NULL,0));
        RTWPlacement places[] = {{.section=7},{.section=7,.ordinal=1},{.section=7,.ordinal=2},
                                 {.section=7,.ordinal=3,.name="PAN_CT_TerrainA_03"},
                                 {.section=7,.ordinal=4,.name="Panorama_City"},
                                 {.section=7,.ordinal=5,.name="RFL_TC_Wall_09"}};
        for (unsigned i=3;i<6;++i) {
            RTWUnit *proxyUnit=rtw_unit(c,batch,UINT32_MAX);
            proxyUnit->directional_proxy=rtw_directional_proxy(places[i]);
            CHECK(rtw_append_draw(c,batch,proxyUnit,caster,(RTWTexture){0},NULL,(const uint8_t *)vertices,
                sizeof vertices[0],4,index_span,0,6,0,12,(RTWOpacity){0},NO,NULL,0));
            memcpy(places[i].world,rtw_identity,sizeof places[i].world);
            places[i].world[9]=44; places[i].world[10]=4.5f; places[i].world[11]=.3f;
        }
        memcpy(places[0].world,rtw_identity,sizeof places[0].world);
        memcpy(places[2].world,rtw_identity,sizeof places[2].world);
        places[0].world[9]=36; places[2].world[9]=40;
        const NSUInteger units[] = {1,NSUIntegerMax,1,2,3,4};
        const RTWSection section = {.section=7,.count=6};
        c->placements=[NSMutableData dataWithBytes:places length:sizeof places];
        c->unit_by_placement=[NSMutableData dataWithBytes:units length:sizeof units];
        c->sections=[NSMutableData dataWithBytes:&section length:sizeof section];
        c->section_index[7]=0;
    }
    id<MTLBuffer> scratch;
    CHECK(rtw_finish_batch(c,batch,&scratch));
    // With the tree effect alone the redwood reads 0 and its shadow keeps the one-ray grain.
    int redwood=rtw_leaves("XT_RedwoodLBent_1a_JG_0",0,RTW_CUTOUT), trunk=rtw_leaves("XT_RedwoodLBent_1a_JG_0",0,RTW_OPAQUE);
    int fence=rtw_leaves("XW_FenceCurveA8M_1a_LL_",0,RTW_CUTOUT);
    printf("LEAVES redwood=%d trunk=%d fence=%d\n",redwood,trunk,fence);
    CHECK(redwood && !trunk && !fence);
    RTWGeneration *g = rtw_generation(c,[NSData data],1);
    CHECK(g->tlas);
    if (!g->tlas) return 2;
#if NFS_GAME == NFS_GAME_MW
    if (local_test) {
        CHECK(rtw_finish_batch(cars,car_batch,&scratch));
        RTWGeneration *vehicles = rtw_generation(cars,[NSData data],1);
        if (!vehicles->tlas) return 2;
        return local_shadow_draw(g,vehicles,recorded,local_test==2 ? 2 : 3,
                                 (local_test==1 && !broken) || local_test==4,local_test==4);
    }
#endif
    c->probe_found[0] = YES;
    rtw_prepare_probe(g); CHECK(g->probe_pipeline && g->probe_filters);
    if (!g->probe_pipeline || !g->probe_filters) return 2;
    float rays[9][8];
    for (unsigned i = 0; i < 9; ++i) {
        const float ray[8] = {i==8 ? 28.75f : i*4+.25f,.25f,-2,0,0,1,0,4};
        memcpy(rays[i],ray,sizeof ray);
    }
    id<MTLBuffer> in = [mtl newBufferWithBytes:rays length:sizeof rays options:MTLResourceStorageModeShared];
    id<MTLBuffer> out = [mtl newBufferWithLength:18*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> commands = rt_command_buffer();
    rt_native_encode(commands,trace_world,NULL,0,@[g,in,out]);
    if (recorded) replay((RTCmd *)commands); else [commands commit];
    [commands waitUntilCompleted];
    id<MTLCommandBuffer> real = recorded ? ((RTCmd *)commands)->real : commands;
    CHECK(real.status == MTLCommandBufferStatusCompleted);
    const uint32_t *hits = out.contents;
    for (unsigned i = 0; i < 7; ++i) CHECK(hits[2*i]==1 && hits[2*i+1]==i);
    CHECK(hits[14]==!broken && hits[16]==0);
    CHECK(c->uncompacted_blas_bytes > c->blas_bytes);
    CHECK(g->uncompacted >= g->tlas.size);
    NSUInteger casters = g->covered[RTW_OPAQUE]+g->covered[RTW_CUTOUT]+g->covered[RTW_GLASS];
    CHECK(casters==(broken ? 7 : 8));
    printf("WORLD game=%d path=%s casters=%lu/8 fence_solid=%u fence_hole=%u glass=%u blas=%lu tlas=%lu raw_blas=%lu raw_tlas=%lu failures=%u\n",
           NFS_GAME,recorded?"recorded":"direct",(unsigned long)casters,hits[14],hits[16],hits[12],
           (unsigned long)c->blas_bytes,(unsigned long)g->tlas.size,
           (unsigned long)c->uncompacted_blas_bytes,(unsigned long)g->uncompacted,failures);
    return failures!=0;
}

// Eight casters from the native guest tables. The omitted prop removes one
// entity and four grid hits. A transform-only update moves four car hits.
static int dynamic_fixture(BOOL recorded, unsigned mode) {
    mtl=MTLCreateSystemDefaultDevice();
    if (!rt_scene_supported(mtl)) return 3;
    diag_on=probe=1;
    rt_vehicles_warm();
    CHECK(skin_pipeline && probe_pipeline);
    queue=[mtl newCommandQueue]; rt_on=recorded; G=calloc(1,16*1024*1024);
    BOOL broken=mode==1, unshared=mode==2, skin=mode>=3, frozen=mode==4 || mode==6;
    BOOL morph=mode>=5, quantized=mode==7;
    int omitted=broken ? 1 : 0;
    const uint32_t model=0x20000, solid=0x21000, mesh=0x22000, row=0x23000;
    const uint32_t effect=0x24000, vertices=0x25000, indices=0x26000, list=0x27000;
    M32(model+8)=7; M32(model+12)=solid; M32(solid)=mesh;
    M32(mesh+16)=1; M32(mesh+20)=row; M32(mesh+36)=indices; M32(mesh+44)=6;
    M32(row+0x34)=effect; M32(effect+8)=12;
    M32(row+RTV_VB_PTR)=vertices; M32(row+RTV_VB_PTR+4)=48;
    M32(row+RTV_INDEX_COUNT)=6;
    const float points[12]={-.75,-.75,0,.75,-.75,0,.75,.75,0,-.75,.75,0};
    const uint16_t elements[6]={0,1,2,0,2,3};
    memcpy(G+vertices,points,sizeof points); memcpy(G+indices,elements,sizeof elements);
#if NFS_GAME == NFS_GAME_PRIVATE
    const uint32_t head=0xb76d18, pose_offset=0x170, info_offset=0x40, part_offset=0xcc0;
    const unsigned link_offset=0x10, prop_model=0x18, prop_tree=0x20, prop_active=0x28;
    const unsigned prop_space=0x38;
    M32(0xb77db4)=list; M32(0xb77dbc)=6;
#else
    const uint32_t head=0x9b0f90, pose_offset=0x330, info_offset=0x44, part_offset=0xb84;
    const unsigned link_offset=0, prop_model=8, prop_tree=0x10, prop_active=0x18;
    const unsigned prop_space=0x30;
    M32(0x9b37cc)=list; M32(0x9b37d4)=6;
#endif
    uint32_t palette=0, morph_state=0, coefficients=0;
    for (unsigned i=0;i<8;++i) {
        uint32_t object=0x30000+i*0x4000, info=object+0x1000, ride=object+0x800;
        uint32_t part_model=model;
        float pose[16]; identity(pose); pose[12]=-7.f+2*i;
        if (unshared || (skin && i==7)) {
            part_model=object+0x100;
            uint32_t part_solid=object+0x200, part_mesh=object+0x300, part_row=object+0x400;
            memcpy(G+part_model,G+model,24); M32(part_model+12)=part_solid;
            memcpy(G+part_solid,G+solid,0xa0); M32(part_solid)=part_mesh;
            memcpy(G+part_mesh,G+mesh,52); M32(part_mesh+20)=part_row;
            memcpy(G+part_row,G+row,RTV_DRAW_WIDTH);
            if (skin) {
                uint32_t skinned_vertices=0x60000, skin_effect=0x61000, decl=0x62000, space=0x63000;
                palette=0x64000;
                memcpy(G+space+0x20,pose,sizeof pose);
                M32(space+0xf8)=palette; M32(object+prop_space)=space;
                float bone[16]; identity(bone); memcpy(G+palette+128,bone,sizeof bone);
#if NFS_GAME == NFS_GAME_PRIVATE
                M32(0xa65354)=1;
#else
                M32(0x9017d0)=1;
#endif
                M32(part_row+0x30)=2; M32(part_row+0x34)=skin_effect;
                M8(part_row+0x1e)=2;
                unsigned stride=morph ? 156 : 28;
                M32(part_row+RTV_VB_PTR)=skinned_vertices; M32(part_row+RTV_VB_PTR+4)=4*stride;
                M32(skin_effect+8)=stride; M32(skin_effect+(RTV_LATER ? 0x48 : 0x4c))=0x1000;
                const uint8_t elements[16]={0,0,12,0,2,0,1,0, 0,0,24,0,5,0,2,0};
                memcpy(G+decl,elements,sizeof elements);
                objects[0]=(Obj){.guest=0x1000,.kind=K_DECL,.decl_mem=decl,.decl_n=2};
                for (unsigned v=0;v<4;++v) {
                    memcpy(G+skinned_vertices+stride*v,points+3*v,12);
                    MF32(skinned_vertices+stride*v+12)=1;
                    if (morph) {
                        memcpy(G+skinned_vertices+stride*v+28,points+3*v,12);
                        MF32(skinned_vertices+stride*v+40)=1;
                    }
                }
                if (morph) {
                    for (unsigned j=0;j<8;++j) {
                        uint32_t attr=decl+(j+2)*8;
                        M16(attr+2)=28+16*j; M8(attr+4)=3; M8(attr+6)=5; M8(attr+7)=j+1;
                    }
                    objects[0].decl_n=10;
                    morph_state=0x65000;
                    uint32_t block=0x66000;
                    coefficients=0x67000;
                    M32(object+0x88)=morph_state;
                    M32(morph_state+(quantized?12:16))=block;
                    M16(block+(quantized?6:0x36))=3;
                    for (unsigned axis=0;axis<3;++axis) {
                        uint32_t field=block+(quantized?0x10:0x40)+12*axis;
                        M8(field-8)=axis; M8(field-7)=128; M32(field)=0x67+axis;
                        if (quantized) M16(field-4)=32*axis;
                        else M16(block+12*(axis+5))=32*axis;
                        MF32(coefficients+4*(32*axis+axis))=1;
                    }
                    if (quantized) {
                        uint32_t scale=0x68000, samples=0x69000;
                        M16(block+2)=96; M32(block+0x7c)=coefficients;
                        M32(block+0x80)=scale; M32(block+0x88)=samples;
                        M32(morph_state+4)=1;
                        MF32(scale+4*35)=-4;
                        M16(samples+2*(96+35))=65535;
                    } else M32(block+0xa4)=coefficients;
                }
            }
        }
        if (i<6) {
            M32(list+4*i)=object; M32(object+info_offset)=info; M32(info+part_offset)=part_model;
            memcpy(G+object+pose_offset,pose,sizeof pose);
#if NFS_GAME == NFS_GAME_PRIVATE
            M32(object)=0x28000; M32(0x2800c)=0x7e16a0;
            M32(object+0x24)=3; M32(object+0x2c)=i+1;
            M32(info+0x3f0)=ride; M8(ride+0x1fc)=1;
#else
            M32(object+0x28)=3; M32(object+0x30)=i+1;
            M32(info+0x84)=ride; M8(ride+0x274)=1;
#endif
        } else {
            if (i==6) {
                // The active child draws even though the hierarchy root has no solid.
                uint32_t tree=object+0xc00;
                M32(object+prop_tree)=tree; M32(object+prop_active)=1;
                M8(tree+16+6)=1; M8(tree+16+7)=1;
                M32(tree+32)=part_model;
            } else M32(object+prop_model)=part_model;
            memcpy(G+object+0x40,pose,sizeof pose);
            uint32_t link=object+link_offset;
            M32(i==6?head:link-0x4000)=link;
            M32(link)=head;
#if NFS_GAME == NFS_GAME_PRIVATE
            M32(object)=0x9f1c88; M8(object+0x90)=1;
#else
            M8(object+0x28)=1;
#endif
        }
    }
    if (broken) omit_ordinal[RTV_PROP]=1;
    // Exercise the same omission predicate used by diagnostic sessions.
    log_file=tmpfile(); census_file=tmpfile(); CHECK(log_file && census_file);
    id<MTLLibrary> lib=[mtl newLibraryWithSource:@(ray_source) options:nil error:nil];
    id<MTLComputePipelineState> pipeline=[mtl newComputePipelineStateWithFunction:[lib newFunctionWithName:@"grid"] error:nil];
    CHECK(pipeline);
    id<MTLCommandBuffer> commands[3];
    id<MTLBuffer> outputs[3];
    RTVCounts sampled[3];
    NSUInteger first_blas=0;
    uint64_t first_bytes=0;
    for (unsigned frame=0;frame<3;++frame) {
        if (frame==1) {
            MF32(0x30000+pose_offset+52)=4;
            if (skin && !morph && !frozen) MF32(palette+128+52)=-4;
            if (morph && !frozen) {
                if (quantized) MF32(morph_state+8)=1;
                else MF32(coefficients+4*35)=-4;
            }
        }
        if (frame==2) M32(head)=0x4c000+link_offset;
        dev.frames=20+frame;
        capture_frame(YES);
        ++dev.frames;
        commands[frame]=rt_command_buffer();
        rt_vehicles_flush(commands[frame],1);
        CHECK(previous && previous->tlas);
        if (!previous || !previous->tlas) return 1;
        sampled[frame]=previous->counts;
        CHECK(sampled[frame].precull==1);
        if (!frame) {
            first_blas=previous->builds.count; first_bytes=previous->live_geometry;
            CHECK(previous->expected.length==8*sizeof(RTVCaster));
            CHECK(previous->membership.length==(8-omitted)*sizeof(RTVMember));
        }
        outputs[frame]=[mtl newBufferWithLength:256*4 options:MTLResourceStorageModeShared];
        rt_native_encode(commands[frame],trace,NULL,0,
                         @[pipeline,previous->tlas,outputs[frame],previous->descriptor.instancedAccelerationStructures]);
    }
    rt_vehicles_reset();
    unsigned hits[3]={0}, bad=0;
    for (unsigned frame=0;frame<3;++frame) {
        if (recorded) replay((RTCmd *)commands[frame]); else [commands[frame] commit];
        [commands[frame] waitUntilCompleted];
        id<MTLCommandBuffer> real=recorded?((RTCmd *)commands[frame])->real:commands[frame];
        CHECK(real.status==MTLCommandBufferStatusCompleted);
        if (real.error) fprintf(stderr,"%s\n",real.error.localizedDescription.UTF8String);
        const uint32_t *result=outputs[frame].contents;
        for (unsigned y=0;y<16;++y) for (unsigned x=0;x<16;++x) {
            BOOL want = y==7 || y==8;
            if (broken && x>=14 && frame<2) want=NO;
            if (x<2 && frame) want=y==11 || y==12;
            if (frame==2 && x>=12 && x<14) want=NO;
            if (skin && frame && x>=14) want=y==3 || y==4;
            hits[frame]+=result[y*16+x]!=0;
            bad+=(result[y*16+x]!=0)!=want;
        }
    }
    CHECK(bad==(frozen ? 16 : 0) && sampled[0].covered[0]==6 && sampled[0].covered[1]==2-omitted);
    CHECK(sampled[1].refit==1 && sampled[2].refit==0);
    CHECK(sampled[1].model_hits>0);
    CHECK(first_blas==(unshared ? 8 : skin ? 2 : 1));
    CHECK(sampled[0].skin_updates==skin && sampled[1].skin_updates==(skin && !frozen));
    printf("DYNAMIC game=%d path=%s casters=%d/8 hits=%u,%u,%u refit=%u rebuild=%u wrong=%u blas=%lu bytes=%llu skin=%u,%u failures=%u\n",
           NFS_GAME,recorded?"recorded":"direct",8-omitted,hits[0],hits[1],hits[2],
           sampled[1].refit,!sampled[2].refit,bad,(unsigned long)first_blas,(unsigned long long)first_bytes,
           sampled[0].skin_updates,sampled[1].skin_updates,failures);
    free(G);
    return failures!=0;
}

static int dynamic_opacity_fixture(BOOL recorded, BOOL broken) {
    mtl=MTLCreateSystemDefaultDevice();
    if (!rt_scene_supported(mtl)) return 3;
    queue=[mtl newCommandQueue]; rt_on=recorded; G=calloc(1,16*1024*1024);
    const uint32_t model=0x20000, solid=0x21000, mesh=0x22000, row=0x23000;
    const uint32_t effect=0x24000, vertices=0x25000, indices=0x26000, table=0x27000;
    const uint32_t original=0x28000, replacement=0x29000, texture=0x2a000, swaps=0x2b000, pixels=0x2c000;
    M32(model+8)=7; M32(model+12)=solid; M32(solid)=mesh;
    M8(solid+0x19)=1; M32(solid+0x2c)=table;
    M32(table)=11; M32(table+4)=original;
    M32(model+0x10)=swaps; M32(model+0x14)=1;
    M32(swaps)=11; M32(swaps+4)=12; M32(swaps+8)=replacement;
    unsigned alpha_offset=RTV_LATER ? 57 : 85;
    M32(original)=texture; M8(original+alpha_offset)=1;
    M32(replacement)=texture+32; M8(replacement+alpha_offset)=RTV_LATER ? 1 : 0;
    M32(texture+(RTV_LATER ? 0x10 : 0x18))=0x1000;
    M32(texture+32+(RTV_LATER ? 0x10 : 0x18))=0x1100;
    objects[0]=(Obj){.kind=K_TEXTURE,.guest=0x1000,.resource_id=1,.w=2,.h=1,.fmt=28,.mem={pixels},.pitch={4}};
    objects[1]=(Obj){.kind=K_TEXTURE,.guest=0x1100,.resource_id=2,.w=2,.h=1,.fmt=28,.mem={pixels+4},.pitch={4}};
    M8(pixels)=M8(pixels+1)=255;
    // MW's shader-only depth cutout keeps .4 and rejects 100/255, which the
    // fixed-function GREATER 95 predicate would pass.
    M8(pixels+4)=RTV_LATER ? 255 : 102; M8(pixels+5)=100;
    M32(mesh+16)=1; M32(mesh+20)=row; M32(mesh+36)=indices; M32(mesh+44)=6;
    M32(row+0x30)=RTV_LATER ? 0 : 6; M32(row+0x34)=effect; M32(effect+8)=36;
    M32(row+RTV_VB_PTR)=vertices; M32(row+RTV_VB_PTR+4)=144; M32(row+RTV_INDEX_COUNT)=6;
    const float points[4][3]={{0,0,0},{1,0,0},{1,1,0},{0,1,0}};
    const float uvs[4][2]={{0,0},{1,0},{1,1},{0,1}};
    const uint16_t elements[6]={0,1,2,0,2,3};
    for (unsigned i=0;i<4;++i) {
        memcpy(G+vertices+36*i,points[i],sizeof points[i]);
        memcpy(G+vertices+36*i+28,uvs[i],sizeof uvs[i]);
    }
    memcpy(G+indices,elements,sizeof elements);
    if (broken) { M32(model+0x10)=0; M32(model+0x14)=0; }
    geometry_cache=[NSMutableDictionary new];
    NSMutableArray *geo=[NSMutableArray new];
    NSMutableData *parts=[NSMutableData new];
    RTVSnapshot snapshot={.geometry=geo,.parts=parts};
    begin_entity(&snapshot,RTV_PROP,0x30000,model);
    float matrix[16]; identity(matrix);
    emit_model(&snapshot,0,model,matrix);
    RTVFrame *f=prepare(snapshot);
    CHECK(f->tlas && f->opacity_atlas.length && snapshot.counts.admitted[RTV_PROP]==1);
    if (!f->tlas || !f->opacity_atlas) return 1;
    RTWGeneration *g=[RTWGeneration new]; g->tlas=f->tlas;
    g->children=f->descriptor.instancedAccelerationStructures;
    g->catalog=[RTWCatalog new]; g->catalog->opacity_buffer=f->opacity_atlas;
    id<MTLFunction> any_hit;
    id<MTLComputePipelineState> pipeline=rt_scene_probe_pipeline(mtl,&any_hit);
    id<MTLIntersectionFunctionTable> table_handle=rt_scene_probe_filters(pipeline,any_hit,f->opacity_atlas);
    CHECK(table_handle);
    g->probe_pipeline=pipeline; g->probe_filters=table_handle;
    float rays[9][8];
    for (unsigned i=0;i<9;++i) {
        const float r[8]={i&1 ? .875f : .125f,.25f,-2,0,0,1,0,4};
        memcpy(rays[i],r,sizeof r);
    }
    id<MTLBuffer> in=[mtl newBufferWithBytes:rays length:sizeof rays options:MTLResourceStorageModeShared];
    id<MTLBuffer> out=[mtl newBufferWithLength:18*4 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> command=rt_command_buffer();
    rt_native_encode(command,encode_dynamic,NULL,0,@[f]);
    rt_native_encode(command,trace_world,NULL,0,@[g,in,out]);
    if (recorded) replay((RTCmd *)command); else [command commit];
    [command waitUntilCompleted];
    id<MTLCommandBuffer> real=recorded?((RTCmd *)command)->real:command;
    CHECK(real.status==MTLCommandBufferStatusCompleted);
    const uint32_t *hit=out.contents;
    CHECK(hit[0]==1 && hit[2]==broken);
    RTVGeometry *initial=geo[0];
    [geo removeAllObjects]; parts.length=0;
    begin_entity(&snapshot,RTV_PROP,0x30000,model);
    emit_model(&snapshot,0,model,matrix);
    CHECK(geo.count==1 && geo[0]==initial && snapshot.counts.model_hits==1);
    [geo removeAllObjects]; parts.length=0;
    M32(model+0x10)=broken ? swaps : 0;
    M32(model+0x14)=broken;
    begin_entity(&snapshot,RTV_PROP,0x30000,model);
    emit_model(&snapshot,0,model,matrix);
    CHECK(geo.count==1 && geo[0]!=initial && snapshot.counts.model_hits==1);
    printf("DYNAMIC OPACITY game=%d path=%s replacement=%d solid=%u hole=%u failures=%u\n",
           NFS_GAME,recorded?"recorded":"direct",!broken,hit[0],hit[2],failures);
    free(G);
    return failures!=0;
}

int main(int argc,char **argv) { @autoreleasepool {
    if (argc==2 && !strcmp(argv[1],"off")) return off();
    if (argc==4 && !strcmp(argv[1],"world")) return world_fixture(atoi(argv[2]),atoi(argv[3])!=0,0);
    if (argc==4 && !strcmp(argv[1],"local-shadows")) {
        unsigned control = (unsigned)atoi(argv[3]);
        return world_fixture(atoi(argv[2]),control==1,control>=2 ? control : 1);
    }
    if (argc==4 && !strcmp(argv[1],"dynamic")) return dynamic_fixture(atoi(argv[2]),(unsigned)atoi(argv[3]));
    if (argc==4 && !strcmp(argv[1],"dynamic-opacity")) return dynamic_opacity_fixture(atoi(argv[2]),atoi(argv[3])!=0);
    if (argc!=4) return 2;
    FILE *shader=fopen(argv[1],"rb"); if (!shader) return 3;
    fseek(shader,0,SEEK_END); long size=ftell(shader); rewind(shader);
    void *tokens=malloc((size_t)size); CHECK(fread(tokens,1,size,shader)==(size_t)size); fclose(shader);
    fixture_shader=hash_bytes(1469598103934665603ull,tokens,(size_t)size); free(tokens);
    CHECK(program(fixture_shader));
    mtl=MTLCreateSystemDefaultDevice();
    if (!rt_scene_supported(mtl)) { puts("SKIP: hardware ray tracing unavailable"); return 3; }
    queue=[mtl newCommandQueue]; G=calloc(1,16*1024*1024);
    char logdir[1024]; snprintf(logdir,sizeof logdir,"%s",argv[3]);
    char *slash=strrchr(logdir,'/'); if (slash) *slash=0;
    diag_on=1; diag_dir=slash?logdir:".";
    packing();
    int result=gpu(atoi(argv[2]),argv[3]);
    free(G); return result;
} }

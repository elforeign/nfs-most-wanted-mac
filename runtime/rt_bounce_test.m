#define RT_SCENE_BOUNCE_FIXTURE 1
#define main rt_scene_fixture_main
#include "rt_scene_test.m"
#undef main
#include "rt_bounce.m"

// The fixture includes the production update, reduction and forward gather.
uint64_t frame_serial;
uint32_t q_active;
int daynight_bounce_live(void) { return 0; }
int diag_car_state(float p[3],float *s) { return 0; }
void lighting_particle_scene(float a[3],float r[3],float d[3]) {}
float daynight_headlight_scale(void) { return 1; }
float daynight_lamp_level(void) { return 0; }
const NightLamp *night_lamps_current(unsigned *n) { *n=0; return NULL; }
int postfx_look_variant(const char *s) { return 0; }
int postfx_look_listed(const char *s) { return 0; }
int headlights_material(uint64_t hash) { return hash!=0; }
id<MTLLibrary> pipeline_library_source(NSString *source,const char *pass,NSError **error) {
    return [mtl newLibraryWithSource:source options:nil error:error];
}

typedef struct {
    float vertices[84][3];
    uint32_t normals[28];
    unsigned count;
} FixtureMesh;

static void triangle(FixtureMesh *m,simd_float3 a,simd_float3 b,simd_float3 c) {
    unsigned i=m->count++;
    memcpy(m->vertices[3*i],&a,12);
    memcpy(m->vertices[3*i+1],&b,12);
    memcpy(m->vertices[3*i+2],&c,12);
    simd_float3 n=.5f*(simd_normalize(simd_cross(b-a,c-a))+1);
    const float rgb[3]={n.x,n.y,n.z};
    m->normals[i]=rt_bounce_pack_rgb(rgb);
}

static void quad(FixtureMesh *m,simd_float3 a,simd_float3 b,simd_float3 c,simd_float3 d) {
    triangle(m,a,b,c);
    triangle(m,c,d,a);
}

static void box(FixtureMesh *m,simd_float3 center,simd_float3 half) {
    for (unsigned k=0;k<3;++k) for (unsigned j=0;j<2;++j) {
        simd_float3 p=center,u={0},v={0};
        p[k]+=(j?1.f:-1.f)*half[k];
        u[(k+1)%3]=half[(k+1)%3];
        v[(k+2)%3]=half[(k+2)%3];
        if (j) quad(m,p-u-v,p+u-v,p+u+v,p-u+v);
        else quad(m,p-u-v,p-u+v,p+u+v,p+u-v);
    }
}

static NSArray *fixture_scene(FixtureMesh *mesh) {
    id<MTLBuffer> vertices=[mtl newBufferWithBytes:mesh->vertices length:mesh->count*36
        options:MTLResourceStorageModeShared];
    MTLAccelerationStructureTriangleGeometryDescriptor *g=[MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    g.vertexBuffer=vertices; g.vertexStride=12; g.triangleCount=mesh->count; g.opaque=YES;
    MTLPrimitiveAccelerationStructureDescriptor *bd=[MTLPrimitiveAccelerationStructureDescriptor descriptor];
    bd.geometryDescriptors=@[g];
    RTWBuild *world=[RTWBuild new]; world->descriptor=bd;
    RTWBuildCost cost={0};
    id<MTLBuffer> scratch=nil;
    if (!rtw_build(queue,@[world],@[],&scratch,&cost)) abort();

    MTLAccelerationStructureInstanceDescriptor row;
    rtw_instance(&row,0,rtw_identity,NO);
    id<MTLBuffer> descriptors=[mtl newBufferWithBytes:&row length:sizeof row options:MTLResourceStorageModeShared];
    MTLInstanceAccelerationStructureDescriptor *td=[MTLInstanceAccelerationStructureDescriptor descriptor];
    td.instancedAccelerationStructures=@[world->compact];
    td.instanceCount=1; td.instanceDescriptorBuffer=descriptors;
    RTWBuild *top=[RTWBuild new]; top->descriptor=td;
    if (!rtw_build(queue,@[top],td.instancedAccelerationStructures,&scratch,&cost)) abort();
    RTBounceGeometry geom={0,rt_bounce_pack_rgb((float[]){1,1,1})};
    RTBounceInstance instance={.basis={{1,0,0},{0,1,0},{0,0,1}}};
    NSArray *data=@[
        [mtl newBufferWithBytes:&instance length:sizeof instance options:MTLResourceStorageModeShared],
        [mtl newBufferWithBytes:&geom length:sizeof geom options:MTLResourceStorageModeShared],
        [mtl newBufferWithBytes:mesh->normals length:mesh->count*4 options:MTLResourceStorageModeShared]
    ];
    return @[top->compact,@[world->compact],data];
}

static id<MTLComputePipelineState> read_pipeline(BOOL ignore_facing_support) {
    NSString *source=@("#include <metal_stdlib>\nusing namespace metal;\n" RT_BOUNCE_GATHER_MSL
    "kernel void fixture_read(const device BounceProbe *grid [[buffer(0)]],"
    " constant int4 &base [[buffer(1)]], device float4 *result [[buffer(2)]],"
    " constant float4 *points [[buffer(3)]], uint i [[thread_position_in_grid]]) {"
    " float3 normal=points[i].w>0 ? float3(1,0,0) : float3(0,0,-1);"
    " result[i]=bounce_gather(points[i].xyz,normal,grid,base,.1f); }\n");
    if (ignore_facing_support)
        source=[source stringByReplacingOccurrencesOfString:@"support/max(.45f,facing)" withString:@"support"];
    NSError *error=nil;
    id<MTLLibrary> lib=[mtl newLibraryWithSource:source options:nil error:&error];
    id<MTLComputePipelineState> p=[mtl newComputePipelineStateWithFunction:[lib newFunctionWithName:@"fixture_read"] error:&error];
    if (!p) fprintf(stderr,"fixture gather: %s\n",error.localizedDescription.UTF8String);
    return p;
}

typedef struct {
    simd_int4 base;
    simd_float4 points[4];
} FixtureRead;

static void encode_read(id<MTLCommandBuffer> cb,const void *bytes,size_t size,NSArray *resources) {
    const FixtureRead *r=bytes;
    id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder];
    [e setComputePipelineState:resources[0]];
    [e setBuffer:resources[1] offset:0 atIndex:0];
    [e setBytes:&r->base length:sizeof r->base atIndex:1];
    [e setBuffer:resources[2] offset:0 atIndex:2];
    [e setBytes:r->points length:sizeof r->points atIndex:3];
    [e dispatchThreads:MTLSizeMake(4,1,1) threadsPerThreadgroup:MTLSizeMake(4,1,1)];
    [e endEncoding];
}

static unsigned cells(BounceUpdate *u,int x) {
    unsigned n=u->jobs;
    for (int z=-1;z<=1;++z)
        for (int y=0;y<=1;++y)
            for (int dx=0;dx<=1;++dx)
                u->params.jobs[n++]=(simd_int4){x+dx,y,z,0};
    u->jobs=n;
    return n;
}

static void fixture(BouncePipeline *p,id<MTLComputePipelineState> read,NSArray *scene,
                    unsigned controls,BOOL tunnel,simd_float4 actual[4],float *origin_z) {
    BounceUpdate u={0};
    u.params.base=(simd_int4){-4,-4,-1,1};
    u.params.time.x=.1f;
    u.params.flags=(simd_uint4){1,controls,1,5};
    // The exterior lamp reaches the sealed room if the visibility rays are omitted.
    u.params.lights[0]=(RTBounceEmitter){.position={8,0,4,40},.rgb={12,12,12,0},.shape={70,18,0,0}};
    if (controls&8) memset(u.params.lights[0].rgb,0,3*sizeof(float));
    cells(&u,tunnel?-2:0);
    if (tunnel) cells(&u,2);
    id<MTLBuffer> grid=[mtl newBufferWithLength:PROBES*PROBE_BYTES options:MTLResourceStorageModeShared];
    memset(grid.contents,0,grid.length);
    id<MTLBuffer> output=[mtl newBufferWithLength:4*sizeof(simd_float4) options:MTLResourceStorageModeShared];
    NSArray *r=@[p->state,grid,scene[0],scene[0],p->world,p->vehicles,p->empty,p->empty,scene[1],scene[1],scene[2]];
    id<MTLCommandBuffer> cb=rt_command_buffer();
    rt_native_encode(cb,encode_update,&u,sizeof u,r);
    FixtureRead samples={.base=u.params.base};
    float x=tunnel?-8:0;
    samples.points[0]=(simd_float4){x+.2f,.2f,.2f,-1};
    samples.points[1]=(simd_float4){x+.4f,.4f,.2f,-1};
    samples.points[2]=tunnel ? (simd_float4){x+.8f,.2f,.2f,-1} : (simd_float4){.6f,.2f,.2f,1};
    samples.points[3]=(simd_float4){tunnel?8.2f:.2f,.2f,.2f,-1};
    rt_native_encode(cb,encode_read,&samples,sizeof samples,@[read,grid,output]);
    [cb commit];
    [cb waitUntilCompleted];
    id<MTLCommandBuffer> done=rt_on?((RTCmd *)cb)->real:cb;
    if (done.status!=MTLCommandBufferStatusCompleted) {
        fprintf(stderr,"bounce fixture: %s\n",done.error.localizedDescription.UTF8String);
        abort();
    }
    memcpy(actual,output.contents,output.length);
    if (origin_z) {
        const uint8_t *bytes=grid.contents;
        memcpy(origin_z,bytes+sizeof(simd_int4)+2*sizeof(float),sizeof *origin_z);
    }
}

int main(void) { @autoreleasepool {
    mtl=MTLCreateSystemDefaultDevice();
    if (!rt_scene_supported(mtl)) return 3;
    queue=[mtl newCommandQueue];
    BouncePipeline *p=new_pipeline(mtl);
    id<MTLComputePipelineState> read=read_pipeline(NO), old_support=read_pipeline(YES);
    if (!p || !read || !old_support || !bounce_filters(p,nil,nil)) return 1;

    FixtureMesh room={0}, tunnel={0}, floor={0};
    box(&room,(simd_float3){0},(simd_float3){9,9,5});
    box(&tunnel,(simd_float3){-8,0,0},(simd_float3){3.8f,5,3});
    quad(&tunnel,(simd_float3){-4,-15,-2},(simd_float3){20,-15,-2},
                 (simd_float3){20,15,-2},(simd_float3){-4,15,-2});
    quad(&floor,(simd_float3){-10,-10,.1f},(simd_float3){10,-10,.1f},
                (simd_float3){10,10,.1f},(simd_float3){-10,10,.1f});
    NSArray *unit=fixture_scene(&room), *sealed=fixture_scene(&tunnel), *slab=fixture_scene(&floor);
    simd_float4 reference[5][4];
    rt_init();
    if (!rt_on) return 1;
    for (int recorded=0;recorded<2;++recorded) {
        rt_on=recorded;
        simd_float4 value[5][4];
        fixture(p,read,unit,4,NO,value[0],NULL);
        fixture(p,read,unit,6,NO,value[1],NULL);
        fixture(p,read,sealed,0,YES,value[2],NULL);
        fixture(p,read,sealed,1,YES,value[3],NULL);
        fixture(p,read,sealed,8,YES,value[4],NULL);
        float origin_z;
        simd_float4 unused[4];
        fixture(p,read,slab,4,NO,unused,&origin_z);
        CHECK(fabsf(origin_z-.18f)<.001f);
        simd_float4 unnormalized[4];
        fixture(p,old_support,unit,4,NO,unnormalized,NULL);
        CHECK(value[0][2].w>.45f && unnormalized[2].w<.05f);
        float error=0, broken=0, dark=0, open=0;
        for (unsigned i=0;i<4;++i) {
            CHECK(value[0][i].w>.45f && value[1][i].w>.45f);
            CHECK(value[2][i].w>.12f && value[3][i].w>.12f);
            for (unsigned c=0;c<3;++c) {
                error=fmaxf(error,fabsf(value[0][i][c]-1));
                broken=fmaxf(broken,fabsf(value[1][i][c]-(float)M_PI));
            }
            if (i<3) {
                dark=fmaxf(dark,value[2][i].x);
                open=fmaxf(open,value[3][i].x);
            }
        }
        float exterior=value[2][3].x;
        CHECK(error<=.02f && broken<=.02f);
        CHECK(exterior>.01f && dark<=.01f*exterior && open>.01f*exterior);
        CHECK(value[4][3].w==value[2][3].w && value[4][3].x==0);
        printf("%s white=%.6f no_lambert=%.6f tunnel=%.6f exterior=%.6f no_occlusion=%.6f muted_lamp=%.6f relocated_z=%.6f\n",
               recorded?"recorded":"direct",value[0][0].x,value[1][0].x,dark,exterior,open,value[4][3].x,origin_z);
        printf("%s lateral_sill_coverage=%.6f unnormalized_support=%.6f\n",
               recorded?"recorded":"direct",value[0][2].w,unnormalized[2].w);
        fflush(stdout);
        if (!recorded) memcpy(reference,value,sizeof reference);
        else CHECK(!memcmp(reference,value,sizeof reference));
    }
    const uint8_t bgra[]={0,0,255,255, 255,0,0,0};
    CHECK(rt_bounce_texture_average(21,2,1,bgra,sizeof bgra)==1023);
    uint8_t bc1[]={0,0,0,0xf8,0xfd,0xff,0xff,0xff};
    CHECK(rt_bounce_texture_average(0x31545844,4,4,bc1,sizeof bc1)==1023);
    printf("probe checks=%u failures=%u\n",checks,failures);
    return failures!=0;
}}

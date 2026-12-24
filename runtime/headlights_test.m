/* Production Metal fixture. Driven by headlights_test.py; no game process. */
#import <Foundation/Foundation.h>
#include <glob.h>
#include <stdarg.h>
#ifndef HEADLIGHTS_SOURCE
#define HEADLIGHTS_SOURCE "headlights.m"
#endif
#include HEADLIGHTS_SOURCE
#include "headlights_compat.inc"
#include "roadfilm.m"
#include "headlights_culling.inc"
#include "night_lamps.h"

uint8_t *G;
int daynight_grid_lamps(int begin) { (void)begin; return 0; }
Device dev;
id<MTLDevice> mtl;
id<MTLCommandQueue> queue;
id<MTLCommandBuffer> cmd;
id<MTLRenderCommandEncoder> enc;
uint64_t frame_serial=71;
int pass_dirty=1,diag_on,gpt_on;
static int fixture_samples=1;
static uint64_t sky_passes;
static int ray_requested;
static unsigned ray_maps,sky_ray_maps;
int render_msaa_samples(void) { return fixture_samples; }
void f_006DE210_orig(Cpu *c) {
    sky_passes=counters.passes;
    sky_ray_maps=ray_maps;
    c->esp+=4;
}
void gpt_render(MTLRenderPassDescriptor *pass,const char *fmt,...) {(void)pass;(void)fmt;}
void gpt_name(id<MTLCommandEncoder> encoder) {(void)encoder;}
uint32_t q_active;
static float lamp_level=1;
float daynight_lamp_level(void){return lamp_level;}
static float night_scale=1;
int rt_shadow_requested(void) { return ray_requested; }
int rt_shadow_beams(const HLGpuLamp lamps[2]) { (void)lamps; ray_maps+=ray_requested; return ray_requested; }
id<MTLTexture> rt_shadow_beam_map(unsigned light) { (void)light; return nil; }
float daynight_headlight_scale(void){return night_scale;}
int daynight_lamps_active;
const NightLamp *night_lamps_current(unsigned *count){*count=0;return NULL;}
MatWaterDraw mat_water_draw;
MatGrassDraw mat_grass_draw;
MatTreesDraw mat_trees_draw;
Obj *obj(uint32_t g){(void)g;return NULL;}
RenderTex *gpu_tex(Obj *o){(void)o;return NULL;}
static unsigned checks,failures,guest_calls,guest_allocations,texture_allocations,draws;
static unsigned main_draws,main_guest,main_allocations,main_textures;
static const char *mutation;
static int blocker,queued,missing_caster,floor_receiver;
static unsigned selected,tree_visits;
static unsigned injected_rows;
static int overflow_second,fail_workspace;
static SmResult world_vs,world_ps;
static id<MTLFunction> native_vs,projected_vs,caster_vs,native_ps,projected_ps;
static id<MTLTexture> diffuse,output;
static id<MTLSamplerState> sampler;
static id<MTLDepthStencilState> depth_state_fixture;
static float centre[3],receiver_normal[3],translation[3];
static float camera_vp[4][4],halfwidth=.0001f;

#define CHECK(x) do{++checks;if(!(x)){++failures;if(failures<15)fprintf(stderr,"line %d: %s\n",__LINE__,#x);}}while(0)
static int near(double a,double b,double tolerance){return isfinite(a)&&fabs(a-b)<=tolerance;}
@interface HLDevice : NSObject { @public id<MTLDevice> real; }
@end
@implementation HLDevice
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d { ++texture_allocations;return [real newTextureWithDescriptor:d]; }
- (id)forwardingTargetForSelector:(SEL)s {return real;}
@end
static const char *held_variant;static int listed_on,listed_night;
int postfx_look_variant(const char *s){return held_variant&&!strcmp(s,held_variant);}
int postfx_look_listed(const char *s){return (listed_on&&!strcmp(s,"headlighton"))||(listed_night&&!strcmp(s,"beamnew"));}
/* D3D9 reference counts as d3d9.m keeps them: the device owns one reference
 * per binding. A count reaching zero frees the object (freed_bound counts a
 * free while the device or the snapshot still names it). */
static uint32_t ref_guest[8];static int ref_count[8],freed_bound,emulate_bind;
static int *refs(uint32_t g){for(int i=0;i<8;++i)if(ref_guest[i]==g)return &ref_count[i];for(int i=0;i<8;++i)if(!ref_guest[i]){ref_guest[i]=g;return &ref_count[i];}abort();}
void d3d9_addref_guest(uint32_t g){++*refs(g);}
void d3d9_release_guest(uint32_t g){if(--*refs(g)==0)++freed_bound;}
static void guest_bind(uint32_t *slot,uint32_t g){if(*slot==g)return;if(g)d3d9_addref_guest(g);uint32_t old=*slot;*slot=g;if(old)d3d9_release_guest(old);}
void diag_event(const char *s,...){(void)s;}
int diag_shot_due(uint64_t frame){(void)frame;return 0;}
uint32_t gmalloc_try(uint32_t n){
    ++guest_allocations;CHECK(n<3000000);
    if(n>1500000&&fail_workspace)return 0;
    return n>1500000?0x400000:0x200000;
}
void gfree(uint32_t p){CHECK(!p||p==0x200000);}
void end_encoder(void){if(enc){[enc endEncoding];enc=nil;}pass_dirty=1;}
void ensure_cmd(void){if(!cmd)cmd=[queue commandBuffer];}
static void finish(void){end_encoder();if(cmd){[cmd commit];[cmd waitUntilCompleted];CHECK(cmd.status==MTLCommandBufferStatusCompleted);cmd=nil;}}
static id<MTLLibrary> library(const char *s){NSError *e=nil;id<MTLLibrary> l=[mtl newLibraryWithSource:[NSString stringWithUTF8String:s] options:nil error:&e];if(!l){fprintf(stderr,"MSL: %s\n",e.localizedDescription.UTF8String);exit(2);}return l;}
static char *mutate(char *s){
    if(!mutation)return s;
    const char *old=NULL,*replacement=NULL;
    if(!strcmp(mutation,"projection")){old="return hl_linear(saturate(albedo))*e*";replacement="return hl_linear(saturate(albedo))*0.0f*e*";}
    if(!strcmp(mutation,"falloff")){old="fade/(r*r)*hl_visibility";replacement="fade/r*hl_visibility";}
    if(!strcmp(mutation,"shadows")){old="fade/(r*r)*hl_visibility(p,gn,l,map)";replacement="fade/(r*r)*1.0f";}
    if(!strcmp(mutation,"absolute")){old="float4 q=hl_transform(float4(p-l.position.xyz,0),l.vp);q.z-=.1f*hl_depth_a(l);return q;";replacement="return hl_transform(float4(p,1),l.vp);";}
    if(old){CHECK(strstr(s,old));CHECK(hl_edit(&s,old,replacement));}return s;
}
static SmResult translate(const char *path){FILE *f=fopen(path,"rb");if(!f){fprintf(stderr,"missing %s\n",path);exit(3);}fseek(f,0,SEEK_END);long n=ftell(f);rewind(f);uint32_t *words=malloc(n);CHECK(fread(words,1,n,f)==(size_t)n);fclose(f);SmOptions o;sm_default_options(&o);SmResult r={0};if(sm_translate(words,n/4,&o,&r)){fprintf(stderr,"translate: %s\n",r.error);exit(2);}free(words);return r;}
static id<MTLRenderPipelineState> pipeline(id<MTLFunction> vs,id<MTLFunction> ps,int shadow){
    MTLVertexDescriptor *v=[MTLVertexDescriptor vertexDescriptor];
    for(int i=0;i<4;++i){v.attributes[i].format=MTLVertexFormatFloat4;v.attributes[i].offset=i*16;v.attributes[i].bufferIndex=0;}
    v.layouts[0].stride=64;
    MTLRenderPipelineDescriptor *p=[MTLRenderPipelineDescriptor new];p.vertexFunction=vs;p.fragmentFunction=ps;p.vertexDescriptor=v;
    p.colorAttachments[0].pixelFormat=shadow?MTLPixelFormatR8Unorm:MTLPixelFormatRGBA32Float;
    if(shadow){p.colorAttachments[0].writeMask=MTLColorWriteMaskNone;p.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;}
    NSError *e=nil;id<MTLRenderPipelineState> result=[mtl newRenderPipelineStateWithDescriptor:p error:&e];
    if(!result){fprintf(stderr,"pipeline: %s\n",e.localizedDescription.UTF8String);exit(2);}return result;
}
static void set_named(const SmResult *r,const char *name,float constants[256][4],float x,float y,float z,float w){int i=hl_reg(r,name,1);if(i>=0){constants[i][0]=x;constants[i][1]=y;constants[i][2]=z;constants[i][3]=w;}}
static void constants(void){
    memset(dev.vsc,0,sizeof dev.vsc);int i=hl_reg(&world_vs,"WorldViewProj",4);CHECK(i>=0);
    for(int col=0;col<4;++col)for(int row=0;row<4;++row)dev.vsc[i+col][row]=camera_vp[row][col];
    set_named(&world_vs,"LocalLightVec",dev.vsc,0,0,1,0);
    set_named(&world_vs,"LocalEyePos",dev.vsc,centre[0]+1,centre[1]+1,centre[2]+1,1);
    set_named(&world_vs,"Fog_Const_3",dev.vsc,0,1,0,0);
    set_named(&world_vs,"Fog_One_Over_BrBm",dev.vsc,1,1,1,0);
    /* Native baseline black, with a nontrivial unchanged alpha. */
    set_named(&world_vs,"AmbientColour",dev.vsc,0,0,0,1);
    double m[4][4];for(int r=0;r<4;++r)for(int c=0;c<4;++c)m[r][c]=camera_vp[r][c];CHECK(hl_set_view(m));
}
/* A sign 60 m ahead at kilometre coordinates, placed by a float WorldViewProj as the game does it. */
static void placement_precision(void){
    double worst=0;
    for(int n=0;n<720;++n){
        double a=n*.0087266,ca=cos(a),sa=sin(a),eye[3]={2500+n*1.37,1800-n*.91,60+n*.01},s=1.2,near=.5,far=10000;
        double v[4][4]={{-sa,0,ca,0},{ca,0,sa,0},{0,1,0,0},{0}},p[4][4]={{s,0,0,0},{0,s*1.78,0,0},{0,0,far/(far-near),1},{0,0,-near*far/(far-near),0}};
        for(int j=0;j<3;++j)for(int k=0;k<3;++k)v[3][j]-=eye[k]*v[k][j];v[3][3]=1;
        float vp[4][4];double vpd[4][4];
        for(int i=0;i<4;++i)for(int j=0;j<4;++j){double t=0;for(int k=0;k<4;++k)t+=(float)v[i][k]*(double)(float)p[k][j];vpd[i][j]=vp[i][j]=(float)t;}
        CHECK(hl_set_view(vpd));
        double b=n*.37,cb=cos(b),sb=sin(b);float w[4][4]={{(float)cb,(float)sb,0,0},{(float)-sb,(float)cb,0,0},{0,0,1,0},{(float)(eye[0]+60*ca),(float)(eye[1]+60*sa),(float)eye[2],1}},c[4][4];
        for(int i=0;i<4;++i)for(int j=0;j<4;++j){float t=0;for(int k=0;k<4;++k)t+=w[i][k]*vp[k][j];c[j][i]=t;}
        double out[4][4];hl_object_world(c,out);
        for(int i=0;i<4;++i)for(int j=0;j<4;++j)worst=fmax(worst,fabs(out[i][j]-w[i][j])*1000);
    }
    printf("headlights: placed object error %.3f mm\n",worst);
    CHECK(worst<5);   // the ray shadow margin is 25 mm; the old full inverse gave 200-2000 mm
}
typedef struct {float position[4],normal[4],colour[4],uv[4];} Vertex;
static void bind_native(id<MTLRenderCommandEncoder> e,Vertex *v,unsigned n){
    [e setVertexBytes:v length:n*sizeof *v atIndex:0];
    [e setVertexBytes:dev.vsc length:sizeof dev.vsc atIndex:16];
    int ints[64]={0},bools[16]={0};[e setVertexBytes:ints length:sizeof ints atIndex:17];[e setVertexBytes:bools length:sizeof bools atIndex:18];
    SmVSAux va={0};va.point_size=1;[e setVertexBytes:&va length:sizeof va atIndex:19];
    float ps[224][4]={0};[e setFragmentBytes:ps length:sizeof ps atIndex:0];
    [e setFragmentBytes:ints length:sizeof ints atIndex:1];[e setFragmentBytes:bools length:sizeof bools atIndex:2];
    SmPSAux pa={0};[e setFragmentBytes:&pa length:sizeof pa atIndex:3];
    [e setFragmentTexture:diffuse atIndex:0];[e setFragmentSamplerState:sampler atIndex:0];[e setCullMode:MTLCullModeNone];
}
static Vertex vertex(float x,float y,float z){Vertex v={{x,y,z,1},{receiver_normal[0],receiver_normal[1],receiver_normal[2],0},{0,0,0,.6f},{.5f,.5f,0,0}};return v;}
static void shadow_geometry(void){
    HLConstants k;int admitted=headlights_draw(&world_vs,0x8abb0769bddd41b4ULL,0,&k);CHECK(admitted==HL_CASTER);
    if(!admitted)return;
    if(missing_caster)return;
    Vertex v[6];
    float x=translation[0],y=translation[1],z=translation[2];
    /* Three different blocker orientations/topologies, outside the tiny main
     * camera's receiver footprint. A car front is a closed box's near face. */
    if(blocker==4){v[0]=vertex(x-20,centre[1],z+1);v[1]=vertex(x+20,centre[1],z+1);v[2]=vertex(x+20,centre[1],z+110);v[3]=v[0];v[4]=v[2];v[5]=vertex(x-20,centre[1],z+110);}
    else if(blocker==2){v[0]=vertex(x-3,y-.1f,z+1);v[1]=vertex(x+3,y-.1f,z+1);v[2]=vertex(x+3,y-.1f,z+20);v[3]=v[0];v[4]=v[2];v[5]=vertex(x-3,y-.1f,z+20);}
    else {float w=blocker==3?1:4,h=blocker==3?.5f:4,d=blocker==3?12:10;
        v[0]=vertex(x-w,y-h,z+d);v[1]=vertex(x+w,y-h,z+d);v[2]=vertex(x+w,y+h,z+d);v[3]=v[0];v[4]=v[2];v[5]=vertex(x-w,y+h,z+d);}
    ensure_cmd();if(!enc)enc=headlights_encoder(cmd);
    [enc setRenderPipelineState:pipeline(caster_vs,native_ps,1)];[enc setDepthStencilState:depth_state_fixture];
    [enc setViewport:(MTLViewport){0,0,HL_MAP_SIZE,HL_MAP_SIZE,0,1}];
    bind_native(enc,v,6);headlights_bind(enc,&k,0);
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];++draws;headlights_drawn(0);
}
void f_006BE800(Cpu *c){(void)c;abort();} // no transformed BVH bounds
void f_004FCA70(Cpu *c){f_006CF2B0(c);}
void f_00729120(Cpu *c){
    CHECK(M32(c->esp+4)==7);++selected;c->esp+=16;
}
static unsigned visible(float x,float y,float z) {
    float lo[3]={x-.01f,y-.01f,z-.01f},hi[3]={x+.01f,y+.01f,z+.01f};
    memcpy(G+0x1b0000,lo,12);memcpy(G+0x1b0010,hi,12);
    Cpu c={.ecx=0x919650,.esp=0x1a0000,.cw=0x37f};M32(c.esp)=0xdead;
    M32(c.esp+4)=0x1b0000;M32(c.esp+8)=0x1b0010;M32(c.esp+12)=0;
    f_006CF2B0(&c);CHECK(c.esp==0x1a0010);return c.eax;
}
static void cull_planes(void){
    uint32_t platform=M32(0x919650);uint8_t saved[0x60];memcpy(saved,G+platform+0x140,sizeof saved);
    HLGpuLamp camera={0};for(int r=0;r<4;++r)for(int c=0;c<4;++c)camera.vp[c][r]=camera_vp[r][c];
    CHECK(hl_planes(platform,&camera));CHECK(!visible(centre[0],centre[1],10));
    HLLamp lamp={.right={1,0,0},.up={0,1,0},.forward={0,0,1},.enabled=1};HLGpuLamp gpu;
    headlights_pack_lamp(&lamp,&gpu);CHECK(hl_planes(platform,&gpu));
    CHECK(visible(0,0,25));CHECK(!visible(100,0,25));CHECK(!visible(0,0,-25));CHECK(!visible(0,0,121));CHECK(!visible(0,0,.05f));
    CHECK(!visible(0,10,25));CHECK(visible(5,-1,25));
    memcpy(G+platform+0x140,saved,sizeof saved);
}
uint32_t call_guest(Cpu *c,uint32_t address,int n,const uint32_t *args){
    ++guest_calls;
    switch(address){
    case 0x100001:return 0x110000;
    case 0x100002:return 1234;
    case 0x100003:{CHECK(n==1);float pose[16]={0,0,1,0,1,0,0,0,0,1,0,0,translation[0],translation[1],translation[2],1};memcpy(G+args[0],pose,64);return 0;}
    case 0x004FAE40:CHECK(n==3);M32(args[1]+0x80)=args[0];M32(args[1]+0x84)=args[2]|0x12;return 0;
    case 0x00729640:{
        CHECK(n==1);CHECK(c->ecx==0x140000);CHECK(M32(args[0]+0xc4)==UINT32_MAX);
        Cpu guest=*c;guest.esp=0x1a0000;guest.cw=0x37f;M32(guest.esp)=0xdead;M32(guest.esp+4)=args[0];
        unsigned before=selected;f_00729640(&guest);CHECK(guest.esp==0x1a0008);++tree_visits;
        if(injected_rows&&prepared.lamps[cast_index].right[3]>AUTOBEAM_LOW_RANGE) {
            uint32_t end=M32(args[0]+0x90),start=M32(args[0]+0x88);
            unsigned capacity=(end-start)/12;
            unsigned rows=overflow_second&&cast_index==1?capacity:injected_rows;
            if(rows>capacity)rows=capacity;
            M32(args[0]+0x8c)=start+12*rows;
            CHECK(M32(0x915F84)+64*rows<M32(0x915F88));
        }
        queued=blocker&&selected>before;return 0;
    }
    case 0x00723FA0: {
        CHECK(n==2&&args[1]==0x20);HLCounters before=counters;
        headlights_prepare(c,args[0],args[1]);CHECK(!memcmp(&before,&counters,sizeof counters));
        M32(args[0]+0x54)+=5;return 0;
    }
    case 0x006E2F50:if(queued){shadow_geometry();queued=0;}return 0;
    case 0x100004:CHECK(n==2&&args[1]==0);return 0;
    case 0x100006:if(emulate_bind)guest_bind(&dev.indices,0xB000);return 0;
    case 0x100005:case 0x100007:case 0x100008:case 0x100009:return 0;
    default:fprintf(stderr,"unexpected guest %08x\n",address);exit(2);
    }
}
static void sky_schedule_case(int samples, float level, int original, unsigned before_sky, unsigned total) {
    const uint32_t cull=0x160000, view=0x919650;
    Cpu sky={.esp=cull-0xf0}, scenery={.esp=cull-0xec,.ecx=cull};
    M32(sky.esp)=0x006DED21u;
    M32(scenery.esp)=0x006DED37u;
    fixture_samples=samples;
    lamp_level=level;
    diag_on=original||getenv("BOOT_DIAG_BEAM_PROFILE")!=NULL;
    held_variant=original ? "beamskyorig" : NULL;
    ++frame_serial;
    uint64_t start=counters.passes;
    f_006DE210(&sky);
    CHECK(sky_passes-start==before_sky);
    CHECK(sky.esp==cull-0xec);
    headlights_prepare(&scenery,view,0x20);
    CHECK(counters.passes-start==total);
    CHECK(valid==(total>0));
    printf("sky schedule: %dx, level %.0f, original %d, maps before sky %llu, total %llu\n",
           samples,level,original,(unsigned long long)(sky_passes-start),
           (unsigned long long)(counters.passes-start));
    fixture_samples=1;
    lamp_level=1;
    diag_on=0;
    held_variant=NULL;
}

// Ray beam maps keep the raster schedule: one generation per frame, before the sky opens the
// multisampled scene pass, and the scenery call reuses it. The held original order is the broken control.
static void sky_ray_case(int samples, int original, unsigned before_sky) {
    const uint32_t cull=0x160000, view=0x919650;
    Cpu sky={.esp=cull-0xf0}, scenery={.esp=cull-0xec,.ecx=cull};
    M32(sky.esp)=0x006DED21u;
    M32(scenery.esp)=0x006DED37u;
    fixture_samples=samples;
    ray_requested=1;night_scale=8192;diag_on=1;listed_night=1;
    held_variant=original ? "beamskyorig" : NULL;
    if(!cookie) {
        MTLTextureDescriptor *td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:1 height:1 mipmapped:NO];
        cookie=[mtl newTextureWithDescriptor:td];
    }
    ++frame_serial;
    uint64_t passes=counters.passes;
    unsigned start=ray_maps;
    f_006DE210(&sky);
    CHECK(sky_ray_maps-start==before_sky);
    CHECK(sky.esp==cull-0xec);
    headlights_prepare(&scenery,view,0x20);
    CHECK(ray_maps-start==1);
    CHECK(valid&&ray_receiver);
    CHECK(counters.passes==passes);
    printf("ray sky schedule: %dx, original %d, ray maps before sky %u, total %u\n",
           samples,original,sky_ray_maps-start,ray_maps-start);
    fixture_samples=1;
    ray_requested=0;night_scale=1;diag_on=0;listed_night=0;
    held_variant=NULL;
}

static void game_fixture(void){
    G=calloc(1,16*1024*1024);CHECK(G!=NULL);
    const uint32_t view=0x919650,platform=0x150000,camera=0x151000,conn=0x120000,info=0x121000;
    M32(view)=platform;M32(view+4)=1;MF32(view+0xc)=512;M32(view+0x40)=camera;M32(0x925E90)=6;
    M32(0x92D87C)=0x100000;M32(0x92D884)=1;M32(0x100000)=0x101000;M32(0x101000)=0x102000;M32(0x102004)=0x100001;
    M32(0x110000)=0x111000;M32(0x111070)=0x100002;
    M32(0x9B37CC)=0x112000;M32(0x9B37D4)=1;M32(0x112000)=conn;
    M32(conn)=0x113000;M32(0x113018)=0x100003;M32(0x11300c)=0x100004;M32(conn+0x30)=1234;M32(conn+0x28)=3;M32(conn+0x44)=info;
    M32(info+0x1620)=3;M32(info+0x104)=0x130000;
    M32(0x130000)=0x130100;M32(0x130100)=info+0x104;
    M32(0x130008)=0x9DB90133;M32(0x130108)=0xD09091C6;
    /* Chassis +X forward -> world +Z; chassis +Z up -> world +Y. */
    MF32(0x130020)=MF32(0x130120)=1;
    M32(0x9AA478)=0x140000;M32(0x140000)=0x9AA478;M32(0x140028)=0x141000;
    float bounds[6]={-4,-4,9,4,4,11};memcpy(G+0x141000,bounds,sizeof bounds);
    M16(0x141018)=1;M16(0x14101a)=7;MF32(0x8933d4)=.5f;
    M32(0x160000+0x9c0)=1;M32(0x160080)=view;
    M32(0x93DEBC)=0x170000;M32(0x170000)=0x170100;
    M32(0x170104)=0x100005;M32(0x170108)=0x100006;
    M32(0x982BDC)=0x180000;M32(0x180000)=0x180100;M32(0x18025c)=0x100007;
    M32(0x170048)=0x190000;M32(0x190000)=0x190100;M32(0x1901fc)=0x100008;M32(0x19020c)=0x100009;
    /* Render-target table entry 0 (back buffer, view id 1) is eViews[1]+0x60; entry 1 is the road reflection. */
    M32(view+0x60)=0x93DAB8;M32(0x93DAB8)=0;M32(0x93DABC)=1;M32(0x93DAD4)=1;M32(0x93DAD8)=4;
    M32(0x982A20)=0x93DAB8;
    dev.rs[7]=dev.rs[14]=1;dev.rs[168]=15;
    for(int i=0;i<4;++i)MF32(platform+0x80+i*20)=1;
}
static void install_camera(float distance,float h,float v){
    double hr=h*M_PI/180,vr=v*M_PI/180;
    double p[3]={distance*cos(vr)*sin(hr),distance*sin(vr),distance*cos(vr)*cos(hr)};
    for(int i=0;i<3;++i){centre[i]=translation[i]+p[i];receiver_normal[i]=-p[i]/distance;}
    memset(camera_vp,0,sizeof camera_vp);
    camera_vp[0][0]=camera_vp[1][1]=1/halfwidth;camera_vp[2][2]=1;camera_vp[3][3]=1;
    camera_vp[3][0]=-centre[0]/halfwidth;camera_vp[3][1]=-centre[1]/halfwidth;camera_vp[3][2]=.5f-centre[2];
    constants();
    float *plat=(float *)(G+M32(0x919650)+0x80);memcpy(plat,camera_vp,64);
}
static void prepare_fixture(void){
    Cpu c={.esp=0x1c0000,.ecx=0x160000,.eax=0xabcdef},saved=c;
    uint8_t entry[0xd0],view[0x70],camera[0x2c0],platform[0x1a0];
    memcpy(view,G+0x919650,sizeof view);memcpy(entry,G+0x160000,sizeof entry);memcpy(camera,G+0x151000,sizeof camera);memcpy(platform,G+0x150000,sizeof platform);
    uint32_t arena[2]={0x1d0000,0x1f0000};memcpy(G+0x915F84,arena,sizeof arena);
    uint32_t shader=0x123456;M32(0x982C80)=shader;
    Device before=dev;
    headlights_prepare(&c,0x919650,0x20);
    CHECK(!memcmp(&c,&saved,sizeof c));CHECK(!memcmp(view,G+0x919650,sizeof view));CHECK(!memcmp(entry,G+0x160000,sizeof entry));
    CHECK(!memcmp(camera,G+0x151000,sizeof camera));CHECK(!memcmp(platform,G+0x150000,sizeof platform));
    CHECK(!memcmp(arena,G+0x915F84,sizeof arena));CHECK(M32(0x982C80)==shader);
    // The module deliberately advances constant-upload generations on restore.
    before.ver_vsc=dev.ver_vsc;before.ver_psc=dev.ver_psc;before.ver_vsi=dev.ver_vsi;
    before.ver_psi=dev.ver_psi;before.ver_vsb=dev.ver_vsb;before.ver_psb=dev.ver_psb;
    CHECK(!memcmp(&before,&dev,sizeof dev));
    finish();
}
static void autobeam_cull_proof(void) {
    setenv("NFS_HEADLIGHT_PROJECTION","on",1);option=-1;diag_on=1;
    uint32_t player=M32(M32(0x9B37CC));
    M32(player+0x34)=0x1b0000;MF32(0x1b0000)=1;
    M32(player+0x38)=0x1b0100;MF32(0x1b0100)=20;
    MF32(0x9259BC)=1.f/60;

    fail_workspace=1;
    prepare_fixture();
    CHECK(valid&&prepared.lamps[0].right[3]==120&&storage_rows==5000);
    fail_workspace=0;autobeam_reset();

    injected_rows=5001;
    prepare_fixture();
    float wide=prepared.lamps[0].right[3];
    printf("A4 cull: %u requested, %u capacity, valid %d, range %.0f m\n",
           injected_rows,storage_rows,valid,wide);
    CHECK(valid&&wide==250&&prepared.lamps[1].right[3]==250);
    CHECK(prepared.lamps[0].forward[3]==1);
    CHECK(hl_planes(0x150000,&prepared.lamps[0]));
    CHECK(visible(0,0,249)&&!visible(0,0,251));
    memset(G+0x150140,0,0x60);

    unsigned before=(unsigned)counters.passes;
    overflow_second=1;++frame_serial;
    prepare_fixture();
    const int low=valid&&prepared.lamps[0].right[3]==120&&prepared.lamps[1].right[3]==120;
    const unsigned passes=(unsigned)counters.passes-before; // high left, then both low maps
    printf("A4 cull overflow: fresh low maps %d, passes %u (expected 3)\n",low,passes);
    CHECK(low&&passes==3&&prepared.lamps[0].forward[3]==0);
    overflow_second=0;injected_rows=0;++frame_serial;
    prepare_fixture();
    CHECK(valid&&prepared.lamps[0].right[3]==120); // forced high respects fallback hold
}

static float render_receiver(int enabled,float *alpha){
    static id<MTLRenderPipelineState> base,beam;
    if(!base){base=pipeline(native_vs,native_ps,0);beam=pipeline(projected_vs,projected_ps,0);}
    HLConstants k;int admitted=headlights_draw(&world_vs,0x8abb0769bddd41b4ULL,1,&k);
    if(!enabled)admitted=0;
    MTLRenderPassDescriptor *p=[MTLRenderPassDescriptor renderPassDescriptor];p.colorAttachments[0].texture=output;
    p.colorAttachments[0].loadAction=MTLLoadActionClear;p.colorAttachments[0].storeAction=MTLStoreActionStore;
    ensure_cmd();id<MTLRenderCommandEncoder> e=[cmd renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:admitted?beam:base];
    Vertex v[3]={vertex(centre[0]-halfwidth,centre[1]-halfwidth,centre[2]),vertex(centre[0]+3*halfwidth,centre[1]-halfwidth,centre[2]),vertex(centre[0]-halfwidth,centre[1]+3*halfwidth,centre[2])};
    if(floor_receiver){
        v[0]=vertex(centre[0]-halfwidth,centre[1],centre[2]-halfwidth);
        v[1]=vertex(centre[0]+3*halfwidth,centre[1],centre[2]-halfwidth);
        v[2]=vertex(centre[0]-halfwidth,centre[1],centre[2]+3*halfwidth);
    }
    bind_native(e,v,3);if(admitted)headlights_bind(e,&k,1);
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];++draws;if(admitted)headlights_drawn(1);
    [e endEncoding];finish();
    float pixel[4];[output getBytes:pixel bytesPerRow:16 fromRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0];
    *alpha=pixel[3];return pixel[0];
}
static void install_lamps(int second){
    /* The numeric oracle uses a canonical arbitrary orientation. Game-marker
     * preparation is independently checked below and does not feed a stale pose. */
    HLLamp l={.position={translation[0],translation[1],translation[2]},.right={1,0,0},.up={0,1,0},.forward={0,0,1},.enabled=1};
    headlights_pack_lamp(&l,&prepared.lamps[0]);l.enabled=second;headlights_pack_lamp(&l,&prepared.lamps[1]);
    prepared_frame=frame_serial;prepared_view=0x919650;valid=1;
}
static void clear_maps(void){
    for(int i=0;i<2;++i){cast_index=i;clear_map=1;ensure_cmd();id<MTLRenderCommandEncoder> e=headlights_encoder(cmd);[e endEncoding];}finish();
}
static void shadow_fixture(int shape){
    blocker=shape;casting=1;cast_index=0;clear_map=1;ensure_cmd();enc=headlights_encoder(cmd);
    shadow_geometry();end_encoder();casting=0;finish();
}
// Off single/split .434342/.683612 and gain 1.4112 fail. On .631205/.631205 and 1.0000.
// Both paths give .100000/.055172 lux. A centre-only sample gives equal values.
// Hold incident beam lux fixed after optics and visibility. Exercise both production
// responses on the same grey patch. The street lamp sits 6 m above its front.
static void paint_sum_proof(const char *shader,int sum) {
    CHECK(hl_resources());clear_maps();
    char *s=strdup(shader);
    CHECK(hl_edit(&s," if(fast_path&&e==0)return float3(0);"," e=p.x*k.light.y;"));
    const char *entry=
    "vertex float4 sum_vs(uint i [[vertex_id]]) {return float4(i==1?3.f:-1.f,i==2?3.f:-1.f,0,1);}\n"
    "fragment float4 sum_ps(float4 xy [[position]],constant HLConstants &k [[buffer(9)]],"
    "constant MatConsts *m [[buffer(4)]],depth2d<float> a [[texture(16)]],depth2d<float> b [[texture(17)]],texture2d<float> c [[texture(18)]]) {\n"
    " uint i=uint(xy.x);float3 n=float3(0,0,1),albedo=float3(.1f);\n"
    " float e=i==0?1.46f:i==1?.73f:i==2?2.19f:0.f;\n"
    " float3 beam=hl_light(float3(e,0,0),n,albedo,float3(1),k,a,b,c,0,true%s);\n"
    " float3 paint=%sn,float3(i==4?4.5f:0.f,0,0),n,albedo,0.f,m[i].k);\n"
    " float road=hl_light(float3(4.38f,0,0),n,albedo,float3(1),k,a,b,c,1).x;\n"
    " return float4(paint,road);}\n";
    char *fragment=NULL,*source=NULL;
    asprintf(&fragment,entry,sum?",true":"",sum?"car_sum_radiance(beam,":"beam+car_lamp_radiance(");
    asprintf(&source,"%s\n%s",s,fragment);
    id<MTLLibrary> lib=library(source);free(source);free(fragment);free(s);
    MTLRenderPipelineDescriptor *pd=[MTLRenderPipelineDescriptor new];
    pd.vertexFunction=[lib newFunctionWithName:@"sum_vs"];pd.fragmentFunction=[lib newFunctionWithName:@"sum_ps"];
    pd.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA32Float;
    id<MTLRenderPipelineState> pipe=[mtl newRenderPipelineStateWithDescriptor:pd error:nil];CHECK(pipe!=nil);
    MTLTextureDescriptor *td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:5 height:1 mipmapped:NO];
    td.usage=MTLTextureUsageRenderTarget;id<MTLTexture> target=[mtl newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=target;pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    HLConstants k={0};k.frame[2]=1;k.light[0]=1.f/64;k.light[1]=NIGHT_LIGHT_DIFFUSE;k.light[2]=NIGHT_LIGHT_KNEE;
    k.optics[2]=HL_ROAD_CODE_GAIN;k.optics[3]=1;
    float m[5][52][4]={0},out[5][4],y[5];
    for(int i=0;i<5;i++){
        m[i][12][2]=6;m[i][12][3]=484;m[i][13][0]=i==2?2.19f*90:i==1?.73f*90:9;
        m[i][13][1]=18;m[i][13][2]=sum;m[i][13][3]=i!=0;m[i][14][3]=1;
    }
    ensure_cmd();id<MTLRenderCommandEncoder> enc2=[cmd renderCommandEncoderWithDescriptor:pass];
    [enc2 setRenderPipelineState:pipe];headlights_bind(enc2,&k,1);
    [enc2 setFragmentBuffer:[mtl newBufferWithBytes:m length:sizeof m options:0] offset:0 atIndex:4];
    [enc2 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[enc2 endEncoding];finish();
    [target getBytes:out bytesPerRow:sizeof out fromRegion:MTLRegionMake2D(0,0,5,1) mipmapLevel:0];
    for(int i=0;i<5;i++)y[i]=lighting_colour_luminance(out[i]);
    float ratio=y[2]/out[2][3],scale=.1f*(sum?HL_ROAD_CODE_GAIN:.0952f);
    float front=-.73f*log1pf(-y[3]/(scale*.73f)),rear=-.73f*log1pf(-y[4]/(scale*.73f));
    printf("paint sum=%d single/split %.6f %.6f gain %.4f front/rear %.6f %.6f\n",sum,y[0]/.012f,y[1]/.012f,ratio,front,rear);
    CHECK(sum ? fabsf(y[0]-y[1])<1e-6f && fabsf(y[0]/.012f-.631205f)<1e-4f : fabsf(y[0]-y[1])>1e-4f);
    CHECK(sum ? ratio>0 && ratio<=1.3f : ratio>1.3f);
    float distance=hypotf(6.f,4.5f);
    float expected=9.f/(2*distance*distance+18.f)*(6.f/distance);
    CHECK(fabsf(front-.1f)<1e-4f && fabsf(rear-expected)<1e-4f);
    CHECK(out[1][0]>out[1][1] && out[1][1]>out[1][2]);
}
static void sources(const char *root){
    const char *groups[]={"world","worldnormalmap","worldreflect","car"};unsigned compiled=0,covered=0,coated=0;
    for(int g=0;g<4;++g){char pattern[2048];snprintf(pattern,sizeof pattern,"%s/%s/*.bin",root,groups[g]);glob_t files={0};glob(pattern,0,NULL,&files);
        for(size_t i=0;i<files.gl_pathc;++i){SmResult r=translate(files.gl_pathv[i]);int mat=g+1;if(g==3&&strstr(files.gl_pathv[i],"t0_"))mat=5;
            if(r.shader_type==SM_PIXEL&&!headlights_material(r.program_key)){sm_result_free(&r);continue;}
            for(int cast=0;cast<2;++cast){if(cast&&r.shader_type==SM_PIXEL)continue;
                char *s=headlights_shader(r.msl,&r,cast,mat);if(!s){fprintf(stderr,"source rejected: %s cast %d\n",files.gl_pathv[i],cast);exit(2);}
                library(s);free(s);++compiled;
            }
            char *base=NULL;
            if(g==1&&r.shader_type==SM_PIXEL)base=parallax_ps_patch(r.msl);
            if(g==2)base=r.shader_type==SM_VERTEX?ripple_vs_patch(r.msl):ripple_ps_patch(r.msl);
            if(g==3&&r.shader_type==SM_VERTEX)base=strstr(files.gl_pathv[i],"t0_")?car_vs_patch(r.msl):car_vs_nm_patch(r.msl);
            if(g==3&&r.shader_type==SM_PIXEL){
                int technique=atoi(strrchr(files.gl_pathv[i],'/')+2);
                if(technique){asprintf(&base,"#define MAT_VARIANT %d\n#define MAT_SHADOW_HW 0\n#define MAT_CAR_HDR 1\n#define MAT_PAINT_POW_MUTANT 0\n#define MAT_PAINT_NAN_TINT 0\n#define MAT_PAINT_FINITE_AB 0\n%s",technique,car_paint_msl);}
                else base=car_t0_ps_patch(r.msl);
                for(int sum=0;sum<=1;sum++){
                    car_light_sum_on=sum;
                    char *local=car_local_shader(strdup(base),0,!technique);
                    char *beam=headlights_shader(local,&r,0,mat);CHECK(beam!=NULL);
                    if(beam){
                        library(beam);
                        if(technique==1)paint_sum_proof(beam,sum);
                    }
                    free(beam);free(local);
                }
            }
            if((g>=2||(g==1&&r.shader_type==SM_PIXEL))&&!base){fprintf(stderr,"production material source rejected %s\n",files.gl_pathv[i]);exit(2);}
            if(base){
                if(g==2){
                    composition_base=base;
                    for(int film=0;film<2;++film){
                        int id=0;char *shelter=rain_cover_shader(NULL,0,&r,&id,film);
                        CHECK(shelter!=NULL);
                        char *beam=headlights_shader(shelter,&r,0,mat);CHECK(beam!=NULL);
                        library(beam);free(beam);free(shelter);++compiled;++covered;
                    }
                }
                if(g==3){
                    int t0=strstr(files.gl_pathv[i],"t0_")!=NULL;
                    char *coat=r.shader_type==SM_VERTEX?(t0?clearcoat_vertex(base):strdup(base)):
                        (t0?clearcoat_t0_patch(base):clearcoat_patch(base,1));
                    CHECK(coat!=NULL);
                    char *beam=headlights_shader(coat,&r,0,mat);CHECK(beam!=NULL);
                    library(beam);free(beam);free(coat);++compiled;++coated;
                }
                char *beam=headlights_shader(base,&r,0,mat);if(!beam){fprintf(stderr,"composite source rejected %s\n",files.gl_pathv[i]);exit(2);}library(beam);free(beam);++compiled;
                if(g==2&&r.shader_type==SM_PIXEL){char *film=roadfilm_patch(base);CHECK(film!=NULL);beam=headlights_shader(film,&r,0,mat);CHECK(beam!=NULL);library(beam);free(beam);free(film);++compiled;}
                if(g==3){
                    int technique=atoi(strrchr(files.gl_pathv[i],'/')+2);
                    char *chrome=r.shader_type==SM_VERTEX?realworld_materials_vertex(r.msl,technique==0,1):realworld_materials_pixel(car_paint_msl,technique,0,1);
                    CHECK(chrome!=NULL);beam=headlights_shader(chrome,&r,0,mat);if(!beam){fprintf(stderr,"chrome composition rejected %s\n",files.gl_pathv[i]);exit(2);}library(beam);free(beam);free(chrome);++compiled;
                }
                free(base);
            }
            sm_result_free(&r);
        }globfree(&files);
    }
    CHECK(covered>=12);CHECK(coated>=6);
    printf("production shader libraries=%u rain-cover/film=%u clearcoat=%u\n",compiled,covered,coated);
}
/* At grazing incidence the receiver plane passes within 2.5 cm of the
 * emitter. Visibility in front of the wall was 0, expected 1. Behind it 0.
 * A wall is both caster and receiver. At world-sized translations the old
 * interpolated world positions corrupt screen derivatives and cause acne. */
static void wall_self_shadow(int right_only){
    translation[0]=1024;translation[1]=-2048;translation[2]=4096;
    memset(camera_vp,0,sizeof camera_vp);camera_vp[0][0]=25;camera_vp[1][1]=50/.75f;camera_vp[2][2]=.5f;camera_vp[2][3]=1;
    camera_vp[3][0]=-translation[0]*25;camera_vp[3][1]=(-translation[1]+.625f)*camera_vp[1][1];camera_vp[3][2]=-.5f*translation[2]+.1f;camera_vp[3][3]=-translation[2];
    constants();install_lamps(0);clear_maps();
    if(right_only){prepared.lamps[1]=prepared.lamps[0];prepared.lamps[0].position[3]=0;}
    Vertex v[6];v[0]=vertex(1023,-2049,4115);v[1]=vertex(1025,-2049,4127);v[2]=vertex(1025,-2048.25f,4127);
    v[3]=v[0];v[4]=v[2];v[5]=vertex(1023,-2048.25f,4115);
    casting=1;cast_index=right_only;HLConstants k;CHECK(headlights_draw(&world_vs,0x8abb0769bddd41b4ULL,0,&k)==HL_CASTER);
    ensure_cmd();id<MTLRenderCommandEncoder> e=headlights_encoder(cmd);
    [e setRenderPipelineState:pipeline(caster_vs,native_ps,1)];[e setDepthStencilState:depth_state_fixture];
    bind_native(e,v,6);headlights_bind(e,&k,0);[e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];[e endEncoding];casting=0;finish();
    const char *entry="struct WallIn {float4 p [[position]];float3 world [[user(hl_world)]];};\n"
    "fragment float4 wall_ps(WallIn p [[stage_in]],constant HLConstants &k [[buffer(0)]],depth2d<float> map [[texture(0)]]) {"
    "float3 n=cross(dfdx(p.world),dfdy(p.world));"
    "float raster=hl_visibility(p.world,n,k.lamps[k.frame.w],map);"
    "float ray=hl_visibility(p.world,n,k.lamps[k.frame.w],map,.0000002f,true);"
    "constant HLLampGPU &l=k.lamps[k.frame.w];"
    "float3 d=normalize(p.world-l.position.xyz);"
    "float3 grazing=normalize(cross(d,l.right.xyz))-.0005f*d;"
    "float before=hl_visibility(l.position.xyz+12*d,grazing,l,map,.0000008f,true);"
    "float behind=hl_visibility(l.position.xyz+40*d,grazing,l,map,.0000008f,true);"
    "float2 size=float2(map.get_width(),map.get_height()),uv=p.p.xy/256.f;"
    "float2 base=floor(uv*size-.5f);"
    "uint2 a=uint2(clamp(base,0.f,size-1)),b=uint2(clamp(base+1.f,0.f,size-1));"
    "float4 taps=float4(map.read(a),map.read(uint2(b.x,a.y)),map.read(uint2(a.x,b.y)),map.read(b));"
    "return float4(raster,ray,any(hl_ray_depths(map,base)!=taps),float(any(taps!=taps.x))+2*(before<.99f)+4*(behind>.01f));}\n";
    char *source=NULL;asprintf(&source,"%s\n%s",headlights_msl(),entry);id<MTLFunction> ps=[library(source) newFunctionWithName:@"wall_ps"];free(source);
    MTLTextureDescriptor *td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:256 height:256 mipmapped:NO];
    td.usage=MTLTextureUsageRenderTarget;id<MTLTexture> texture=[mtl newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=texture;
    pass.colorAttachments[0].loadAction=MTLLoadActionClear;pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    CHECK(headlights_draw(&world_vs,0x8abb0769bddd41b4ULL,1,&k)==HL_RECEIVER);
    ensure_cmd();e=[cmd renderCommandEncoderWithDescriptor:pass];[e setRenderPipelineState:pipeline(projected_vs,ps,0)];bind_native(e,v,6);headlights_bind(e,&k,0);
    [e setFragmentBytes:&k length:sizeof k atIndex:0];[e setFragmentTexture:active_maps->depth[right_only] atIndex:0];[e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];[e endEncoding];finish();
    float *pixels=malloc(256*256*16);[texture getBytes:pixels bytesPerRow:256*16 fromRegion:MTLRegionMake2D(0,0,256,256) mipmapLevel:0];
    double sum=0,square=0,ray_sum=0;
    unsigned n=0,tap_errors=0,nonuniform_taps=0,dark=0,leaks=0;
    for(int y=64;y<192;++y)for(int x=64;x<192;++x){
        const float *pixel=pixels+(y*256+x)*4;
        sum+=pixel[0];square+=pixel[0]*pixel[0];ray_sum+=pixel[1];++n;
        tap_errors+=pixel[2]>0;
        unsigned flags=(unsigned)pixel[3];
        nonuniform_taps+=flags&1;
        dark+=(flags>>1)&1;
        leaks+=(flags>>2)&1;
    }
    free(pixels);
    double mean=sum/n,grain=255*sqrt(fmax(0,square/n-mean*mean));
    printf("wall visibility grain %.6f/255 mean %.6f (maximum 1; right only %d)\n",grain,mean,right_only);CHECK(mean>.99);CHECK(grain<=1);
    printf("ray receiver wall visibility %.6f\n",ray_sum/n);CHECK(ray_sum/n>.99);
    printf("grazing receiver dark=%u/%u leaks=%u/%u\n",dark,n,leaks,n);
    CHECK(!dark && !leaks);
    printf("ray depth gather: %u mismatches, %u nonuniform footprints\n",tap_errors,nonuniform_taps);
    CHECK(tap_errors==0 && nonuniform_taps>0);
    translation[0]=translation[1]=translation[2]=0;install_camera(25,1.15,-.571);install_lamps(0);clear_maps();
}
/* One optical edge number: largest adjacent grayscale step in a .002-degree
 * sweep over the upper cut-off and the near (-5 degree) domain boundary. */
static void beam_edges(void){
    const char *entry=
    "vertex float4 edge_vs(uint i [[vertex_id]]) { return float4(i==1?3.0f:-1.0f,i==2?3.0f:-1.0f,0,1); }\n"
    "fragment float4 edge_ps(float4 p [[position]]) { float v=p.y<1?-.9f+p.x*.002f:-5.4f+p.x*.002f;"
    "return float4(saturate(hl_cookie(-2.0f,v)/5000.0f)); }\n";
    char *source=NULL;asprintf(&source,"%s\n%s",headlights_msl(),entry);
    id<MTLLibrary> lib=library(source);free(source);
    MTLRenderPipelineDescriptor *pd=[MTLRenderPipelineDescriptor new];
    pd.vertexFunction=[lib newFunctionWithName:@"edge_vs"];pd.fragmentFunction=[lib newFunctionWithName:@"edge_ps"];
    pd.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA32Float;
    NSError *error=nil;id<MTLRenderPipelineState> pipe=[mtl newRenderPipelineStateWithDescriptor:pd error:&error];CHECK(pipe!=nil);
    MTLTextureDescriptor *td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:512 height:2 mipmapped:NO];
    td.usage=MTLTextureUsageRenderTarget;id<MTLTexture> texture=[mtl newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=texture;
    pass.colorAttachments[0].loadAction=MTLLoadActionClear;pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    ensure_cmd();id<MTLRenderCommandEncoder> e=[cmd renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:pipe];[e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[e endEncoding];finish();
    float pixels[2][512][4];[texture getBytes:pixels bytesPerRow:512*16 fromRegion:MTLRegionMake2D(0,0,512,2) mipmapLevel:0];
    float step=0;for(int y=0;y<2;++y)for(int x=1;x<512;++x)step=fmaxf(step,255*fabsf(pixels[y][x][0]-pixels[y][x-1][0]));
    printf("beam angular edge step %.6f/255 (maximum 10)\n",step);CHECK(step<=10);
}
/* The night checks use the player's unmodified cookie and production lighting
 * functions. The legacy path is the broken control, including its original
 * grid, normal response and lack of a light shoulder. */
static void night_artifact_result(const float out[8][512][4]) {
    float at90=-1,at10=-1,reach=0,angular[2]={1,1},mean=0,squares=0;
    unsigned far=0,clipped=0;
    for(int x=0;x<512;++x){
        float distance=.25f*(x+.5f);
        if(at90<0&&out[0][x][1]<=.9f)at90=distance;
        if(at10<0&&out[0][x][1]<=.1f)at10=distance;
        if(distance>=80&&distance<100){reach+=out[0][x][0];++far;}
        for(int axis=0;axis<2&&x>0;++axis){
            int row=axis?6:2;
            float a=out[row][x][0],b=out[row][x-1][0];
            angular[axis]=fmaxf(angular[axis],fmaxf(a,b)/fminf(a,b));
        }
        float wall=out[4][x][0];
        clipped+=wall>=250.f/255;
        mean+=wall; squares+=wall*wall;
    }
    mean/=512;
    float texture=sqrtf(fmaxf(0,squares/512-mean*mean));
    printf("A1 Metal: far/side .1 degree %.3f/%.3f, fade %.2f m, road 80-100 m %.5f, wall clip %.2f%%, wall texture std %.5f\n",
           angular[0],angular[1],at10-at90,reach/far,100.f*clipped/512,texture);
    CHECK(angular[0]<=2.5f&&angular[1]<=2.5f);CHECK(at10-at90>=20.f);
    CHECK(reach/far>=.015f);CHECK(clipped<=.02f*512);CHECK(texture>=.015f);
}

static void night_proof(const char *pixels,const char *surfaces,int legacy,int artifacts) {
    FILE *file=fopen(pixels,"rb");CHECK(file!=NULL);if(!file)return;
    unsigned char bytes[128*64*4];CHECK(fread(bytes,1,sizeof bytes,file)==sizeof bytes);fclose(file);
    MTLTextureDescriptor *td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:128 height:64 mipmapped:NO];
    td.usage=MTLTextureUsageShaderRead;cookie=[mtl newTextureWithDescriptor:td];
    [cookie replaceRegion:MTLRegionMake2D(0,0,128,64) mipmapLevel:0 withBytes:bytes bytesPerRow:128*4];
    CHECK(hl_resources());clear_maps();
    HLConstants k={0};HLLamp lamp={.right={1,0,0},.up={0,1,0},.forward={0,0,1},.enabled=1};
    headlights_pack_lamp(&lamp,&k.lamps[0]);k.lamps[0].position[3]=NIGHT_LIGHT_UNIT;
    k.frame[0]=k.frame[1]=1;k.frame[2]=1;
    k.light[0]=legacy?0.0f:1.0f/(float)cookie.height;k.light[1]=NIGHT_LIGHT_UNIT;k.light[2]=NIGHT_LIGHT_KNEE;
    if(artifacts){
        lamp.up=(HLVec3){0,0,1};lamp.forward=(HLVec3){0,1,0};
        headlights_pack_lamp(&lamp,&k.lamps[0]);k.lamps[0].position[3]=NIGHT_LIGHT_UNIT;
        k.optics[0]=1.05f;k.optics[1]=.85f;k.optics[2]=artifacts==2?.039f:HL_ROAD_CODE_GAIN;k.optics[3]=artifacts==5?2:artifacts!=2;
    }
    /* Road texels 10 m ahead: asphalt, paint and an orange leaf decal. */
    const char *colour_entry=
    "vertex float4 night_vs(uint i [[vertex_id]]) {return float4(i==1?3.0f:-1.0f,i==2?3.0f:-1.0f,0,1);}\n"
    "fragment float4 night_ps(float4 xy [[position]],constant HLConstants &k [[buffer(9)]],"
    "depth2d<float> a [[texture(16)]],depth2d<float> b [[texture(17)]],texture2d<float> c [[texture(18)]]) {\n"
    " float3 albedo=xy.x<170?float3(.35f):xy.x<340?float3(.9f):float3(.75f,.5f,.25f);\n"
    " if(xy.y>1)return float4(hl_light(float3(0,10,-.65f),float3(0,0,1),albedo,float3(1),k,a,b,c,0,true),1);\n"
    " return float4(hl_light(float3(0,10,-.65f),float3(0,0,1),albedo,float3(1),k,a,b,c,1),1);}\n";
    const char *entry=
    "vertex float4 night_vs(uint i [[vertex_id]]) {return float4(i==1?3.0f:-1.0f,i==2?3.0f:-1.0f,0,1);}\n"
    "fragment float4 night_ps(float4 xy [[position]],constant HLConstants &k [[buffer(9)]],"
    "depth2d<float> a [[texture(16)]],depth2d<float> b [[texture(17)]],texture2d<float> c [[texture(18)]]) {\n"
    " float3 p=float3(0,-.65f,2+xy.x*58/512),n=float3(0,1,0);\n"
    " if(xy.y>=1){float v=-2+xy.x*4/512;p=float3(25*tan(.05f),25*tan(v*.01745329252f),25);n=float3(0,0,-1);}\n"
    " float e=hl_light(p,n,float3(.1f),float3(1),k,a,b,c,xy.y<1?1:0).x;\n"
    " float e2=hl_light(p,n,float3(.2f),float3(1),k,a,b,c,xy.y<1?1:0).x;\n"
    " return float4(e,e2,(k.light.x>0?hl_retail_cookie(2.8648f,-2+xy.x*4/512,c):hl_cookie(2.8648f,-2+xy.x*4/512)),1);}\n";
    const char *artifact_entry=
    "vertex float4 night_vs(uint i [[vertex_id]]) {return float4(i==1?3.0f:-1.0f,i==2?3.0f:-1.0f,0,1);}\n"
    "fragment float4 night_ps(float4 xy [[position]],constant HLConstants &k [[buffer(9)]],"
    "depth2d<float> a [[texture(16)]],depth2d<float> b [[texture(17)]],texture2d<float> c [[texture(18)]]) {\n"
    " xy.y=floor(xy.y*.5f);"
    " float r=.25f*xy.x,h=0,v=-2,native=0;float3 p=float3(0,r,-.65f),n=float3(0,0,1),albedo=float3(.22f);\n"
    " if(xy.y>=1){r=28;v=xy.y<2?(-10+xy.x*.1f):-2;h=xy.y>=3?(-25+xy.x*.1f):0;"
    "  float x=r*tan(h*.01745329252f);p=float3(x,r,length(float2(x,r))*tan(v*.01745329252f));n=float3(0,-1,0);albedo=float3(.6f);native=.006f;}\n"
    " if(xy.y>=2&&xy.y<3)albedo=float3(.56f+.18f*sin(xy.x*.22f));\n"
    " float e=hl_light(p,n,albedo,float3(1),k,a,b,c,xy.y<1?1:0).x;\n"
    " return float4(saturate(e+native),hl_range_fade(r,k.optics.w>0),0,1);}\n";
    const char *reach_entry=
    "vertex float4 night_vs(uint i [[vertex_id]]) {return float4(i==1?3.0f:-1.0f,i==2?3.0f:-1.0f,0,1);}\n"
    "fragment float4 night_ps(float4 xy [[position]],constant HLConstants &k [[buffer(9)]],"
    "depth2d<float> a [[texture(16)]],depth2d<float> b [[texture(17)]],texture2d<float> c [[texture(18)]]) {\n"
    " float3 p=float3(.05f*(xy.y-.5f),.5f*(xy.x-.5f),-.65f);\n"
    " return float4(hl_light(p,float3(0,0,1),float3(.22f),float3(1),k,a,b,c,1),hl_spread(-3.43f,.57f,k.optics.x,c,k.light.x,0));}\n";
    const char *fragment=artifacts>=4?colour_entry:artifacts==3?reach_entry:artifacts?artifact_entry:entry;
    char *source=NULL;asprintf(&source,"%s\n%s",headlights_msl(),fragment);
    id<MTLLibrary> lib=library(source);free(source);
    MTLRenderPipelineDescriptor *pd=[MTLRenderPipelineDescriptor new];pd.vertexFunction=[lib newFunctionWithName:@"night_vs"];pd.fragmentFunction=[lib newFunctionWithName:@"night_ps"];pd.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA32Float;
    NSError *error=nil;id<MTLRenderPipelineState> pipe=[mtl newRenderPipelineStateWithDescriptor:pd error:&error];CHECK(pipe!=nil);
    unsigned rows=artifacts?8:2;
    td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:512 height:rows mipmapped:NO];td.usage=MTLTextureUsageRenderTarget;id<MTLTexture> target=[mtl newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=target;pass.colorAttachments[0].loadAction=MTLLoadActionClear;pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    float out[8][512][4],low=0;
    /* Half-metre steps fall from 40.312/39.957% of the Off peak to
     * 9.250/9.169%. The previous fade loses 97.149% in both modes. */
    int foreground=artifacts==3&&!strcmp(mutation,"beam-near");
    if(foreground)k.optics[1]=-1;
    for(int high=0;high<1+(artifacts==3);++high) {
        float reference[121];
        for(int passIndex=0;passIndex<=foreground;++passIndex){
            if(foreground){
                for(int i=0;i<2;i++){
                    lamp.position.x=i?.65:-.65;
                    hl_pack_lamp(&lamp,&k.lamps[i],high);
                    k.lamps[i].position[3]=NIGHT_LIGHT_UNIT;
                }
                k.optics[3]=passIndex?.5f:1;
            }else if(high){
                hl_pack_lamp(&lamp,&k.lamps[0],1);
                k.lamps[0].position[3]=NIGHT_LIGHT_UNIT;
            }
            ensure_cmd();id<MTLRenderCommandEncoder> e=[cmd renderCommandEncoderWithDescriptor:pass];[e setRenderPipelineState:pipe];headlights_bind(e,&k,1);[e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[e endEncoding];finish();
            [target getBytes:out bytesPerRow:512*16 fromRegion:MTLRegionMake2D(0,0,512,rows) mipmapLevel:0];
            if(foreground&&!passIndex)for(int x=0;x<=120;x++)reference[x]=out[0][x][0];
        }
        if(foreground){
            float peak=0,newPeak=0,step=0,oldStep=0,loss=0,gain=0,nearPeak=0,meanGain=0;
            for(int x=4;x<=120;x++){
                float y=out[0][x][0];
                CHECK(isfinite(y)&&y>=0);
                peak=fmaxf(peak,reference[x]);
                newPeak=fmaxf(newPeak,y);
                if(reference[x]>0)loss=fmaxf(loss,1-y/reference[x]);
                if(x>=30)CHECK(y==reference[x]);
                if(x>=12&&reference[x]>0)gain=fmaxf(gain,y/reference[x]-1);
                if(x>=6&&x<=12)meanGain+=y-reference[x];
                if(x<=12)nearPeak=fmaxf(nearPeak,y);
                if(x>4&&x<=24){
                    step=fmaxf(step,fabsf(y-out[0][x-1][0]));
                    oldStep=fmaxf(oldStep,fabsf(reference[x]-reference[x-1]));
                }
            }
            printf("beam near high=%d: step %.3f%% -> %.3f%%, darker than Off %.3f%%, gain from 6m %.3f%%, peak %.6f -> %.6f, 3-6m mean gain %.6f\n",
                   high,100*oldStep/peak,100*step/peak,100*loss,100*gain,peak,newPeak,
                   meanGain/7);
            CHECK(loss<=.03f&&gain<=.05f&&newPeak<=peak&&nearPeak<=reference[18]);
            CHECK(peak>0&&oldStep>.15f*peak&&step<=.15f*peak);
            for(int x=6;x<=12;x++)CHECK(out[0][x][0]>reference[x]);
            continue;
        }
        if(!high)low=out[0][100][0];
        if(!high&&artifacts==3){
            /* Loaded night cookie, B50L 1947.32 -> 350 cd.
             * Preserve the original level-road radiance within 5%. */
            float b50l=out[0][0][3];
            printf("C1: B50L %.2f cd (0 < cd <= 455), road 50/80/100 m %.8f %.8f %.8f\n",b50l,low,out[0][160][0],out[0][200][0]);
            CHECK(b50l>0&&b50l<=455);
            CHECK(fabsf(low/.06939255f-1)<=.05f&&fabsf(out[0][160][0]/.02588242f-1)<=.05f&&fabsf(out[0][200][0]/.00970459f-1)<=.05f);
        }
    }
    if(foreground)return;
    if(artifacts==3){
        float high=out[0][200][0];
        printf("C1: high 100 m %.7f / low 50 m %.7f = %.4f (minimum 1)\n",high,low,high/low);
        CHECK(low>0&&high>=low);
        return;
    }
    if(artifacts>=4){
        /* Production: paint/asphalt 2.571 (the texture code ratio), leaf red/blue 3.000.
         * Held earlier curve (night-colour-old): 1.280 and 10.270, both fail. */
        const float *asphalt=out[0][85],*paint=out[0][255],*leaf=out[0][425];
        printf("night colour: paint/asphalt %.3f (minimum 2), leaf red/blue %.3f (maximum 3.05)\n",paint[1]/asphalt[1],leaf[0]/leaf[2]);
        CHECK(asphalt[1]>0&&paint[1]/asphalt[1]>=2);CHECK(leaf[2]>0&&leaf[0]/leaf[2]<=3.05f);
        /* S4: decoded paint added 10.270:1, wall response adds 3.000:1. */
        const float *car=out[1][425];
        printf("night car: added red/blue %.3f (paint 3.000)\n",car[0]/car[2]);
        CHECK(car[2]>0&&car[0]/car[2]<=3.00001f);
        return;
    }
    if(artifacts){night_artifact_result(out);return;}
    float cap=.0100228256f*NIGHT_LIGHT_UNIT*NIGHT_LIGHT_KNEE/314.159265359f,maximum=0,spill=0,ratio_error=0,angular=1,optical_peak=0;
    for(int x=0;x<512;++x)optical_peak=fmaxf(optical_peak,out[1][x][2]);
    for(int y=0;y<2;++y)for(int x=0;x<512;++x){
        maximum=fmaxf(maximum,out[y][x][0]);
        if(out[y][x][0]>1e-6f)ratio_error=fmaxf(ratio_error,fabsf(out[y][x][1]/out[y][x][0]-3.302938f));
        if(y==1&&x>=330&&x<=350)spill=fmaxf(spill,out[y][x][0]);
        /* Compare .1 degree neighbours where the cookie exceeds 1% of peak;
         * the painted zero outside its footprint is not a beam cut-off. */
        if(y==1&&x>=13&&out[y][x][2]>optical_peak*.01f&&out[y][x-13][2]>optical_peak*.01f)angular=fmaxf(angular,fmaxf(out[y][x][2]/out[y][x-13][2],out[y][x-13][2]/out[y][x][2]));
    }
    printf("night %s: light shoulder radiance %.7f <= %.7f; wall above cutoff %.9f > 0; reflectance ratio error %.7f; angular .1deg ratio %.7f <= 2.5\n",legacy?"original":"production",maximum,cap,spill,ratio_error,angular);
    CHECK(maximum<=cap*1.0001f);CHECK(spill>0);CHECK(ratio_error<.001f);CHECK(angular<=2.5f);
    if(!legacy){
        char pattern[2048];snprintf(pattern,sizeof pattern,"%s/*.metal",surfaces);glob_t files={0};glob(pattern,0,NULL,&files);unsigned compiled=0;
        for(size_t i=0;i<files.gl_pathc;++i){
            const char *name=strrchr(files.gl_pathv[i],'/')+1;
            const char *family=!strncmp(name,"grass_",6)?"Grass":!strncmp(name,"glass_",6)?"Glass":!strncmp(name,"trees_",6)?"Trees":NULL;
            if(!family||!strcmp(name,"glass_1_0_0_1.metal"))continue;int stage=name[strcspn(name,"_")+1]-'0';
            FILE *f=fopen(files.gl_pathv[i],"rb");fseek(f,0,SEEK_END);long size=ftell(f);rewind(f);char *body=calloc(size+1,1);CHECK(fread(body,1,size,f)==size);fclose(f);
            char *beam=headlights_surface_shader(body,stage,family);CHECK(beam!=NULL);
            if(beam){library(beam);++compiled;free(beam);}free(body);
        }globfree(&files);printf("night replacement surfaces: %u shader libraries\n",compiled);CHECK(compiled>0);
    }
}

static void tree_beam_bounds(void) {
    HLLamp l={.right={1,0,0},.up={0,0,1},.forward={0,1,0},.enabled=1};
    HLConstants k={0};
    for(int i=0;i<4;++i)k.world[i][i]=1;
    headlights_pack_lamp(&l,&k.lamps[0]);
    const float in[]={-1,24,-1,1,26,1},side[]={42,24,-1,44,26,1};
    const float edge[]={24,24,-1,32,26,1},far[]={-1,140,-1,1,142,1};
    const float invalid[]={-1,24,-1,1,23,1};
    unsigned rejected=hl_mesh_outside(&k,in)
        | (hl_mesh_outside(&k,side)<<1) | (hl_mesh_outside(&k,edge)<<2)
        | (hl_mesh_outside(&k,far)<<3) | (hl_mesh_outside(&k,invalid)<<4);
    k.world[0][3]=-42;
    rejected|=hl_mesh_outside(&k,side)<<5;
    k.world[0][3]=0;
    l.position.x=43;
    headlights_pack_lamp(&l,&k.lamps[1]);
    rejected|=hl_mesh_outside(&k,side)<<6;
    printf("tree beam bounds rejected mask %#x (side and far %#x)\n",rejected,0xa);
    CHECK(rejected==0xa);
}

/* Only the outside rigid receiver drops the projection (mask 0x1).
 * Disabling the new selection reproduces the prior mask 0x0. */
static void world_receiver_bounds(void) {
    setenv("NFS_HEADLIGHT_PROJECTION","on",1);option=-1;
    install_lamps(0);
    const uint32_t q=0x93E878,mesh=0x141000,effect=0x170000;
    M32(0x982CDC)=1;M32(q)=mesh;M32(q+16)=effect;M32(effect+4)=1;
    const float side[]={42,-1,24,44,1,26},edge[]={24,-1,24,32,1,26};
    const uint64_t material=0x8abb0769bddd41b4ULL;
    HLConstants k;
    memcpy(G+mesh,side,sizeof side);
    headlights_record_receiver(q);
    unsigned rejected=!headlights_draw(&world_vs,material,1,&k);
    memcpy(G+mesh,edge,sizeof edge);
    headlights_record_receiver(q);
    rejected|=(!headlights_draw(&world_vs,material,1,&k))<<1;
    memcpy(G+mesh,side,sizeof side);
    headlights_record_receiver(0);
    rejected|=(!headlights_draw(&world_vs,material,1,&k))<<2;
    M32(q+32)=0x190000;
    headlights_record_receiver(q);
    rejected|=(!headlights_draw(&world_vs,material,1,&k))<<3;
    M32(q+32)=0;original_projection=1;
    headlights_record_receiver(q);
    rejected|=(!headlights_draw(&world_vs,material,1,&k))<<4;
    printf("world receiver bounds rejected mask %#x (outside rigid %#x)\n",rejected,1);
    CHECK(rejected==1);
}

int main(int argc,char **argv){@autoreleasepool {
    if(argc<2)return 2;mutation=argc>2?argv[2]:NULL;
    if(mutation&&!strcmp(mutation,"tree-beam-bounds")){
        tree_beam_bounds();return failures?1:0;
    }
    placement_precision();if(mutation&&!strcmp(mutation,"placement"))return failures?1:0;
    id<MTLDevice> real=MTLCreateSystemDefaultDevice();if(!real){puts("SKIP: no Metal device");return 3;}
    HLDevice *counter=[HLDevice new];counter->real=real;mtl=(id<MTLDevice>)counter;queue=[mtl newCommandQueue];
    if(argc==5&&mutation){
        if(!strcmp(mutation,"night")||!strcmp(mutation,"night-old")){
            night_proof(argv[3],argv[4],!strcmp(mutation,"night-old"),0);return failures?1:0;
        }
        if(!strcmp(mutation,"night-a1")||!strcmp(mutation,"night-a1-old")){
            night_proof(argv[3],argv[4],0,!strcmp(mutation,"night-a1")?1:2);return failures?1:0;
        }
        if(!strcmp(mutation,"autobeam-reach")||!strcmp(mutation,"beam-near")){
            night_proof(argv[3],argv[4],0,3);return failures?1:0;
        }
        if(!strcmp(mutation,"night-colour")||!strcmp(mutation,"night-colour-old")){
            night_proof(argv[3],argv[4],0,!strcmp(mutation,"night-colour")?4:5);return failures?1:0;
        }
    }
    beam_edges();
    game_fixture();
    char path[2048];snprintf(path,sizeof path,"%s/world/t0_world_p0_vs_1_1.bin",argv[1]);world_vs=translate(path);
    snprintf(path,sizeof path,"%s/world/t0_world_p0_ps_1_1.bin",argv[1]);world_ps=translate(path);
    native_vs=[library(world_vs.msl) newFunctionWithName:@"sm_main"];native_ps=[library(world_ps.msl) newFunctionWithName:@"sm_main"];
    char *s=headlights_shader(world_vs.msl,&world_vs,0,1);if(mutation&&!strcmp(mutation,"absolute"))s=mutate(s);projected_vs=[library(s) newFunctionWithName:@"sm_main"];free(s);
    s=headlights_shader(world_vs.msl,&world_vs,1,1);if(mutation&&!strcmp(mutation,"absolute"))s=mutate(s);caster_vs=[library(s) newFunctionWithName:@"sm_main"];free(s);
    s=mutate(headlights_shader(world_ps.msl,&world_ps,0,1));projected_ps=[library(s) newFunctionWithName:@"sm_main"];free(s);
    MTLTextureDescriptor *td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:1 height:1 mipmapped:NO];
    td.usage=MTLTextureUsageShaderRead;diffuse=[mtl newTextureWithDescriptor:td];float colour_pixel[4]={.46135613f,.46135613f,.46135613f,.37f};
    [diffuse replaceRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0 withBytes:colour_pixel bytesPerRow:16];
    td.usage=MTLTextureUsageRenderTarget;output=[mtl newTextureWithDescriptor:td];
    MTLSamplerDescriptor *sd=[MTLSamplerDescriptor new];sd.minFilter=sd.magFilter=MTLSamplerMinMagFilterLinear;sampler=[mtl newSamplerStateWithDescriptor:sd];
    MTLDepthStencilDescriptor *dd=[MTLDepthStencilDescriptor new];dd.depthCompareFunction=MTLCompareFunctionLessEqual;dd.depthWriteEnabled=YES;depth_state_fixture=[mtl newDepthStencilStateWithDescriptor:dd];
    install_camera(25,1.15,-.571);cull_planes();float alpha=0,alpha_base=0;
    if(mutation&&!strcmp(mutation,"world-receiver-bounds")){
        world_receiver_bounds();return failures?1:0;
    }
    if(mutation&&!strcmp(mutation,"road-reach")){
        /* The constants the production preparation hands the night shader. */
        setenv("NFS_HEADLIGHT_PROJECTION","on",1);option=-1;night_scale=8192;cookie=output;prepare_fixture();CHECK(valid);
        printf("road reach constants: optics %g %g %g %g light %g %g %g %g\n",
               prepared.optics[0],prepared.optics[1],prepared.optics[2],prepared.optics[3],
               prepared.light[0],prepared.light[1],prepared.light[2],prepared.light[3]);
        return failures?1:0;
    }
    if(mutation&&!strcmp(mutation,"autobeam-cull")){
        autobeam_cull_proof();return failures?1:0;
    }
    /* Baseline is the production untranslated variant with no preparation.
     * Count external guest calls/device allocations as well as feature counters. */
    setenv("NFS_HEADLIGHT_PROJECTION","off",1);option=-1;
    main_draws=draws;main_guest=guest_calls;main_allocations=guest_allocations;main_textures=texture_allocations;
    float baseline=render_receiver(0,&alpha_base);unsigned baseline_draws=draws-main_draws;
    HLCounters off=counters;unsigned start=draws;
    prepare_fixture();float off_rgb=render_receiver(1,&alpha);
    CHECK(!headlights_enabled());CHECK(near(off_rgb,baseline,1e-8));CHECK(alpha==alpha_base);
    CHECK(draws-start==baseline_draws);CHECK(guest_calls==main_guest);CHECK(guest_allocations==main_allocations);
    CHECK(texture_allocations==main_textures);CHECK(!memcmp(&off,&counters,sizeof off));
    printf("Off/main: guest=%u/%u allocations=%u/%u textures=%u/%u draws=%u/%u\n",guest_calls-main_guest,0,guest_allocations-main_allocations,0,texture_allocations-main_textures,0,draws-start,baseline_draws);
    setenv("NFS_HEADLIGHT_PROJECTION","on",1);option=-1;
    blocker=0;prepare_fixture();CHECK(valid);
    CHECK(counters.allocations==4&&counters.passes==2);
    CHECK(active_maps->depth[0].width==HL_MAP_SIZE&&active_maps->depth[1].height==HL_MAP_SIZE&&active_maps->depth[0].pixelFormat==MTLPixelFormatDepth32Float&&active_maps->depth[1].pixelFormat==MTLPixelFormatDepth32Float);
    CHECK(prepared.lamps[0].position[3]==1&&prepared.lamps[1].position[3]==1);
    if(mutation&&!strcmp(mutation,"sky-schedule-old")){
        sky_schedule_case(4,1,1,2,2);
        return failures?1:0;
    }
    if(mutation&&!strcmp(mutation,"ray-sky-schedule-old")){
        sky_ray_case(2,1,1);
        return failures?1:0;
    }
    for(unsigned broken=1;broken<=2;++broken){
        M32(0x121000+0x1624)=broken;prepare_fixture();CHECK(valid);
        CHECK(prepared.lamps[0].position[3]==(broken==1?0:1));
        CHECK(prepared.lamps[1].position[3]==(broken==2?0:1));
    }
    M32(0x121000+0x1624)=0;
    M32(0x121000+0x1620)=0;prepare_fixture();CHECK(!valid);M32(0x121000+0x1620)=3;
    /* Time-of-day lamp level: half strength packs w=.5; level 0 prepares nothing. */
    unsigned visits0=tree_visits,selected0=selected;
    lamp_level=.5f;prepare_fixture();CHECK(valid);CHECK(prepared.lamps[0].position[3]==.5f&&prepared.lamps[1].position[3]==.5f);
    unsigned passes=(unsigned)counters.passes;lamp_level=0;prepare_fixture();CHECK(!valid);CHECK(counters.passes==passes);lamp_level=1;
    tree_visits=visits0;selected=selected0; /* the BVH census below counts its own prepares */
    install_lamps(0);clear_maps();
    float e25=render_receiver(1,&alpha)-baseline;
    double expected=.18*hl_candela(1.15,-.571)/(25*25)/(M_PI*100);
    CHECK(near(e25,expected,expected*.004));CHECK(alpha==alpha_base);
    install_camera(50,1.15,-.571);float e50=render_receiver(1,&alpha)-baseline;
    CHECK(near(e25/e50,4,.03));printf("25/50m: %.9g / %.9g ratio %.7g expected 4\n",e25,e50,e25/e50);
    install_camera(25,1.15,-.571);install_lamps(1);float pair=render_receiver(1,&alpha)-baseline;CHECK(near(pair/e25,2,.01));
    prepared.lamps[1].position[3]=0;float one=render_receiver(1,&alpha)-baseline;CHECK(near(one,e25,e25*.003));
    receiver_normal[0]=receiver_normal[1]=0;receiver_normal[2]=1;CHECK(near(render_receiver(1,&alpha),baseline,1e-7));
    install_camera(25,1.15,-.571);for(int i=0;i<3;++i)receiver_normal[i]*=.5f;
    // Shader normalizes interpolated normals; use a unit normal with N.L=.5.
    double ray[3]={-receiver_normal[0]*2,-receiver_normal[1]*2,-receiver_normal[2]*2};
    double t[3]={ray[2],0,-ray[0]},len=hypot(t[0],t[2]);for(int i=0;i<3;++i)receiver_normal[i]=-.5*ray[i]+sqrt(.75)*t[i]/len;
    CHECK(near((render_receiver(1,&alpha)-baseline)/e25,.5,.005));
    const float angles[6][2]={{-3.43f,.57f},{-1,-.3f},{1.72f,-.86f},{0,-.86f},{-9,-1.72f},{9,-1.72f}};
    for(int i=0;i<6;++i){install_camera(25,angles[i][0],angles[i][1]);float value=render_receiver(1,&alpha)-baseline;
        double cd=hl_candela(angles[i][0],angles[i][1]);CHECK(near(value,.18*cd/625/(M_PI*100),fmax(1e-7,.18*cd/625/(M_PI*100)*.006)));}
    install_camera(25,3.43,-.3);float right=render_receiver(1,&alpha)-baseline;install_camera(25,-3.43,-.3);float left=render_receiver(1,&alpha)-baseline;CHECK(right>left+.005);
    install_camera(25,1.15,-.571);install_lamps(0);
    set_named(&world_vs,"Fog_Br_Plus_Bm",dev.vsc,.2f,.3f,.4f,0);
    set_named(&world_vs,"FogValue",dev.vsc,1,0,0,0);
    set_named(&world_vs,"LocalEyePos",dev.vsc,centre[0]+1,centre[1],centre[2],1);
    float fogged=render_receiver(1,&alpha)-baseline;
    CHECK(near(fogged/e25,exp(-.2),.004));
    printf("camera fog ratio %.7g expected %.7g\n",fogged/e25,exp(-.2));
    install_camera(25,1.15,-.571);install_lamps(0);++frame_serial;CHECK(render_receiver(1,&alpha)==baseline);install_lamps(0);
    // Large translation needs a wider raster footprint to avoid float vertex collapse.
    translation[0]=1024;translation[1]=-2048;translation[2]=512;halfwidth=.005f;
    install_camera(25,1.15,-.571);install_lamps(0);clear_maps();float shifted=render_receiver(1,&alpha)-baseline;CHECK(near(shifted,e25,e25*.015));
    printf("translated %.9g expected %.9g alpha %.7g\n",shifted,e25,alpha);
    for(int shape=1;shape<=3;++shape){clear_maps();shadow_fixture(shape);float blocked=render_receiver(1,&alpha)-baseline;CHECK(fabs(blocked)<1e-7);printf("occluder %d: %.9g unoccluded %.9g\n",shape,blocked,shifted);CHECK(alpha==alpha_base);}
    clear_maps();install_lamps(1);shadow_fixture(1);
    CHECK(near(render_receiver(1,&alpha)-baseline,shifted,shifted*.015));
    install_lamps(0);
    // A grazing road is also a caster. Correct per-texel receiver-plane depth
    // must preserve its illumination, rather than self-shadowing the beam.
    floor_receiver=1;install_camera(25,1.15,-.571);install_lamps(0);
    memset(camera_vp,0,sizeof camera_vp);camera_vp[0][0]=camera_vp[2][1]=1/halfwidth;
    camera_vp[1][2]=.001f;camera_vp[3][3]=1;camera_vp[3][0]=-centre[0]/halfwidth;
    camera_vp[3][1]=-centre[2]/halfwidth;camera_vp[3][2]=.5f-centre[1]*.001f;
    constants();memcpy(G+M32(0x919650)+0x80,camera_vp,64);
    receiver_normal[0]=receiver_normal[2]=0;receiver_normal[1]=1;
    clear_maps();float road_before=render_receiver(1,&alpha)-baseline;
    shadow_fixture(4);float road_after=render_receiver(1,&alpha)-baseline;
    CHECK(road_before>0);CHECK(near(road_after/road_before,1,.015));
    printf("road self-shadow ratio %.7g (%.9g / %.9g) expected 1\n",road_after/road_before,road_after,road_before);
    floor_receiver=0;install_camera(25,1.15,-.571);
    // Lamp frame survives neither failed caster admission nor an omitted draw.
    float bounds[6]={translation[0]-4,translation[1]-4,translation[2]+9,translation[0]+4,translation[1]+4,translation[2]+11};
    memcpy(G+0x141000,bounds,sizeof bounds);
    missing_caster=1;blocker=1;prepare_fixture();CHECK(!valid);CHECK(tree_visits==6&&selected==6);printf("resident BVH: visits=%u selected=%u (2+1+1+0+2 lamps)\n",tree_visits,selected);missing_caster=0;blocker=0;
    // Eligibility dimensions are independent: wrong view, alpha blend, target,
    // stale frame, unrecognized shader, grass and water all stay native.
    install_lamps(0);HLConstants k;
    CHECK(headlights_draw(&world_vs,0x8abb0769bddd41b4ULL,1,&k)==HL_RECEIVER);
    CHECK(!headlights_draw(&world_vs,0,1,&k));CHECK(!headlights_draw(&world_vs,0x8abb0769bddd41b4ULL,0,&k));
    dev.rs[27]=1;CHECK(!headlights_draw(&world_vs,0x8abb0769bddd41b4ULL,1,&k));dev.rs[27]=0;
    M32(0x982A20)=0x93DAD4;CHECK(!headlights_draw(&world_vs,0x8abb0769bddd41b4ULL,1,&k));
    M32(0x982A20)=0x919650;CHECK(!headlights_draw(&world_vs,0x8abb0769bddd41b4ULL,1,&k));M32(0x982A20)=0x93DAB8;
    // Main view is the render-target entry the prepared eView names (+0x60).
    CHECK(headlights_draw(&world_vs,0x8abb0769bddd41b4ULL,1,&k)==HL_RECEIVER);
    // Casting rebinds the game's buffers; the restore keeps every count exact.
    { int *a=refs(0xA000),*b=refs(0xB000);*a=1;*b=1;freed_bound=0;emulate_bind=1;
      guest_bind(&dev.indices,0xA000);--*a; /* the game released its own reference while bound */
      prepare_fixture();emulate_bind=0;
      CHECK(dev.indices==0xA000);CHECK(*a==1);CHECK(*b==1);CHECK(freed_bound==0);
      printf("restore refs: bound %d (expect 1) cast buffer %d (expect 1) freed while bound %d (expect 0)\n",*a,*b,freed_bound);
      guest_bind(&dev.indices,0);freed_bound=0; }
    // A diagnostic list naming headlighton runs the feature without the switch; the held Off pass stays native.
    unsetenv("NFS_HEADLIGHT_PROJECTION");option=-1;diag_on=1;listed_on=1;
    CHECK(headlights_enabled());held_variant="headlightoff";CHECK(!headlights_enabled());
    held_variant="headlighton";listed_on=0;CHECK(headlights_enabled());held_variant=NULL;CHECK(headlights_enabled());
    diag_on=0;CHECK(headlights_enabled());setenv("NFS_HEADLIGHT_PROJECTION","on",1);option=-1;
    floor_receiver=1;
    // A horizontal dark road (1% linear reflectance), 50 m ahead and .65 m below the lamp, must
    // retain readable radiance through the actual receiver shader and maps.
    float asphalt[4]={.09985282f,.09985282f,.09985282f,.37f};
    [diffuse replaceRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0 withBytes:asphalt bytesPerRow:16];
    night_scale=8192;prepare_fixture();float packed_night_scale=prepared.lamps[0].position[3];
    install_camera(50,1.15,atan2(-.65,50)*180/M_PI);install_lamps(0);
    prepared.lamps[0].position[3]=packed_night_scale;
    memset(camera_vp,0,sizeof camera_vp);camera_vp[0][0]=camera_vp[2][1]=1/halfwidth;
    camera_vp[1][2]=.001f;camera_vp[3][3]=1;camera_vp[3][0]=-centre[0]/halfwidth;
    camera_vp[3][1]=-centre[2]/halfwidth;camera_vp[3][2]=.5f-centre[1]*.001f;
    constants();memcpy(G+M32(0x919650)+0x80,camera_vp,64);
    receiver_normal[0]=receiver_normal[2]=0;receiver_normal[1]=1;
    clear_maps();float night_road=render_receiver(1,&alpha)-baseline;
    printf("night road at 50m radiance %.9g (minimum .01)\n",night_road);
    CHECK(night_road>=.01f);
    night_scale=1;floor_receiver=0;
    wall_self_shadow(0);wall_self_shadow(1);
    if(!mutation){
        sky_schedule_case(4,1,0,2,2);
        setenv("BOOT_DIAG_BEAM_PROFILE","cookie-original",1);
        sky_schedule_case(4,1,0,2,2);
        unsetenv("BOOT_DIAG_BEAM_PROFILE");
        sky_schedule_case(4,1,1,0,2);
        sky_schedule_case(1,1,0,0,2);
        sky_schedule_case(4,0,0,0,0);
        sky_ray_case(2,0,1);
        sky_ray_case(4,0,1);
        sky_ray_case(2,1,0);
        sky_ray_case(1,0,0);
        sources(argv[1]);
    }
    printf("headlights %s: checks=%u failures=%u caster_draws=%llu receiver_draws=%llu\n",mutation?mutation:"production",checks,failures,(unsigned long long)counters.caster_draws,(unsigned long long)counters.receiver_draws);
    return failures?1:0;
}}

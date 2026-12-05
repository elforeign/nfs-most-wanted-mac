#pragma once
#include "lighting_colour.h"
#include "render_gbuffer.h"
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
#include "night_lamps.h"
#include "rt_shadow.h"
#include "rt_shadow_msl.h"
#endif

/* Depth-reconstructed local lighting. Each game supplies its own streamed lamp
 * records and receiver mask. Multiplicative RGB blending retains the scene's
 * texture and alpha. */
const char *render_contact_source(int reference);
#define LAMP_POOL_CAPACITY 24
typedef struct {float position[4],rgb[4],range[4];} LampPoolLight;
typedef struct {
    float proj[4],size[4],rect[4],bounds[4],tune[4];
    LampPoolLight lamps[LAMP_POOL_CAPACITY];
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
    float receiver_up[4]; // view-space world up; .w enables the MW receiver rules
#endif
} LampPoolParams;
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
enum { LAMP_SHADOW_SCALE = 4, LAMP_SHADOW_MAX_TILES = 1024 };
#define LAMP_SHADOW_FORMAT MTLPixelFormatRGBA16Float
typedef struct {
    uint32_t rect[4];
    uint32_t tiles_w, tile_shift, history_valid, scale;
    uint32_t phase, padding[3];
    float prev_view[3][4];
} LampShadowGrid;
#endif

#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
#define LAMP_POOL_WARM_K NIGHT_LAMP_WARM_K
#else
#define LAMP_POOL_WARM_K 2700.f
#endif
static inline void lamp_pool_warm_white(float rgb[3]) {
    float y=lighting_colour_luminance(rgb),w[3];
    lighting_colour_white(LAMP_POOL_WARM_K,w);
    for(unsigned j=0;j<3;j++)rgb[j]=y*w[j];
}
static const char *lamp_pool_vertex =
"#include <metal_stdlib>\nusing namespace metal;\n"
"struct VOut {float4 pos [[position]];float2 uv;};\n"
"vertex VOut vs_full(uint v [[vertex_id]]){float2 p=float2((v<<1)&2,v&2);return {float4(p*float2(2,-2)+float2(-1,1),0,1),p};}\n";
// GB_MODE 0 uses today's depth-only receiver normal. The packed atlas never
// averages coverage or motion across MSAA samples.
static const char *lamp_pool_shader =
"struct Lamp {float4 position;float4 rgb;float4 range;};\n"
"struct LK {AK k;Lamp lamps[24];"
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
"float4 receiver_up;"
#endif
"};\n"
#if !defined(NFS_GAME) || NFS_GAME == NFS_GAME_PRIVATE
"fragment float4 fs_lamplight(VOut i [[stage_in]],depth2d<float> z [[texture(1)]],texture2d<float> mask [[texture(3)]],constant LK &c [[buffer(0)]]){"
"constexpr sampler pt(coord::normalized,filter::nearest,address::clamp_to_edge);"
// Receiver weight, not a cut: protected texels (cars) are 0, a flare's glow
// keeps the light it leaves (1-alpha), so its faint tail shows no edge.
"float raw=ao_depth(z,i.uv,c.k),cover=mask.sample(pt,c.k.rect.xy+i.uv*c.k.rect.zw).r;if(raw>=0.999999||cover<=0.0)return float4(0);"
"float3 p=ao_point(i.uv,raw,c.k),n=ao_normal(z,i.uv,c.k),energy=float3(0);"
"for(uint j=0;j<uint(c.k.tune.x);++j){Lamp light=c.lamps[j];float3 delta=light.position.xyz-p;float d2=dot(delta,delta);"
"if(d2>=light.position.w)continue;"
"float incidence=max(dot(n,delta)*rsqrt(max(d2,1e-6)),0.0);"
// X360 09C0DE10 diffuse lobe. The overlay stores its authored radius and
// intensity, and these highway contexts all use the same first-light gain.
"if(light.range.x>0.0){energy+=light.rgb.xyz*float3(1.0,0.65,0.15)*incidence*(3.0*light.range.x/(2.0*d2+light.range.x));continue;}"
"float fade=d2<=light.rgb.w?1.0:clamp((light.position.w-d2)/max(light.position.w-light.rgb.w,1e-6),0.0,1.0);"
"energy+=light.rgb.xyz*c.k.tune.y*fade*incidence*(36.0/max(d2,36.0));}"
"return float4(energy*cover,0);}\n"
#else
"#if GB_MODE\n"
GBUFFER_READ_MSL
"#if GB_MODE == 2\n"
GBUFFER_SAMPLE_MSL
"#endif\n"
"#endif\n"
NIGHT_LAMP_RADIANCE_MSL
"static float lamp_pool_incident(Lamp lamp,float3 delta,float d2,float incidence,constant LK &c) {\n"
" float lux=night_lamp_incident(d2,lamp.rgb.w*lamp.range.x,lamp.range.y,lamp.range.z,lamp.position.w,incidence);\n"
// Street fixtures cast downward from their bulb. Fall off above it without
// cutting through a canopy at a hard plane. Imported point lights are omnidirectional.
" if(c.receiver_up.w!=0 && lamp.range.w>0)lux*=1.f-smoothstep(0.f,4.2f,-dot(delta,c.receiver_up.xyz));\n"
" return lux;\n"
"}\n"
"static float4 lamp_pool_colour(float4 scene,float lux,float cover,constant LK &c) {\n"
" float light=night_lamp_shoulder(lux,c.k.tune.z)*c.k.tune.y;\n"
// Fetching the scene in tile memory avoids the destination-colour blend factor's clamp.
" if(c.k.tune.w==0)return float4(scene.rgb*(1+c.lamps[0].rgb.xyz*(light*cover)),scene.a);\n"
" float peak=max(scene.r,max(scene.g,scene.b))/.12f;\n"
" return float4(scene.rgb*(1+c.lamps[0].rgb.xyz*(1.12f*light*cover/(1+peak*peak))),scene.a);\n"
"}\n"
"#if !RT_LOCAL_SHADOWS\n"
"fragment float4 fs_lamplight(VOut i [[stage_in]],depth2d<float> z [[texture(1)]],texture2d<float> mask [[texture(3)]],constant LK &c [[buffer(0)]],float4 scene [[color(0)]]\n"
"#if GB_MODE == 1\n"
",texture2d<uint,access::read> gb [[texture(4)]]\n"
"#elif GB_MODE == 2\n"
",texture2d_ms<uint,access::read> gb [[texture(4)]],depth2d_ms<float,access::read> zs [[texture(5)]]\n"
"#endif\n"
"){"
"constexpr sampler pt(coord::normalized,filter::nearest,address::clamp_to_edge);"
"float raw=ao_depth(z,i.uv,c.k),cover=mask.sample(pt,c.k.rect.xy+i.uv*c.k.rect.zw).r;"
"if(raw>=0.999999||cover<=0.0)return scene;"
"float3 p=ao_point(i.uv,raw,c.k);\n"
"#if GB_MODE == 1\n"
"uint2 surf=gb.read(uint2(i.pos.xy)).xy;\n"
"#elif GB_MODE == 2\n"
"uint2 surf=gb_depth_sample(gb,zs,uint2(i.pos.xy),raw);\n"
"#endif\n"
"#if GB_MODE\n"
"if(c.receiver_up.w!=0 && gb_is_car(surf))return scene;\n"
"float3 n=gb_class(surf)?gb_normal(surf):ao_normal(z,i.uv,c.k);\n"
"#else\n"
"float3 n=ao_normal(z,i.uv,c.k);\n"
"#endif\n"
"float lux=0;"
"for(uint j=0;j<uint(c.k.tune.x);++j){Lamp light=c.lamps[j];float3 delta=light.position.xyz-p;float d2=dot(delta,delta);"
"if(d2>=light.position.w)continue;"
"float incidence=max(dot(n,delta)*rsqrt(max(d2,1e-6)),0.0);"
"lux+=lamp_pool_incident(light,delta,d2,incidence,c);}"
"return lamp_pool_colour(scene,lux,cover,c);}\n"
"#endif\n"
#endif
;
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
static const char lamp_shadow_shader[] =
"struct LampShadowGrid {uint4 rect; uint tiles_w,tile_shift,history_valid,scale; uint4 phase; float4 prev_view[3];};\n"
"static uint lamp_tile(uint2 p,constant LampShadowGrid &g) {uint2 tile=p>>g.tile_shift;return tile.y*g.tiles_w+tile.x;}\n"
"static float3 lamp_world(float4 p,constant float4 *transform) {\n"
" return float3(dot(transform[0],p),dot(transform[1],p),dot(transform[2],p));\n"
"}\n"
"static uint2 lamp_mask_pixel(uint2 at,constant LampShadowGrid &g) {\n"
" return min(at*g.scale+g.scale/2,g.rect.zw-1);\n"
"}\n"
// Distance from a tap to the visible receiver plane, in view-space metres.
// Comparing camera Z directly leaves horizontal bands on grazing surfaces.
"static float3 lamp_receiver_plane(float3 n,float2 pixel,constant AK &k) {\n"
" float2 pitch=k.size.xy*k.proj.xy*float2(2,-2);\n"
" float2 direction=(pixel+.5f)*pitch+k.proj.xy*float2(-1,1);\n"
" return float3(n.xy*pitch,dot(n,float3(direction,1)));\n"
"}\n"
"static float lamp_plane_weight(float3 plane,float z,float2 delta,float sample_z,float inverse_tolerance) {\n"
" float distance=plane.z*(sample_z-z)+sample_z*dot(plane.xy,delta);\n"
" return saturate(1.f-abs(distance)*inverse_tolerance);\n"
"}\n"
"static float lamp_normal_weight(float3 n,float2 sample) {\n"
" return saturate(5.f*dot(n,ao_decode(sample))-3.7f);\n"
"}\n"
"#if GB_MODE == 1\n"
"#define LAMP_SURFACE_BINDINGS ,texture2d<uint,access::read> gb [[texture(4)]]\n"
"#define LAMP_SURFACE gb.read(at).xy\n"
"#elif GB_MODE == 2\n"
"#define LAMP_SURFACE_BINDINGS ,texture2d_ms<uint,access::read> gb [[texture(4)]],depth2d_ms<float,access::read> zs [[texture(5)]]\n"
"#define LAMP_SURFACE gb_depth_sample(gb,zs,at,raw)\n"
"#else\n"
"#define LAMP_SURFACE_BINDINGS\n"
"#endif\n"
"fragment float4 fs_lamp_mask(VOut i [[stage_in]],depth2d<float> z [[texture(1)]],\n"
" texture2d<float,access::read> history [[texture(6)]],constant LK &c [[buffer(0)]],\n"
" constant float4 *view_to_world [[buffer(1)]],constant LampShadowGrid &g [[buffer(2)]],constant uint *tiles [[buffer(3)]],\n"
" RT_SHADOW_BINDINGS LAMP_SURFACE_BINDINGS) {\n"
" uint2 pix=lamp_mask_pixel(uint2(i.pos.xy),g);\n"
" uint candidates=tiles[lamp_tile(pix,g)]; if(!candidates)return float4(0);\n"
" uint2 at=g.rect.xy+pix; float raw=z.read(at); if(raw>=.999999f)return float4(0);\n"
" float2 uv=(float2(pix)+.5f)*c.k.size.xy; float3 p=ao_point(uv,raw,c.k);\n"
"#if GB_MODE\n"
" uint2 surf=LAMP_SURFACE;\n"
" if(c.receiver_up.w!=0 && gb_is_car(surf))return float4(0);\n"
" float3 n=gb_class(surf)?gb_normal(surf):ao_normal(z,uv,c.k);\n"
"#else\n"
" float3 n=ao_normal(z,uv,c.k);\n"
"#endif\n"
" float4 value=float4(0,p.z,ao_encode(n));\n"
" float3 energy=0;uint3 strongest=0;\n"
" while(candidates) {\n"
"  uint j=ctz(candidates);candidates&=candidates-1;\n"
"  Lamp light=c.lamps[j];float3 delta=light.position.xyz-p;float d2=dot(delta,delta);\n"
"  if(d2>=light.position.w)continue;\n"
"  float incidence=max(dot(n,delta)*rsqrt(max(d2,1e-6f)),0.f);\n"
"  float w=lamp_pool_incident(light,delta,d2,incidence,c);\n"
"  if(w>energy.x){energy=float3(w,energy.xy);strongest=uint3(j,strongest.xy);}\n"
"  else if(w>energy.y){energy.yz=float2(w,energy.y);strongest.yz=uint2(j,strongest.y);}\n"
"  else if(w>energy.z){energy.z=w;strongest.z=j;}\n"
" }\n"
" if(energy.x<=0)return value;\n"
" float3 world=lamp_world(float4(p,1),view_to_world),normal=lamp_world(float4(n,0),view_to_world);\n"
" float lux=0,uncertainty=0;\n"
" float2 disk=rt_shadow_disk(g.phase.x,uint2(i.pos.xy));\n"
" for(uint s=0;s<3 && energy[s]>0;++s) {\n"
"  Lamp light=c.lamps[strongest[s]];\n"
"  float3 lamp=lamp_world(float4(light.position.xyz,1),view_to_world);\n"
"  bool area=energy[s]>=.2f*energy.x;\n"
"  uint fixture=uint(max(light.range.w-1.f,0.f));\n"
"  float2 samples=rt_shadow_lamp_samples(world,lamp,normal,disk,area,RT_SHADOW_ARGS,light.range.w>0,fixture);\n"
"  lux+=.5f*(samples.x+samples.y)*energy[s];uncertainty+=abs(samples.x-samples.y)*energy[s];\n"
" }\n"
"#if GB_MODE\n"
" if(g.history_valid && uncertainty>0 && gb_has_motion(surf)) {\n"
// Nearest history texel around the actual integer centre for odd scales.
"  float2 last=(float2(pix)+gb_motion(surf)+(.5f*g.scale-float(g.scale/2)))/g.scale;\n"
"  if(all(last>=0) && all(last<float2(history.get_width(),history.get_height()))) {\n"
"   float4 h=history.read(uint2(last));float prev_z=dot(g.prev_view[2],float4(world,1));\n"
"   if(h.y>0 && abs(h.y-prev_z)<.06f+prev_z*.012f &&\n"
"      dot(lamp_world(float4(normal,0),g.prev_view),ao_decode(h.zw))>.92f) {\n"
// Receiver motion cannot carry the caster's motion. Each light whose rays
// agree gets zero history weight, and history can only refine the remainder.
"    lux=rt_shadow_accumulate(lux,h.x,uncertainty);\n"
"   }\n"
"  }\n"
" }\n"
"#endif\n"
" value.x=lux;return value;\n"
"}\n"
"fragment float4 fs_lamp_filter(VOut i [[stage_in]],texture2d<float,access::read> raw [[texture(6)]],\n"
" constant LK &c [[buffer(0)]],constant LampShadowGrid &g [[buffer(2)]]) {\n"
" int2 at=int2(i.pos.xy),max_at=int2(raw.get_width(),raw.get_height())-1;\n"
" float4 mid=raw.read(uint2(at));\n"
" if(mid.y<=0)return mid;\n"
" float2 pixel=float2(lamp_mask_pixel(uint2(at),g));\n"
" float3 n=ao_decode(mid.zw),plane=lamp_receiver_plane(n,pixel,c.k);\n"
" float inverse_tolerance=1.f/(.035f+mid.y*.0015f);\n"
" float lux=4.f*mid.x,weights=4.f;\n"
" for(int y=-2;y<=2;++y)for(int x=-2;x<=2;++x) {\n"
"  if(x==0 && y==0)continue;\n"
"  uint2 tap=uint2(clamp(at+int2(x,y),int2(0),max_at));\n"
"  float4 sample=raw.read(tap);\n"
"  if(sample.y<=0)continue;\n"
"  float2 delta=float2(lamp_mask_pixel(tap,g))-pixel;\n"
"  float spatial=(abs(x)<2 ? 2.f : 1.f)*(abs(y)<2 ? 2.f : 1.f);\n"
"  float w=spatial*lamp_plane_weight(plane,mid.y,delta,sample.y,inverse_tolerance);\n"
"  if(w>0.f && any(mid.zw!=sample.zw))w*=lamp_normal_weight(n,sample.zw);\n"
"  lux+=w*sample.x;weights+=w;\n"
" }\n"
" return float4(lux/weights,mid.yzw);\n"
"}\n"
"fragment float4 fs_lamplight(VOut i [[stage_in]],depth2d<float> z [[texture(1)]],texture2d<float> receivers [[texture(3)]],\n"
" texture2d<float> mask [[texture(6)]],constant LK &c [[buffer(0)]],constant LampShadowGrid &g [[buffer(2)]],\n"
" constant uint *tiles [[buffer(3)]],float4 scene [[color(0)]] LAMP_SURFACE_BINDINGS) {\n"
" uint2 at=uint2(i.pos.xy),pix=at-g.rect.xy; if(!tiles[lamp_tile(pix,g)])return scene;\n"
" constexpr sampler footprint(coord::pixel,filter::nearest,address::clamp_to_edge);\n"
" float2 q=(float2(pix)-float(g.scale/2))/g.scale,base=floor(q),f=fract(q);\n"
" if(!any(mask.gather(footprint,base+1.f)>0.f))return scene;\n"
" float raw=z.read(at);if(raw>=.999999f)return scene;\n"
" float2 hi=float2(mask.get_width(),mask.get_height())-1;\n"
" float depth=ao_z(raw,c.k);\n"
" float4 taps[4];uint2 centres[4];\n"
" for(uint y=0;y<2;++y)for(uint x=0;x<2;++x) {\n"
"  uint2 sample_at=uint2(clamp(base+float2(x,y),float2(0),hi));\n"
"  uint tap=2*y+x;taps[tap]=mask.read(sample_at);\n"
"  centres[tap]=lamp_mask_pixel(sample_at,g);\n"
" }\n"
" float2 uv=(float2(pix)+.5f)*c.k.size.xy;\n"
"#if GB_MODE\n"
" uint2 surf=LAMP_SURFACE;\n"
" if(c.receiver_up.w!=0 && gb_is_car(surf))return scene;\n"
" float3 n=gb_class(surf)?gb_normal(surf):ao_normal(z,uv,c.k);\n"
"#else\n"
" float3 n=ao_normal(z,uv,c.k);\n"
"#endif\n"
" float3 plane=lamp_receiver_plane(n,float2(pix),c.k);\n"
// A common normal weight cancels when the taps are normalized. Check that
// normal once on continuous surfaces, while keeping the hard fold rejection.
" bool common=all(taps[0].zw==taps[1].zw) && all(taps[0].zw==taps[2].zw) && all(taps[0].zw==taps[3].zw);\n"
" if(common && lamp_normal_weight(n,taps[0].zw)<=0)return scene;\n"
" float inverse_tolerance=1.f/(.035f+depth*.0015f);\n"
" float lux=0,weights=0;\n"
" for(uint y=0;y<2;++y)for(uint x=0;x<2;++x) {\n"
"  uint tap=2*y+x;float4 sample=taps[tap];\n"
"  if(sample.y<=0)continue;\n"
"  float2 delta=float2(centres[tap])-float2(pix);\n"
"  float spatial=(x?f.x:1-f.x)*(y?f.y:1-f.y);\n"
"  float w=spatial*lamp_plane_weight(plane,depth,delta,sample.y,inverse_tolerance);\n"
"  if(!common)w*=lamp_normal_weight(n,sample.zw);\n"
"  weights+=w;lux+=w*sample.x;\n"
" }\n"
" if(lux<=0)return scene;\n"
" constexpr sampler pt(coord::normalized,filter::nearest,address::clamp_to_edge);\n"
" float cover=receivers.sample(pt,c.k.rect.xy+i.uv*c.k.rect.zw).r;\n"
" return lamp_pool_colour(scene,lux/max(weights,1e-6f),cover,c);\n"
"}\n";
#endif
enum { LAMP_POOL_RAY_MODE = 3 };
static id<MTLLibrary> lamp_pool_library[6];
static id<MTLRenderPipelineState> lamp_pool_pso[6][3][9];
static inline id<MTLLibrary> lamp_pool_shader_library(unsigned mode) {
    if(!lamp_pool_library[mode]) {
        NSError *error=nil;
        const char *prefix = "", *shadow = "";
        int compact = 0;
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
        if(mode>=LAMP_POOL_RAY_MODE){prefix=rt_shadow_msl;shadow=lamp_shadow_shader;}
        compact = render_gbuffer_compact;
#endif
        NSString *source=[NSString stringWithFormat:@"#define GB_MODE %u\n#define GB_COMPACT %d\n%s%s%s%s%s",
            mode%LAMP_POOL_RAY_MODE,compact,prefix,lamp_pool_vertex,render_contact_source(1),lamp_pool_shader,shadow];
        lamp_pool_library[mode]=pipeline_library_source(source,"lamplight",&error);
        if(!lamp_pool_library[mode]){
            fprintf(stderr,"lamplight shader: %s\n",error.localizedDescription.UTF8String);
            if(mode)return nil;
            abort();
        }
    }
    return lamp_pool_library[mode];
}
static inline id<MTLRenderPipelineState> lamp_pool_pipeline_mode(MTLPixelFormat format,NSUInteger samples,unsigned mode) {
    unsigned slot=format==MTLPixelFormatBGRA8Unorm?0:format==MTLPixelFormatRGBA8Unorm?1:2;
    if((slot==2 && format!=MTLPixelFormatRGBA16Float)||samples>8)return nil;
    if(!lamp_pool_pso[mode][slot][samples]) {
        id<MTLLibrary> library=lamp_pool_shader_library(mode);
        if(!library)return nil;
        MTLRenderPipelineDescriptor *d=[MTLRenderPipelineDescriptor new];
        d.vertexFunction=[library newFunctionWithName:@"vs_full"];
        d.fragmentFunction=[library newFunctionWithName:@"fs_lamplight"];
        d.colorAttachments[0].pixelFormat=format;d.rasterSampleCount=samples;
#if !defined(NFS_GAME) || NFS_GAME == NFS_GAME_PRIVATE
        d.colorAttachments[0].blendingEnabled=YES;
        d.colorAttachments[0].sourceRGBBlendFactor=MTLBlendFactorDestinationColor;
        d.colorAttachments[0].destinationRGBBlendFactor=MTLBlendFactorOne;
#endif
        d.colorAttachments[0].writeMask=MTLColorWriteMaskRed|MTLColorWriteMaskGreen|MTLColorWriteMaskBlue;
        lamp_pool_pso[mode][slot][samples]=pipeline_build(d,"lamplight",NULL);
    }
    return lamp_pool_pso[mode][slot][samples];
}
static inline id<MTLRenderPipelineState> lamp_pool_pipeline(MTLPixelFormat format,NSUInteger samples) {
    return lamp_pool_pipeline_mode(format,samples,0);
}
/* Loading prewarm: build the pass for every target format it can meet, so the first night frame builds nothing. */
static inline void lamp_pool_prewarm(void) {
    const char *e=getenv("NFS_PSO_PREWARM");
    if(e && !atoi(e))return;
    for(NSNumber *format in @[@(MTLPixelFormatBGRA8Unorm),@(MTLPixelFormatRGBA8Unorm),@(MTLPixelFormatRGBA16Float)])
        for(NSUInteger samples=1;samples<=8;samples*=2)
            if([mtl supportsTextureSampleCount:samples]) {
                lamp_pool_pipeline(format.unsignedIntegerValue,samples);
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
                if(render_gbuffer_on)
                    for(unsigned mode=1;mode<=2;++mode)lamp_pool_pipeline_mode(format.unsignedIntegerValue,samples,mode);
#endif
            }
}
static inline id<MTLRenderCommandEncoder> lamp_pool_encoder(id<MTLRenderPipelineState> pipeline, id<MTLTexture> target,
                                  id<MTLTexture> z, id<MTLTexture> receivers,
                                  const uint32_t viewport[4], const LampPoolParams *k,
                                  id<MTLTexture> surface, id<MTLTexture> samples, const char *label) {
    MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture=target;rp.colorAttachments[0].loadAction=MTLLoadActionLoad;rp.colorAttachments[0].storeAction=MTLStoreActionStore;
    if(gpt_on)gpt_render(rp,"%s",label);
    id<MTLRenderCommandEncoder> e=[cmd renderCommandEncoderWithDescriptor:rp];e.label=@"lamplight";if(gpt_on)gpt_name(e);
    [e setViewport:(MTLViewport){viewport[0],viewport[1],viewport[2],viewport[3],0,1}];
    [e setScissorRect:(MTLScissorRect){viewport[0],viewport[1],viewport[2],viewport[3]}];
    [e setRenderPipelineState:pipeline];[e setFragmentTexture:z atIndex:1];[e setFragmentTexture:receivers atIndex:3];
    if(surface)[e setFragmentTexture:surface atIndex:4];
    if(samples)[e setFragmentTexture:samples atIndex:5];
    [e setFragmentBytes:k length:sizeof *k atIndex:0];
    return e;
}

static inline void lamp_pool_finish(id<MTLRenderCommandEncoder> e) {
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[e endEncoding];
}

static inline void lamp_pool_draw(id<MTLRenderPipelineState> pipeline, id<MTLTexture> target,
                                  id<MTLTexture> z, id<MTLTexture> receivers,
                                  const uint32_t viewport[4], const LampPoolParams *k) {
    lamp_pool_finish(lamp_pool_encoder(pipeline,target,z,receivers,viewport,k,nil,nil,"lamplight"));
}

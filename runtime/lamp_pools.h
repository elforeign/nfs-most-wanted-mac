#pragma once
#include "lighting_colour.h"
#include "render_gbuffer.h"
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
#include <string.h>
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
    float traffic[4], beams[LAMP_POOL_CAPACITY][8]; // view-space up and count, then origin/gain and direction/packed shadow slot + fade
    float tunnel[4]; // legacy white, tunnel fade
    float west[4],east[4],crossroad[4],coast[4]; // portal planes, lateral plane, enable, camera Z, reserved and far bounce depth
    float bounce[LAMP_POOL_CAPACITY][4]; // h, incident light, spread squared, inverse fade width
    uint32_t bounce_mask[256]; // conservative view XZ grid, outer cells open
    float fixture[4]; // other authored tube RGB and enable
    float receiver_up[4]; // view-space world up; .w enables the MW receiver rules
#else
    uint32_t tile_grid[4]; // viewport origin, tile columns, tile shift
#endif
} LampPoolParams;

// Project tangent rays of the light sphere. A sphere crossing the camera
// plane can still be bounded on one side of the view.
static inline int lamp_axis_tiles(float center,float depth,float radius,float scale,
                                  unsigned pixels,unsigned tile,unsigned padding,unsigned *first,unsigned *end) {
    double min_q=-INFINITY,max_q=INFINITY;
    if (depth>radius) {
        double dz=((double)depth-radius)*((double)depth+radius);
        double midpoint=(double)center*depth;
        double extent=radius*sqrt((double)center*center+dz);
        min_q=(midpoint-extent)/dz;
        max_q=(midpoint+extent)/dz;
    } else {
        if (center>radius) min_q=((double)center-radius)/((double)depth+radius);
        if (center<-radius) max_q=((double)center+radius)/((double)depth+radius);
    }
    double a=min_q*scale,b=max_q*scale;
    double low=(.5+.5*fmin(a,b))*pixels-padding;
    double high=(.5+.5*fmax(a,b))*pixels+padding;
    if (high<=0 || low>=pixels) return 0;
    *first=(unsigned)fmax(low,0)/tile;
    *end=MIN((pixels+tile-1)/tile,(unsigned)fmin(high,pixels)/tile+1);
    return 1;
}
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
// The road patch under a lamp is independent of the receiver. Bucket its
// sphere in view XZ so the fragment only visits lights that can reach it.
static inline void tunnel_bounce(LampPoolParams *k, unsigned count) {
    const float *up=k->receiver_up;
    for (unsigned j=0;j<count;++j) {
        const LampPoolLight *l=k->lamps+j;
        if (l->range[0]!=7.f) continue;
        const float *p=l->position;
        float h=p[0]*up[0]+p[1]*up[1]+p[2]*up[2]+1.7f;
        if (h<=0 || h*h>=p[3]) continue;
        float inverse=1.f/(p[3]-l->range[2]);
        float t=fmaxf(0,(h*h-l->range[2])*inverse);
        float hit=l->rgb[3]*l->range[0]*(1-t*t*(3-2*t))/(2*h*h+l->range[1]);
        memcpy(k->bounce[j],(float[]){h,hit,h*h+.5f*l->range[1],inverse},sizeof k->bounce[j]);
        float radius=sqrtf(p[3]);
        k->coast[3]=fmaxf(k->coast[3],p[2]+radius+.001f);
        // Two-metre cells. The edge cells extend to infinity so nothing
        // outside the near grid gets dropped, including long-range lamps.
        for (int z=0;z<16;++z) {
            float dz=z==15 ? fmaxf(0,30-p[2]) : fmaxf(0,fabsf(2*z+1-p[2])-1);
            if (dz>radius) continue;
            float span=sqrtf(fmaxf(0,p[3]-dz*dz))+.001f;
            int first=fminf(15,fmaxf(0,8+.5f*(p[0]-span)));
            int last=fminf(15,fmaxf(0,8+.5f*(p[0]+span)));
            for (int x=first;x<=last;++x) k->bounce_mask[16*z+x]|=1u<<j;
        }
    }
}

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
"float4 traffic,beams[48],tunnel,west,east,crossroad,coast,bounce[24];uint bounce_mask[256];float4 fixture,receiver_up;"
#else
"\n#if LAMP_TILES\n"
"uint4 tile_grid;\n"
"#endif\n"
#endif
"};\n"
#if !defined(NFS_GAME) || NFS_GAME == NFS_GAME_PRIVATE
"fragment float4 fs_lamplight(VOut i [[stage_in]],depth2d<float> z [[texture(1)]],texture2d<float> mask [[texture(3)]],constant LK &c [[buffer(0)]]\n"
"#if LAMP_TILES\n"
",constant uint *tiles [[buffer(1)]]\n"
"#endif\n"
"){\n"
"#if LAMP_TILES\n"
"uint2 tile=(uint2(i.pos.xy)-c.tile_grid.xy)>>c.tile_grid.w;\n"
"uint candidates=tiles[tile.y*c.tile_grid.z+tile.x];if(!candidates)return float4(0);\n"
"#endif\n"
"constexpr sampler pt(coord::normalized,filter::nearest,address::clamp_to_edge);"
// Receiver weight, not a cut: protected texels (cars) are 0, a flare's glow
// keeps the light it leaves (1-alpha), so its faint tail shows no edge.
"float raw=ao_depth(z,i.uv,c.k),cover=mask.sample(pt,c.k.rect.xy+i.uv*c.k.rect.zw).r;if(raw>=0.999999||cover<=0.0)return float4(0);"
"float3 p=ao_point(i.uv,raw,c.k),n=ao_normal(z,i.uv,c.k),energy=float3(0);"
"\n#if LAMP_TILES\n"
"while(candidates){uint j=ctz(candidates);candidates&=candidates-1;\n"
"#else\n"
"for(uint j=0;j<uint(c.k.tune.x);++j){\n"
"#endif\n"
"Lamp light=c.lamps[j];float3 delta=light.position.xyz-p;float d2=dot(delta,delta);"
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
"static float lamp_pool_incident(Lamp lamp,float3 delta,float d2,float incidence,float3 n,constant LK &c) {\n"
" float lux=night_lamp_incident(d2,lamp.rgb.w*lamp.range.x,lamp.range.y,lamp.range.z,lamp.position.w,incidence);\n"
// Keep the old canopy fade. The imported lights use the 7 (70 x .1) gain
// from night_lamp_gain. Suppress upward light on the ceiling, preserving wall pools.
" if(c.receiver_up.w!=0 && lamp.range.w>0)lux*=1.f-smoothstep(0.f,4.2f,-dot(delta,c.receiver_up.xyz));\n"
" if(c.tunnel.w>0 && lamp.range.x==7.f) {\n"
"  float above=-dot(delta,c.receiver_up.xyz);\n"
"  float ceiling=smoothstep(.35f,.75f,-dot(n,c.receiver_up.xyz));\n"
"  lux*=1.f-c.tunnel.w*ceiling*smoothstep(0.f,.4f,above);\n"
" }\n"
" return lux;\n"
"}\n"
// Elliptical cones with a dipped upper cutoff. Sum before the shoulder so
// overlapping beams share one limit. The receiver is always a depth sample.
// Traffic light is additive, after the sun composite. Attenuate only its
// contribution under the car, leaving the open cone and the scene unchanged.
"static float traffic_contact(texture2d<float> ground,float2 uv,constant LK &c) {\n"
" constexpr sampler linear_grid(coord::normalized,filter::linear,address::clamp_to_edge);\n"
" return c.k.size.z>0.f ? ground.sample(linear_grid,uv,level(0)).y : 0.f;\n"
"}\n"
// Each 160 x 96 strip stores forward metres. Raise the comparison by one
// texel so rays grazing the road do not see the road itself as a wall.
"static float traffic_shadow(float3 d,float t,float3 axis,float3 up,float code,texture2d<float> walls) {\n"
" float3 right=normalize(cross(up,axis));\n"
" float2 slope=float2(dot(d,right),dot(d,cross(axis,right)))/t;\n"
" float2 q=slope*float2(80,192)+float2(80,61.44f);\n"
" float edge=saturate(min(min(q.x,160-q.x),min(q.y,96-q.y))*.5f);\n"
" float slot=floor(code*.5f);\n"
" q=clamp(q+float2(0,1.2f),float2(.5f),float2(159.5f,95.5f))+float2(0,slot*96);\n"
" constexpr sampler s(coord::pixel,address::clamp_to_edge,filter::nearest);\n"
" float4 z=walls.gather(s,q);float2 f=fract(q-.5f);\n"
" float4 blocked=smoothstep(float4(.16f),float4(.45f),t-z);\n"
// A single grazing corner should not dim an otherwise open footprint.
" float coverage=mix(mix(blocked.w,blocked.z,f.x),mix(blocked.x,blocked.y,f.x),f.y);\n"
" return edge*(code-2*slot)*smoothstep(.20f,.80f,coverage);\n"
"}\n"
"static float4 traffic_colour(float4 scene,float3 p,constant LK &c,float contact,texture2d<float> walls) {\n"
" float sum=0;\n"
" for(uint j=0;j<uint(c.traffic.w);++j){\n"
"  float4 origin=c.beams[2*j];float3 axis=c.beams[2*j+1].xyz,d=p-origin.xyz;\n"
"  float t=dot(d,axis);if(t<=0 || t>=24.f)continue;\n"
"  float3 radial=d-axis*t;float h=dot(radial,c.traffic.xyz);\n"
"  float side=sqrt(max(0.f,dot(radial,radial)-h*h))/(1.6f+.28f*t);\n"
"  float vertical=(h+.055f*t)/(.85f+.085f*t);\n"
"  float r=sqrt(side*side+vertical*vertical);\n"
"  float light=origin.w*smoothstep(0.f,3.f,t)*(1-smoothstep(8.f,24.f,t))*(1-smoothstep(0.f,1.f,r));\n"
"  float code=c.beams[2*j+1].w;\n"
"  if(code>0 && light>0)light*=1-traffic_shadow(d,t,axis,c.traffic.xyz,code,walls);\n"
"  sum+=light;\n"
" }\n"
" // Low beams reach below the sill. Close the beam only in the dense core.\n"
" float transmission=1.f-smoothstep(.20f,1.f,contact);\n"
" return float4(scene.rgb+transmission*transmission*.5f*(1.5f*sum/(1.f+.5f*sum)),scene.a);\n"
"}\n"
// The coast's fluorescent strips use the cool terrain auxiliary light
// (TRN_CP_IT_Terrain_A_14_AUX08). Keep the original road and lower wall.
"static float coast_weight(float3 p,constant LK &c) {\n"
" float4 q=float4(p,1);\n"
" float depth=min(dot(q,c.west),dot(q,c.east));\n"
" float side=abs(dot(q,c.crossroad));\n"
// The east ramp rises above the west overpass. Exclude the street overhead.
" float z=c.coast.y+dot(p,c.receiver_up.xyz);\n"
" return smoothstep(-38.f,-22.f,depth)*(1.f-smoothstep(25.f,35.f,side))*(1.f-smoothstep(10.f,14.f,z-.15f*max(0.f,200.f-dot(q,c.east))));\n"
"}\n"
"static float3 tunnel_light(float3 scene,float3 p,float3 n,constant LK &c,thread float3 &tint) {\n"
" float3 up=c.receiver_up.xyz;\n"
" float vertical=dot(n,up),height=dot(p,up);\n"
" float surface=1.f-smoothstep(.35f,.75f,vertical);\n"
" if(surface<=0.f)return 0;\n"
" float weight=c.coast.x>0?coast_weight(p,c):c.tunnel.w;\n"
" if(weight<=0)return 0;\n"
" float3 fill=0;\n"
" // Approximate the local road plane at the chase camera's measured height.\n"
" // A diffuse road patch under each fixture returns 10% of its illuminance.\n"
" // LBNL aged asphalt, https://heatisland.lbl.gov/coolscience/cool-pavements\n"
" float upper=smoothstep(0.f,2.f,height);\n"
" if(upper>0 && c.k.tune.y>0){\n"
"  float reflected=0,roadLux=0;\n"
"  if(c.coast.x>0)tint=mix(tint,float3(.76f,.84f,.97f)/.8324f,upper*surface*weight);\n"
"  if(c.fixture.w>0)tint=mix(tint,c.fixture.rgb/dot(c.fixture.rgb,float3(.2126f,.7152f,.0722f)),upper*surface*weight);\n"
"  uint2 cell=uint2(clamp(.5f*p.xz+float2(8,0),0.f,15.f));\n"
"  uint bits=c.bounce_mask[cell.y*16+cell.x];\n"
"  while(bits){\n"
"   uint j=ctz(bits);bits&=bits-1;\n"
"   float4 lamp=c.lamps[j].position,patch=c.bounce[j];\n"
"   float3 delta=lamp.xyz-p;float d2=dot(delta,delta);\n"
"   if(d2>=lamp.w)continue;\n"
"   float3 road=delta-patch.x*up;float r2=dot(road,road);\n"
"   float incidence=saturate(dot(n,road)*rsqrt(max(r2,1e-6f)));\n"
"   float t=saturate((lamp.w-d2)*patch.w);\n"
"   float energy=patch.y*t*t*(3.f-2.f*t);\n"
"   roadLux+=energy;\n"
"   reflected+=.1f*energy*incidence*patch.z/(patch.z+r2);\n"
"  }\n"
"  float3 y=float3(.2126f,.7152f,.0722f);\n"
"  if(reflected>0){\n"
"   float base=dot(scene,y);\n"
"   float ceiling=smoothstep(.35f,.75f,-vertical);\n"
"   float bounce=c.k.tune.y*night_lamp_shoulder(reflected,c.k.tune.z);\n"
// Use the same diffuse response as lamp_pool_colour for a .06 asphalt
// patch. No framebuffer reads from a projected road point.
"   if(c.coast.x>0 || c.fixture.w>0){\n"
"    float litRoad=.06f*1.12f/1.25f*c.k.tune.y*night_lamp_shoulder(roadLux,c.k.tune.z);\n"
"    bounce=min(bounce,.3f*litRoad/.135f);\n"
"   }\n"
"   // Wall pools already include direct light. Tint the baked component at\n"
"   // constant luminance and add only the diffuse share missing from the wall.\n"
"   float wall=(1.f-ceiling)*saturate(4.f*bounce);\n"
"   float3 warm=scene*tint;\n"
"   fill+=upper*wall*(warm*(base/max(dot(warm,y),1e-6f))-scene);\n"
"   fill+=upper*mix(.026f,.135f,ceiling)*tint*bounce;\n"
"   // Bright downward-facing strip texels share the local emitter chromaticity.\n"
"   float strip=smoothstep(.15f,.35f,base)*smoothstep(.65f,.85f,-vertical);\n"
"   fill+=strip*upper*saturate(100.f*reflected)*(base*tint-scene);\n"
"  }\n"
" }\n"
" return fill*(surface*weight);\n"
"}\n"
"static float4 lamp_pool_colour(float4 scene,float lux,float cover,constant LK &c,float3 tint) {\n"
" float light=night_lamp_shoulder(lux,c.k.tune.z)*c.k.tune.y;\n"
// Fetching the scene in tile memory avoids the destination-colour blend factor's clamp.
" if(c.k.tune.w==0)return float4(scene.rgb*(1+tint*(light*cover)),scene.a);\n"
" float peak=max(scene.r,max(scene.g,scene.b))/.12f;\n"
" return float4(scene.rgb*(1+tint*(1.12f*light*cover/(1+peak*peak))),scene.a);\n"
"}\n"
"#if !RT_LOCAL_SHADOWS\n"
"fragment float4 fs_lamplight(VOut i [[stage_in]],depth2d<float> z [[texture(1)]],texture2d<float> mask [[texture(3)]],constant LK &c [[buffer(0)]],texture2d<float> ground [[texture(7)]],texture2d<float> walls [[texture(8)]],float4 scene [[color(0)]]\n"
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
"if((c.receiver_up.w!=0 || c.tunnel.w>0) && gb_is_car(surf))return scene;\n"
"if(!gb_is_car(surf))scene=traffic_colour(scene,p,c,traffic_contact(ground,i.uv,c),walls);\n"
"float3 n=gb_class(surf)?gb_normal(surf):ao_normal(z,i.uv,c.k);\n"
"#else\n"
"scene=traffic_colour(scene,p,c,traffic_contact(ground,i.uv,c),walls);\n"
"float3 n=ao_normal(z,i.uv,c.k);\n"
"#endif\n"
"float lux=0;"
"for(uint j=0;j<uint(c.k.tune.x);++j){Lamp light=c.lamps[j];float3 delta=light.position.xyz-p;float d2=dot(delta,delta);"
"if(d2>=light.position.w)continue;"
"float incidence=max(dot(n,delta)*rsqrt(max(d2,1e-6)),0.0);"
"lux+=lamp_pool_incident(light,delta,d2,incidence,n,c);}"
"float3 tint=c.tunnel.w>0?c.tunnel.xyz:c.lamps[0].rgb.xyz,fill=0;"
"if(c.tunnel.w>0)fill=tunnel_light(scene.rgb,p,n,c,tint);"
"return lamp_pool_colour(scene,lux,cover,c,tint)+float4(fill*cover,0);}\n"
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
"fragment float fs_traffic_depth(VOut i [[stage_in]],constant LK &c [[buffer(0)]],\n"
" constant float4x4 &view [[buffer(1)]],constant uint *indices [[buffer(2)]],RT_SHADOW_BINDINGS) {\n"
" uint j=2*indices[uint(i.pos.y)/96];float3 axis=c.beams[j+1].xyz;\n"
" float3 right=normalize(cross(c.traffic.xyz,axis));\n"
" float2 slope=(float2(i.pos.x,fmod(i.pos.y,96.f))-float2(80,61.44f))/float2(80,192);\n"
" float3 d=axis+right*slope.x+cross(axis,right)*slope.y;\n"
" float3x3 inv=transpose(float3x3(view[0].xyz,view[1].xyz,view[2].xyz));\n"
" ray r;r.origin=inv*(c.beams[j].xyz-view[3].xyz);r.direction=inv*normalize(d);\n"
" r.min_distance=.04f;r.max_distance=32;\n"
// Directional mask omits hidden reflection and panorama proxies.
" return rt_shadow_nearest(r,shadow_world,shadow_world_alpha,(shadow_layers&4)!=0,0x7f)/length(d);\n"
"}\n"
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
"  float w=lamp_pool_incident(light,delta,d2,incidence,n,c);\n"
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
" constant uint *tiles [[buffer(3)]],texture2d<float> ground [[texture(7)]],texture2d<float> walls [[texture(8)]],float4 scene [[color(0)]] LAMP_SURFACE_BINDINGS) {\n"
" uint2 at=uint2(i.pos.xy),pix=at-g.rect.xy;\n"
" if(c.traffic.w>0){float raw=z.read(at);if(raw<.999999f){\n"
"#if GB_MODE\n"
" if(!gb_is_car(LAMP_SURFACE))\n"
"#endif\n"
" scene=traffic_colour(scene,ao_point(i.uv,raw,c.k),c,traffic_contact(ground,i.uv,c),walls);}}\n"
" float3 tint=c.tunnel.w>0?c.tunnel.xyz:c.lamps[0].rgb.xyz;\n"
" float4 fill=0;\n"
" constexpr sampler footprint(coord::pixel,filter::nearest,address::clamp_to_edge);\n"
" float2 q=(float2(pix)-float(g.scale/2))/g.scale,base=floor(q),f=fract(q);\n"
" bool direct=tiles[lamp_tile(pix,g)] && any(mask.gather(footprint,base+1.f)>0.f);\n"
" if(!direct && !c.tunnel.w)return scene;\n"
" float raw=z.read(at);if(raw>=.999999f)return scene;\n"
" float3 p=ao_point(i.uv,raw,c.k);\n"
" bool tunnel=c.tunnel.w>0 && dot(p,c.receiver_up.xyz)>0 && (p.z<c.coast.w || c.fixture.w || c.coast.x);\n"
" if(!direct && !tunnel)return scene;\n"
" float2 uv=(float2(pix)+.5f)*c.k.size.xy;\n"
"#if GB_MODE\n"
" uint2 surf=LAMP_SURFACE;\n"
" if((c.receiver_up.w!=0 || c.tunnel.w>0) && gb_is_car(surf))return scene;\n"
" float3 n=gb_class(surf)?gb_normal(surf):ao_normal(z,uv,c.k);\n"
"#else\n"
" float3 n=ao_normal(z,uv,c.k);\n"
"#endif\n"
" if(tunnel)fill.rgb=tunnel_light(scene.rgb,p,n,c,tint);\n"
" if(!direct)return scene+fill;\n"
" float2 hi=float2(mask.get_width(),mask.get_height())-1;\n"
" float depth=ao_z(raw,c.k);\n"
" float4 taps[4];uint2 centres[4];\n"
" for(uint y=0;y<2;++y)for(uint x=0;x<2;++x) {\n"
"  uint2 sample_at=uint2(clamp(base+float2(x,y),float2(0),hi));\n"
"  uint tap=2*y+x;taps[tap]=mask.read(sample_at);\n"
"  centres[tap]=lamp_mask_pixel(sample_at,g);\n"
" }\n"
" float3 plane=lamp_receiver_plane(n,float2(pix),c.k);\n"
// A common normal weight cancels when the taps are normalized. Check that
// normal once on continuous surfaces, while keeping the hard fold rejection.
" bool common=all(taps[0].zw==taps[1].zw) && all(taps[0].zw==taps[2].zw) && all(taps[0].zw==taps[3].zw);\n"
" if(common && lamp_normal_weight(n,taps[0].zw)<=0)return scene+fill;\n"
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
" if(lux<=0)return scene+fill;\n"
" constexpr sampler pt(coord::normalized,filter::nearest,address::clamp_to_edge);\n"
" float cover=receivers.sample(pt,c.k.rect.xy+i.uv*c.k.rect.zw).r;\n"
" return lamp_pool_colour(scene,lux/max(weights,1e-6f),cover,c,tint)+fill;\n"
"}\n";
#endif
enum { LAMP_POOL_TILES_MODE = 1, LAMP_POOL_RAY_MODE = 3 };
static id<MTLLibrary> lamp_pool_library[6];
static id<MTLRenderPipelineState> lamp_pool_pso[6][3][9];
static inline id<MTLLibrary> lamp_pool_shader_library(unsigned mode) {
    if(!lamp_pool_library[mode]) {
        NSError *error=nil;
        const char *prefix = "", *shadow = "";
        int compact = 0, tiles = 0;
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
        if(mode>=LAMP_POOL_RAY_MODE){prefix=rt_shadow_msl;shadow=lamp_shadow_shader;}
        compact = render_gbuffer_compact;
#else
        tiles = mode==LAMP_POOL_TILES_MODE;
#endif
        NSString *source=[NSString stringWithFormat:@"#define GB_MODE %u\n#define GB_COMPACT %d\n#define LAMP_TILES %d\n%s%s%s%s%s",
            mode%LAMP_POOL_RAY_MODE,compact,tiles,prefix,lamp_pool_vertex,render_contact_source(1),lamp_pool_shader,shadow];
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
#else
                lamp_pool_pipeline_mode(format.unsignedIntegerValue,samples,LAMP_POOL_TILES_MODE);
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

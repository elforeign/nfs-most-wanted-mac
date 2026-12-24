/* Optional generic low beams; photometry and limitations: headlight_profile.h.
 * Two current-frame D32 maps recull scenery and cars independently of the sun.
 * Lamp W includes exposure and level. Fog precedes bloom and output encoding. */
#include "night_lamps.h"
#include "headlights.h"
#include "rt_shadow.h"
#include "autobeam.h"
#include "daynight.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static HLCounters counters;
void headlights_counters(HLCounters *out) { *out = counters; }

#define HL_PROFILE_ARMS(X) \
    X(reference) X(world) X(car) X(grass) X(trees) X(glass) X(all) \
    X(cookie) X(spill) X(shoulder) X(normal) X(depth) X(reflectance) X(half_map) \
    X(cookie_original) X(cookie_zero)
#define HL_ARM_ENUM(name) HL_PROFILE_##name,
enum { HL_PROFILE_ARMS(HL_ARM_ENUM) HL_PROFILE_COUNT };
#undef HL_ARM_ENUM

enum { HL_DIAG_PROFILE=1, HL_DIAG_ORIGINAL, HL_DIAG_PROJECTION_ORIGINAL, HL_DIAG_SKY_ORIGINAL, HL_FRAME_ORIGINAL=1u<<8 };
static int hl_diagnostic_mode(void) {
#ifndef HEADLIGHTS_CORE_ONLY
    extern int diag_on;
    if(diag_on) {
        const char *s=getenv("BOOT_DIAG_BEAM_PROFILE");
        if(s&&!strcmp(s,"1"))return HL_DIAG_PROFILE;
        if(s&&!strcmp(s,"original"))return HL_DIAG_ORIGINAL;
        if(s&&!strcmp(s,"projection-original"))return HL_DIAG_PROJECTION_ORIGINAL;
        if(s&&!strcmp(s,"sky-original"))return HL_DIAG_SKY_ORIGINAL;
    }
#endif
    return 0;
}
int headlights_admit(int enabled, uint64_t frame, uint64_t prepared, int valid,
                     unsigned view, int main_target, int opaque, int material) {
    return enabled && valid && frame == prepared && view == 1 && main_target && opaque && material;
}
int headlights_material(uint64_t h) {
    switch (h) {
    case 0x8abb0769bddd41b4ULL: case 0x629cd2e4c94c6bbcULL: case 0xcc1387a106b0817aULL:
    case 0x92b6eaaea4001456ULL: case 0x6612e0af7dcecd0aULL: case 0x9f1ba5e229fce41fULL: return 1;
    case 0x8cbd8764e8812945ULL: case 0x58c4434a7033b3baULL: case 0xe5af96aee84674f6ULL:
    case 0xd71de6c5aa405eaaULL: case 0xb2a0298b595a8c2cULL: case 0xb0057ade7f4a5b3fULL: return 2;
    case 0xe5f37cd552b4bd5fULL: case 0xd2d9b9d538a06aeeULL: case 0xcb861f5d715664a3ULL:
    case 0x268cb5f65c872238ULL: case 0xccaacc20f85f0ba7ULL: case 0x242b92c6a96de029ULL: return 3;
    case 0x393123da8b3ec17fULL: case 0x2cd941122737ddf5ULL: case 0xe3c84e78b9847542ULL:
    case 0x6f1a7154236357c9ULL: case 0xa8f9086d6be6db85ULL: return 4;
    case 0x89e9a52ccee09bcfULL: return 5;
    case 0x460871e26a412f77ULL: return 6;
    case 0xa8d19febb9579a2bULL: case 0x0919fce65f8531a1ULL: case 0xf77fce200b15449cULL:
    case 0x40064267be4b6733ULL: case 0xd4b6ab8ce477f25aULL: case 0x10b22a6361c33088ULL:
        return 7;
    default: return 0;
    }
}

static void hl_pack_lamp(const HLLamp *l, HLGpuLamp *o, float k) {
    memset(o, 0, sizeof *o);
    if (!l || !l->enabled) return;
    const HLVec3 axes[4] = {l->position,l->right,l->up,l->forward};
    float *dst[4] = {o->position,o->right,o->up,o->forward};
    for (int i=0;i<4;++i) { dst[i][0]=axes[i].x;dst[i][1]=axes[i].y;dst[i][2]=axes[i].z; }
    o->position[3]=1;
    /* 90-degree horizontal, +/-7 degrees vertical for the legacy grid;
     * +/-15 for the shipped cookie's soft near tail. Positive forward,
     * D3D z in [0,1], near .10 m. Same matrix for both passes. */
    double far = k > 0 ? AUTOBEAM_HIGH_RANGE : AUTOBEAM_LOW_RANGE;
    const double tangent=headlights_night_enabled()?tan(15*acos(-1.0)/180):.122784560903;
    o->right[3]=far;
    o->up[3]=tangent;
    o->forward[3]=k;
    const double scale=1/tangent, a=far/(far-.1), b=-.1*a;
    const double p[3]={l->position.x,l->position.y,l->position.z};
    for(int r=0;r<3;++r) {
        o->vp[0][r]=dst[1][r];o->vp[1][r]=dst[2][r]*scale;
        o->vp[2][r]=dst[3][r]*a;o->vp[3][r]=dst[3][r];
        o->vp[0][3]-=p[r]*o->vp[0][r];o->vp[1][3]-=p[r]*o->vp[1][r];
        o->vp[2][3]-=p[r]*o->vp[2][r];o->vp[3][3]-=p[r]*o->vp[3][r];
    }
    o->vp[2][3]+=b;
}
void headlights_pack_lamp(const HLLamp *l, HLGpuLamp *o) {
    hl_pack_lamp(l,o,0);
}

/* Generated from the public profile at shader construction, never duplicated
 * as a second optical table. The nonuniform angular axes require manual
 * bilinear interpolation; hardware texture filtering would change the units. */
static const char hl_math[] = NIGHT_LIMIT_MSL
"struct HLLampGPU { float4 position,right,up,forward; float4 vp[4]; };\n"
"struct HLConstants { HLLampGPU lamps[2]; float4 world[4],normal[3]; float4 fog,local_eye,light,optics; uint4 frame; };\n"
"#ifdef HL_PROFILE\n"
"#define HL_PROBE(name) (probe == HL_PROFILE_##name)\n"
"#else\n"
"#define HL_PROBE(name) false\n"
"#endif\n"
"static bool hl_fast_path(constant HLConstants &k) {\n"
"#if defined(HL_ORIGINAL)\n"
" return false;\n"
"#elif defined(HL_COMPARE)\n"
" return (k.frame.z&HL_FRAME_ORIGINAL)==0;\n"
"#else\n"
" return true;\n"
"#endif\n"
"}\n"
"#define HL_SHADOW_PARAMS depth2d<float> a,depth2d<float> b\n"
"#define HL_SHADOW_BINDINGS depth2d<float> hl_a [[texture(16)]],depth2d<float> hl_b [[texture(17)]]\n"
"#define HL_CALL_ARGS hl_a,hl_b\n"
"static float4 hl_transform(float4 p,constant float4 *m) { return float4(dot(p,m[0]),dot(p,m[1]),dot(p,m[2]),dot(p,m[3])); }\n"
/* Keep large world translations out of the projection's dot products. Both
 * caster and receiver use this exact matrix/helper in lamp-relative metres. */
"static float hl_depth_a(constant HLLampGPU &l) {return 1.0f+.1f/(l.right.w-.1f);}\n"
"static float4 hl_project(float3 p,constant HLLampGPU &l) {float4 q=hl_transform(float4(p-l.position.xyz,0),l.vp);q.z-=.1f*hl_depth_a(l);return q;}\n"
"static float3 hl_linear(float3 a) { return select(pow((a+.055f)/1.055f,float3(2.4f)),a/12.92f,a<=.04045f); }\n"
"static float hl_cookie(float h,float v) {\n"
" if(h<hl_h[0]||h>hl_h[HL_NX-1]||v<hl_v[0]||v>hl_v[HL_NY-1]||v>min(0.0f,-.57f+.2679491924f*max(h,0.0f)))return 0;\n"
" uint x=0,y=0;while(x+2<HL_NX&&h>hl_h[x+1])++x;while(y+2<HL_NY&&v>hl_v[y+1])++y;\n"
" float u=(h-hl_h[x])/(hl_h[x+1]-hl_h[x]),t=(v-hl_v[y])/(hl_v[y+1]-hl_v[y]);\n"
/* Feather inward: no upward light, and the useful central road lobe is
 * unchanged. The lower domain edge otherwise clips nonzero grid values. */
" float edge=smoothstep(0.0f,.2f,min(0.0f,-.57f+.2679491924f*max(h,0.0f))-v)*smoothstep(hl_v[0],hl_v[0]+.5f,v);\n"
" return mix(mix(hl_cd[y*HL_NX+x],hl_cd[y*HL_NX+x+1],u),mix(hl_cd[(y+1)*HL_NX+x],hl_cd[(y+1)*HL_NX+x+1],u),t)*edge;\n"
"}\n"
"static float4 hl_ray_depths(depth2d<float> map,float2 base) {\n"
" constexpr sampler points(coord::pixel,filter::nearest,address::clamp_to_edge);\n"
" return map.gather(points,base+1.f).wzxy;\n"
"}\n"
/* Four point-depth taps with receiver-plane correction. A fixed normalized
 * bias leaks metres at long range and still self-shadows grazing roads. Each
 * tap compares against the receiver plane at THAT texel's centre. A 2e-7
 * depth tolerance covers round-off (3 cm at 120 m, 12.5 cm at 250 m). */
"static bool hl_shadow_coords(float3 p,constant HLLampGPU &l,thread float3 &s,bool fill=false) {\n"
" float4 q=hl_project(p,l);if(q.w<=0)return false;s=q.xyz/q.w;\n"
" s.xy=s.xy*float2(.5f,-.5f)+.5f;\n"
/* Estimate visibility below the map from its bottom row. Widening the
 * projection would coarsen the shadows on the far road. */
"#ifdef HL_NEAR_FILL\n"
" if(fill)s.y=min(s.y,.999999f);\n"
"#endif\n"
" return !(any(s.xy<=0)||any(s.xy>=1)||s.z<0||s.z>1);\n"
"}\n"
"static float hl_filter_visibility(float3 p,float3 gn,constant HLLampGPU &l,depth2d<float> map,float3 s,float tolerance,bool ray_map,uint probe) {\n"
" float2 uv=s.xy;\n"
" if(HL_PROBE(depth))return 1;\n"
" float2 size=float2(map.get_width(),map.get_height()),texel=uv*size-.5f,base=floor(texel),f=fract(texel);float sum=0;\n"
" float numerator=dot(gn,p-l.position.xyz),a=hl_depth_a(l),b=.1f*a;\n"
" if(ray_map) {\n"
"  float tangent=l.up.w>0?l.up.w:.122784560903f;\n"
"  float plane_offset=max(0.f,abs(numerator)-.025f*length(gn));\n"
"  float normal_sign=copysign(1.f,numerator);\n"
/* D3D depth difference divided by b is 1/blocker_z - 1/receiver_z.
 * Project the headlamp's 18 x 11 cm emitting aperture onto the ray map. */
"  float4 depths=hl_ray_depths(map,base);\n"
"  uint nearest=uint(f.x>=.5f)+2u*uint(f.y>=.5f);\n"
"  float blocker=depths[nearest];\n"
"  float2 radius=.5f*float2(.09f,.055f/tangent)*size*max(0.f,(s.z-blocker)/b);\n"
"  float2 spread=floor(clamp(radius,float2(0.f),size*float2(4.f/256.f,4.f/96.f)));\n"
"  f=mix(f,float2(.5f),saturate(spread*.5f));\n"
"  float2 lo=clamp(base-spread,0.f,size-1),hi=clamp(base+1.f+spread,0.f,size-1);\n"
"  if(any(spread>0.f)) {\n"
"   depths=float4(map.read(uint2(lo)),map.read(uint2(hi.x,lo.y)),\n"
"                 map.read(uint2(lo.x,hi.y)),map.read(uint2(hi)));\n"
"  }\n"
"  depths+=tolerance;\n"
"  float right=dot(gn,l.right.xyz),up=dot(gn,l.up.xyz)*tangent;\n"
"  float forward=dot(gn,l.forward.xyz)-right+up;\n"
"  float2 slope=float2(right,-up)*(2.f/size);\n"
/* Compare the biased receiver plane against projected blocker depth in
 * homogeneous form. This avoids a ray-vector reconstruction and division
 * per tap. The near limit is in forward metres as in the raster filter. A
 * gather supplies the blocker and all four taps until the penumbra widens. */
"  float4 xs=float4(lo.x,hi.x,lo.x,hi.x),ys=float4(lo.y,lo.y,hi.y,hi.y);\n"
"  float4 cosine=(forward+slope.x*(xs+.5f)+slope.y*(ys+.5f))*normal_sign;\n"
"  float4 distance=max(.1f*cosine,plane_offset-.012f*cosine);\n"
/* If the receiver bias reaches the emitter, the shifted plane no longer
 * gives a forward intersection. Compare the actual receiver depth, as
 * for a parallel ray. A nearer crest or solid still wins the depth test. */
"  bool4 direct=(abs(cosine)<=1e-12f) | (plane_offset<=0.f);\n"
"  bool4 clear=select(((a-depths)*distance<=b*cosine) & (cosine>0.f),\n"
"                     s.z<=depths,direct);\n"
"  float4 weights=float4(1-f.x,f.x,1-f.x,f.x)*float4(1-f.y,1-f.y,f.y,f.y);\n"
"  return dot(weights,float4(clear));\n"
" }\n"
" for(uint y=0;y<2;++y)for(uint x=0;x<2;++x) {\n"
"  uint2 at=uint2(clamp(base+float2(x,y),float2(0),size-1));float2 t=(float2(at)+.5f)/size;\n"
"  float3 ray=l.forward.xyz+l.right.xyz*(2*t.x-1)+l.up.xyz*((1-2*t.y)*(l.up.w>0?l.up.w:.122784560903f));\n"
"  float denominator=dot(gn,ray);float z=s.z;\n"
"  if(abs(denominator)>1e-12f) {float distance=numerator/denominator;if(distance<=0)continue;z=a-b/distance;}\n"
"  float weight=(x?f.x:1-f.x)*(y?f.y:1-f.y);sum+=weight*float(z<=map.read(at)+tolerance);\n"
" } return sum;\n"
"}\n"
"static float hl_visibility(float3 p,float3 gn,constant HLLampGPU &l,depth2d<float> map,float tolerance=.0000002f,bool ray_map=false,uint probe=0) {\n"
" float3 s;if(!hl_shadow_coords(p,l,s))return 0;\n"
" return hl_filter_visibility(p,gn,l,map,s,tolerance,ray_map,probe);\n"
"}\n"
/* Linear transmission and a half-texel box keep the painted low tail smooth
 * under inverse square. The angular fit is independent of the legacy grid. */
"static float hl_retail_cookie(float h,float v,texture2d<float> cookie) {\n"
" constexpr sampler optical(filter::linear,address::clamp_to_zero);\n"
" float2 uv=float2(.5f+.5f*sin(h*.01745329252f),.24f-v/15.0f);\n"
" float2 t=.5f/float2(cookie.get_width(),cookie.get_height());\n"
" float3 transmission=(hl_linear(cookie.sample(optical,uv+t).rgb)+hl_linear(cookie.sample(optical,uv-t).rgb)+hl_linear(cookie.sample(optical,uv+t*float2(1,-1)).rgb)+hl_linear(cookie.sample(optical,uv+t*float2(-1,1)).rgb))*.25f;\n"
" return dot(transmission,float3(.2126f,.7152f,.0722f))*5000.0f;\n"
"}\n"
/* Use the painted lobe for the hot spot and a smooth, lower-intensity
 * shoulder for the spill. The cookie falls to black at the horizon, which
 * otherwise cuts the beam off on a level road well inside the range fade. */
"static float hl_spread(float h,float v,float pitch,texture2d<float> cookie,float texel,uint probe) {\n"
" constexpr sampler optical(filter::linear,address::clamp_to_zero);\n"
" float y=.24f-(v+pitch)/15.0f;\n"
/* With y offsets in [0,.12], a tap can overlap only when base y lies in
 * [-.12,1] expanded by half a texel at each end for linear filtering.
 * Use a full texel of margin for rounding at the clamp-to-zero border. */
"#ifdef HL_COOKIE_ORIGINAL\n"
" bool sample=true;\n"
"#else\n"
" bool sample=abs(y-.44f)<=.56f+texel;\n"
"#ifdef HL_COOKIE_COMPARE\n"
" sample=(sample||probe==HL_PROFILE_cookie_original)&&probe!=HL_PROFILE_cookie_zero;\n"
"#endif\n"
"#endif\n"
" float spot=0.0f;\n"
" if(HL_PROBE(cookie))spot=1000.0f;\n"
" else if(sample){\n"
"  float2 uv=float2(.5f+.5f*sin(h*.01745329252f),y);\n"
"  float3 light=.4f*hl_linear(cookie.sample(optical,uv).rgb);\n"
"  light+=.2f*hl_linear(cookie.sample(optical,uv+float2(0,.12f)).rgb);\n"
"  light+=.2f*hl_linear(cookie.sample(optical,uv+float2(-.04f,.0667f)).rgb);\n"
"  light+=.2f*hl_linear(cookie.sample(optical,uv+float2(.04f,.0667f)).rgb);\n"
"  spot=dot(light,float3(.2126f,.7152f,.0722f))*4100.0f;\n"
" }\n"
" float side=1-smoothstep(4.0f,44.0f,abs(h));\n"
" float reach=1900.0f*(1-smoothstep(.25f,5.0f,abs(v+.5f)));\n"
" float foreground=50.0f*(1-smoothstep(2.0f,5.0f,abs(v+6.0f)));\n"
" float spill=HL_PROBE(spill)?0:side*(reach+foreground);\n"
" float beam=(spot+spill)*(1-smoothstep(36.0f,44.0f,abs(h)));\n"
/* Feather above the 1% aim with the reference 15 degree right kick.
 * The first .21 degrees keep a .65 m lamp at full output through 100 m.
 * Leave diffuse stray light above the edge, bounded by B50L. */
" float edge=min(0.0f,-.57f+.267949f*max(h,0.0f));\n"
" return mix(beam,min(.18f*beam,350.0f),smoothstep(.21f,.95f,v-edge));\n"
"}\n"
"static float hl_range_fade(float r,bool soft) {\n"
" return soft?1-smoothstep(85.0f,120.0f,r):(r<=100?1:max(0.0f,(120-r)/20));\n"
"}\n"
"static float hl_high_axis(float x,constant float *axis,constant float *gain,uint n) {\n"
" x=abs(x);if(x>=axis[n-1])return 0;uint i=0;while(i+2<n&&x>axis[i+1])++i;\n"
" return mix(gain[i],gain[i+1],(x-axis[i])/(axis[i+1]-axis[i]));\n"
"}\n"
"static float hl_high_extra(float h,float v,float r,float low,float peak,constant HLLampGPU &l) {\n"
" float high=peak*hl_high_axis(h,hl_high_h,hl_high_h_gain,HL_HIGH_NX)*hl_high_axis(v,hl_high_v,hl_high_v_gain,HL_HIGH_NY);\n"
" return l.forward.w*max(high-low,0.0f)*(1-smoothstep(l.right.w*.85f,l.right.w,r));\n"
"}\n"
/* Keep the retail projection arithmetic isolated from the night optics. */
"static float hl_lux_legacy(float3 p,float3 n,float3 gn,constant HLLampGPU &l,depth2d<float> map,uint probe) {\n"
" if(l.position.w==0)return 0;float3 d=p-l.position.xyz;float r=length(d);if(r<.1f||r>=l.right.w)return 0;d/=r;\n"
" float x=dot(d,l.right.xyz),y=dot(d,l.up.xyz),z=dot(d,l.forward.xyz);if(z<=0)return 0;\n"
" float h=atan2(x,z)*57.2957795131f,v=atan2(y,length(float2(x,z)))*57.2957795131f;\n"
" float low=HL_PROBE(cookie)?1000.f:hl_cookie(h,v);\n"
" if(l.forward.w>0){float i=low*hl_range_fade(r,false)+hl_high_extra(h,v,r,low,HL_HIGH_LEGACY_CD,l);\n"
"  return i*max(-dot(n,d),0.0f)/(r*r)*hl_visibility(p,gn,l,map,.0000002f,false,probe)*l.position.w;}\n"
" float fade=r<=100?1:(120-r)/20;return low*max(-dot(n,d),0.0f)*fade/(r*r)*hl_visibility(p,gn,l,map,.0000002f,false,probe)*l.position.w;\n"
"}\n"
"static float3 hl_light_legacy(float3 p,float3 n,float3 albedo,float3 fog,constant HLConstants &k,depth2d<float> a,depth2d<float> b) {\n"
" if(k.frame.z==0||k.frame.x!=k.frame.y)return float3(0);\n"
" uint probe=(k.frame.z&(HL_FRAME_ORIGINAL-1u))>>1;\n"
" if(any((as_type<uint3>(p)&0x7f800000u)==0x7f800000u)||any((as_type<uint3>(n)&0x7f800000u)==0x7f800000u)||abs(dot(n,n)-1.0f)>.01f)return float3(0);\n"
" float3 gn=cross(dfdx(p),dfdy(p));\n"
" float e=hl_lux_legacy(p,n,gn,k.lamps[0],a,probe)+hl_lux_legacy(p,n,gn,k.lamps[1],b,probe);return hl_linear(saturate(albedo))*e*(1.0f/" NIGHT_STRING(NIGHT_LIGHT_DIFFUSE) ")*fog;\n"
"}\n"
"static float hl_paint_weight(float3 diffuse,constant HLConstants &k) {\n"
" return k.optics.w>0?saturate(dot(diffuse,float3(.2126f,.7152f,.0722f))):1.0f;\n"
"}\n"
"static float hl_lux(float3 p,float3 n,float3 gn,constant HLLampGPU &l,depth2d<float> map,texture2d<float> cookie,float texel,float floor,float pitch,bool soft,bool ray,uint probe,bool fast_path,bool realistic,bool fill) {\n"
" if(l.position.w==0)return 0;float3 d=p-l.position.xyz;float r=length(d);if(r<.1f||r>=l.right.w)return 0;d/=r;\n"
" float x=dot(d,l.right.xyz),y=dot(d,l.up.xyz),z=dot(d,l.forward.xyz);if(z<=0)return 0;\n"
" float cosine=HL_PROBE(normal)?.07f:max(-dot(n,d),floor);\n"
/* Approximate the extra return toward a driver near the lamp axis.
 * At grazing incidence add up to half the incident term, never light
 * a back face. Keep the asphalt shadow bias independent of reach. */
" if(realistic&&floor>0&&!HL_PROBE(normal)){\n"
"  float incidence=max(-dot(n,d),0.0f);\n"
"  cosine=incidence*(1+.5f*(floor/.07f)*(1-smoothstep(0.0f,.07f,incidence)));\n"
" }\n"
" float3 s;\n"
" if((fast_path||fill)&&(cosine<=0||!hl_shadow_coords(p,l,s,fill&&r<8.0f)))return 0;\n"
" float h=atan2(x,z)*57.2957795131f,v=atan2(y,length(float2(x,z)))*57.2957795131f;\n"
" float intensity=soft?hl_spread(h,v,pitch,cookie,texel,probe):(HL_PROBE(cookie)?1000.0f:hl_retail_cookie(h,v+pitch,cookie));\n"
" float projected=intensity*cosine*hl_range_fade(r,soft);\n"
" if(l.forward.w>0)projected+=cosine*hl_high_extra(h,v,r,intensity,HL_HIGH_NIGHT_CD,l);\n"
/* Continue the dipped lobe below five degrees. At depression v a
 * level .65 m lamp is t metres from the road along the ray. Convert
 * the estimated horizontal lux there to cd with t^2/sin(-v), then
 * use the usual incidence, inverse square law, visibility and knee. */
"#ifdef HL_NEAR_FILL\n"
" if(fill&&r<8.0f&&y<-.086f){\n"
"  float t=.65f/-y;\n"
"  float lux=.345f+.77f*smoothstep(2.0f,6.7f,t);\n"
"  float side=(1-smoothstep(4.0f,44.0f,abs(h)))*(1-smoothstep(36.0f,44.0f,abs(h)));\n"
"  float cd=lux*t*t/-y*side*(1-smoothstep(6.15f,7.5f,t));\n"
"  cd*=smoothstep(1.0f,2.0f,r)*(1-smoothstep(7.0f,8.0f,r));\n"
"  projected=max(projected,cd*cosine);\n"
" }\n"
"#endif\n"
" if(projected<=0)return 0;\n"
/* A slightly larger tolerance on grazing asphalt covers plane error at
 * triangle joins (under 2 mm at 15 m). Other receivers keep the tight bias. */
" float tolerance=soft&&floor>.05f&&r<=120?.0000008f:.0000002f;\n"
" float visibility=(fast_path||fill)?hl_filter_visibility(p,gn,l,map,s,tolerance,ray,probe):hl_visibility(p,gn,l,map,tolerance,ray,probe);\n"
" return projected/(r*r)*visibility*l.position.w;\n"
"}\n"
"static float3 hl_light(float3 p,float3 n,float3 albedo,float3 fog,constant HLConstants &k,HL_SHADOW_PARAMS,texture2d<float> cookie,float road=0,bool car=false) {\n"
" if(k.light.x<=0)return hl_light_legacy(p,n,albedo,fog,k,a,b);\n"
" if(k.frame.z==0||k.frame.x!=k.frame.y)return float3(0);\n"
" uint probe=(k.frame.z&(HL_FRAME_ORIGINAL-1u))>>1;\n"
" if(any((as_type<uint3>(p)&0x7f800000u)==0x7f800000u)||any((as_type<uint3>(n)&0x7f800000u)==0x7f800000u)||abs(dot(n,n)-1.0f)>.01f)return float3(0);\n"
" float3 gn=cross(dfdx(p),dfdy(p));\n"
" bool soft=k.optics.w>0;\n"
" float ground=car?0.0f:(soft?road*smoothstep(.55f,.85f,abs(n.z)):road);\n"
" bool ray=k.frame.w!=0;\n"
" bool fast_path=hl_fast_path(k);\n"
" float e=hl_lux(p,n,gn,k.lamps[0],a,cookie,k.light.x,ground*.07f,k.optics.x,soft,ray,probe,fast_path,k.optics.y<0,k.optics.w==.5f)+hl_lux(p,n,gn,k.lamps[1],b,cookie,k.light.x,ground*.07f,k.optics.x,soft,ray,probe,fast_path,k.optics.y<0,k.optics.w==.5f);\n"
" if(fast_path&&e==0)return float3(0);\n"
" if(!HL_PROBE(shoulder)){float lux=e/k.light.y;e=k.light.y*night_lamp_shoulder(lux,k.light.z);}\n"
" float3 code=saturate(albedo),reflectance=hl_linear(code);\n"
" float y=max(dot(reflectance,float3(.2126f,.7152f,.0722f)),1e-6f);\n"
" if(HL_PROBE(reflectance))reflectance=float3(.039f);\n"
" else if(soft&&k.optics.w>1.5f){\n"
/* Held comparison: the earlier night curve. It decodes the texture, flattens
 * its luminance to the 0.12 power and keeps the decoded colour ratios. */
"  float asphalt=.039f*pow(y/.039f,.12f);\n"
"  float wall=.048f*(1-exp(-.8f*sqrt(y/.18f)));\n"
"  reflectance*=mix(wall,asphalt,ground)/y;\n"
" } else if(soft){\n"
/* The scene target stores display code and every retail light term is
 * texture code times light. Decoded reflectance written to that target
 * raises texture contrast and saturation by the display exponent, so the
 * surface factor is the code value: the road scales it by optics.z, other
 * receivers keep their luminance shoulder and take only the colour. */
"  float yc=max(dot(code,float3(.2126f,.7152f,.0722f)),1e-4f);\n"
"  float wall=.048f*(1-exp(-.8f*sqrt(y/.18f)));\n"
"  reflectance=code*mix(wall/yc,k.optics.z,ground);\n"
" } else if(road&&k.optics.y>0)reflectance*=pow(k.optics.z/y,k.optics.y);\n"
" return reflectance*e*(1.0f/" NIGHT_STRING(NIGHT_LIGHT_DIFFUSE) ")*fog;\n"
"}\n"
/* Blend the retail road highlight back toward a shoulder as the projected
 * diffuse light takes over. Dark asphalt still carries its fine variation. */
"static float3 hl_road_colour(float3 base,float3 added,float3 n,constant HLConstants &k){\n"
" uint probe=(k.frame.z&(HL_FRAME_ORIGINAL-1u))>>1;\n"
" if(k.optics.w<=0||HL_PROBE(shoulder))return base+added;\n"
" constexpr float3 luma=float3(.2126f,.7152f,.0722f);\n"
" constexpr float shoulder_start=.025f;\n"
" float y=dot(base,luma),light=dot(added,luma);\n"
" if(hl_fast_path(k)&&light<=shoulder_start)return base+added;\n"
" float influence=smoothstep(shoulder_start,.16f,light)*smoothstep(.55f,.85f,abs(n.z));\n"
" float knee=.025f+.035f*(1-exp(-max(0.0f,y-.025f)/.035f));\n"
" return base*mix(1.0f,min(1.0f,knee/max(y,1e-6f)),influence)+added;\n"
"}\n"
"static float3 hl_normalmap(float3 p,float3 n,float2 uv,float3 tex) {\n"
" float3 a=dfdx(p),b=dfdy(p);float2 u=dfdx(uv),v=dfdy(uv);\n"
" float3 t=a*v.y-b*u.y,bt=b*u.x-a*v.x;t*=u.x*v.y-v.x*u.y<0?-1:1;t-=n*dot(n,t);\n"
" if(length(t)<1e-8f)return n;t=normalize(t);float3 bn=cross(n,t);bn*=dot(bn,bt)<0?-1:1;\n"
" return normalize(t*tex.x+bn*tex.y+n*tex.z);\n"
"}\n";
static int hl_near_fill(void) {
    static int enabled=-1;
    if(enabled<0){
        const char *s=getenv("NFS_BEAM_NEAR");
        enabled=s&&(!strcmp(s,"1")||!strcasecmp(s,"on"));
    }
    return enabled;
}

const char *headlights_msl(void) {
    /* Only shader construction calls this, serialized by render.m. */
    static char *source;
    if(source)return source;
    char grid[8192];size_t at=0;
    const HLProfile *p=&hl_low_beam;
    at+=snprintf(grid+at,sizeof grid-at,"#define HL_FRAME_ORIGINAL %uu\n#define HL_NX %zuu\n#define HL_NY %zuu\nconstant float hl_h[]={",
                (unsigned)HL_FRAME_ORIGINAL,p->horizontal_count,p->vertical_count);
    for(size_t i=0;i<p->horizontal_count;++i)at+=snprintf(grid+at,sizeof grid-at,"%s%.9ff",i?",":"",p->horizontal_deg[i]);
    at+=snprintf(grid+at,sizeof grid-at,"};\nconstant float hl_v[]={");
    for(size_t i=0;i<p->vertical_count;++i)at+=snprintf(grid+at,sizeof grid-at,"%s%.9ff",i?",":"",p->vertical_deg[i]);
    at+=snprintf(grid+at,sizeof grid-at,"};\nconstant float hl_cd[]={");
    for(size_t i=0;i<p->horizontal_count*p->vertical_count;++i)at+=snprintf(grid+at,sizeof grid-at,"%s%.3ff",i?",":"",p->candela[i]);
    at+=snprintf(grid+at,sizeof grid-at,"};\n#define HL_HIGH_LEGACY_CD %d.0f\n#define HL_HIGH_NIGHT_CD %d.0f\n",
                 HL_HIGH_LEGACY_CD,HL_HIGH_NIGHT_CD);
    const HLHighAxis *axes[]={&hl_high_horizontal,&hl_high_vertical};
    for(int a=0;a<2;++a) {
        const HLHighAxis *axis=axes[a];
        char name=a?'v':'h';
        at+=snprintf(grid+at,sizeof grid-at,"#define HL_HIGH_N%c %zuu\nconstant float hl_high_%c[]={",
                     a?'Y':'X',axis->count,name);
        for(size_t i=0;i<axis->count;++i)
            at+=snprintf(grid+at,sizeof grid-at,"%s%.3ff",i?",":"",axis->degrees[i]);
        at+=snprintf(grid+at,sizeof grid-at,"};\nconstant float hl_high_%c_gain[]={",name);
        for(size_t i=0;i<axis->count;++i)
            at+=snprintf(grid+at,sizeof grid-at,"%s%.3ff",i?",":"",axis->gain[i]);
        at+=snprintf(grid+at,sizeof grid-at,"};\n");
    }
    int mode=hl_diagnostic_mode();
    int cookie_original=mode==HL_DIAG_PROFILE||mode==HL_DIAG_ORIGINAL;
    int cookie_compare=0,held_terms=0,fill=hl_near_fill();
    const char *path=mode==HL_DIAG_PROFILE||mode==HL_DIAG_ORIGINAL?"#define HL_ORIGINAL\n":"";
#ifndef HEADLIGHTS_CORE_ONLY
    extern int diag_on;int postfx_look_listed(const char *);
    if(!*path&&diag_on&&postfx_look_listed("beamorig"))path="#define HL_COMPARE\n";
    if(diag_on) {
        const char *option=getenv("BOOT_DIAG_BEAM_PROFILE");
        cookie_original|=option&&!strcmp(option,"cookie-original");
        fill|=postfx_look_listed("beamnear");
        held_terms=postfx_look_listed("beamdepth")||postfx_look_listed("beamnormal")||postfx_look_listed("beamspill");
        cookie_compare=postfx_look_listed("cookieorig")||postfx_look_listed("cookiezero");
    }
#endif
#define HL_ARM_MSL(name) "HL_PROFILE_" #name ","
    const char *arms=mode==HL_DIAG_PROFILE||held_terms||cookie_compare?"enum {" HL_PROFILE_ARMS(HL_ARM_MSL) "};\n":"";
#undef HL_ARM_MSL
    const char *profile=mode==HL_DIAG_PROFILE||held_terms?"#define HL_PROFILE\n":"";
    const char *cookie_path=cookie_original?
        "#define HL_COOKIE_ORIGINAL\n":cookie_compare?"#define HL_COOKIE_COMPARE\n":"";
    if(asprintf(&source,"#include <metal_stdlib>\nusing namespace metal;\n%s%s%s%s%s%s%s",fill?"#define HL_NEAR_FILL\n":"",
                profile,arms,path,cookie_path,grid,hl_math)<0)return NULL;
    return source;
}
static int hl_edit(char **s,const char *from,const char *to) {
    char *p=strstr(*s,from);if(!p||strstr(p+strlen(from),from))return 0;
    char *t=NULL;if(asprintf(&t,"%.*s%s%s",(int)(p-*s),*s,to,p+strlen(from))<0)return 0;
    free(*s);*s=t;return 1;
}
static int hl_param(char **s,const char *entry,const char *param) {
    char *p=strstr(*s,entry);if(!p)return 0;
    char *end=strstr(p,") {\n");if(!end)return 0;
    char *t=NULL;if(asprintf(&t,"%.*s,%s%s",(int)(end-*s),*s,param,end)<0)return 0;
    free(*s);*s=t;return 1;
}
static const char hl_varyings[] =
"    float3 hl_world [[user(hl_world)]];\n"
"    float3 hl_normal [[user(hl_normal)]];\n"
"    float3 hl_fog [[user(hl_fog)]];\n"
"    float2 hl_uv [[user(hl_uv)]];\n";

/* Replacement world surfaces retain their own texture, alpha/discard and fog
 * contracts. Only the additive local light is shared with translated draws. */
char *headlights_surface_shader(const char *source,int stage,const char *family) {
    char *s=NULL,*anchor=NULL,*fields=NULL,*code=NULL;
    if(asprintf(&s,"%s\n%s",headlights_msl(),source)<0)return NULL;
    asprintf(&anchor,"struct %sOut {",family);
    asprintf(&fields,"%s\n%s",anchor,hl_varyings);
    int ok=hl_edit(&s,anchor,fields);free(anchor);free(fields);
    if(stage==SM_VERTEX) {
        char entry[80];snprintf(entry,sizeof entry,"vertex %sOut sm_main(",family);
        ok=ok&&hl_param(&s,entry,"constant HLConstants &hl [[buffer(23)]]");
        const char *normal=!strcmp(family,"Trees")?"float3(0,0,1)":"iNormal0.xyz";
        asprintf(&code,
            "float4 hl_p=hl_transform(float4(iPosition0.xyz,1),hl.world);\n"
            "o.hl_world=hl_p.xyz/hl_p.w;\n"
            "float3 hl_n=%s;\n"
            "o.hl_normal=normalize(float3(dot(hl_n,hl.normal[0].xyz),dot(hl_n,hl.normal[1].xyz),dot(hl_n,hl.normal[2].xyz)));\n"
            "o.hl_fog=exp(-hl.fog.xyz*clamp(length(iPosition0.xyz-hl.local_eye.xyz)*hl.fog.w,0.0f,2500.0f));\n"
            "o.hl_uv=iTexCoord0.xy;\nreturn o;\n",normal);
        ok=ok&&hl_edit(&s,"return o;\n",code);
    } else {
        char resources[384];snprintf(resources,sizeof resources,
            "constant HLConstants &hl [[buffer(%d)]], HL_SHADOW_BINDINGS, texture2d<float> hl_c [[texture(%d)]]",
            HL_PS_BUFFER,HL_COOKIE_SLOT);
        ok=ok&&hl_param(&s,"fragment float4 sm_main(",resources);
        int grass=!strcmp(family,"Grass"),tree=!strcmp(family,"Trees");
        if(grass)ok=ok&&hl_edit(&s,"g.k[63].y != 0 && g.k[63].x > 0",
            "((g.k[63].y != 0 && g.k[63].x > 0) || hl.light.w > 0)");
        const char *texture=grass?"td.sample(diffuse_s,i.hl_uv).rgb":"tex0.sample(smp0,i.hl_uv).rgb";
        const char *normal=tree?"normalize(cross(dfdx(i.hl_world),dfdy(i.hl_world)))":"normalize(i.hl_normal)";
        asprintf(&code,
            "float3 hl_n=%s;\n"
            "%s\n"
            "if(hl.light.x>0%s)oC0.rgb+=hl_light(i.hl_world,hl_n,%s,i.hl_fog,hl,HL_CALL_ARGS,hl_c,%d);\n"
            "return oC0;\n",normal,
            tree?"if(dot(hl_n,hl.lamps[0].position.xyz-i.hl_world)<0)hl_n=-hl_n;":"",
            grass?"&&g.k[63].x==0&&hl.light.w==0":"",texture,grass);
        ok=ok&&hl_edit(&s,"return oC0;\n",code);
    }
    free(code);if(!ok){free(s);return NULL;}return s;
}

char *headlights_shader(const char *source,const SmResult *r,int caster,int material) {
    if(!source||!r)return NULL;
    char *s=NULL;
    if(asprintf(&s,"%s\n%s",headlights_msl(),source)<0)return NULL;
    int ok=1;
    if(r->shader_type==SM_VERTEX) {
        if(!strstr(s,"struct SmVSStageOut")) {free(s);return NULL;}
        ok=hl_param(&s,"vertex SmVSStageOut sm_main(","constant HLConstants &hl [[buffer(23)]]");
        char *fields=NULL;asprintf(&fields,"struct SmVSStageOut {\n%s",hl_varyings);
        ok=ok&&hl_edit(&s,"struct SmVSStageOut {\n",fields);free(fields);
        int position=-1,normal=-1,uv=-1;
        for(int i=0;i<r->n_inputs;++i) { const SmInput *a=&r->inputs[i];
            if(a->usage==SM_USAGE_POSITION&&!a->usage_index)position=a->reg;
            if(a->usage==SM_USAGE_NORMAL&&!a->usage_index)normal=a->reg;
            if(a->usage==SM_USAGE_TEXCOORD&&!a->usage_index)uv=a->reg;
        }
        if(position<0||(normal<0&&material<6)||uv<0)ok=0;
        if(normal<0)normal=position;
        char *body=NULL;
        asprintf(&body,
            "    float4 hl_p=hl_transform(float4(si.v[%d].xyz,1),hl.world);\n"
            "    r.hl_world=hl_p.xyz/hl_p.w;\n"
            "    r.hl_normal=normalize(float3(dot(si.v[%d].xyz,hl.normal[0].xyz),dot(si.v[%d].xyz,hl.normal[1].xyz),dot(si.v[%d].xyz,hl.normal[2].xyz)));\n"
            "    r.hl_fog=exp(-hl.fog.xyz*clamp(length(si.v[%d].xyz-hl.local_eye.xyz)*hl.fog.w,0.0f,2500.0f));\n"
            "    r.hl_uv=so.tex[0].xy;\n%s    return r;\n",
            position,normal,normal,normal,position,
            caster?"    r.pos=hl_project(r.hl_world,hl.lamps[hl.frame.w]);\n":"");
        /* Cars use the diffuse UV in oT1; all world families use oT0. */
        if(material==4||material==5) {char *t=strstr(body,"r.hl_uv=so.tex[0]");if(t)t[strlen("r.hl_uv=so.tex[")]='1';}
        ok=ok&&hl_edit(&s,"    return r;\n",body);free(body);
    } else if(r->shader_type==SM_PIXEL&&!caster) {
        int custom=strstr(s,"fragment Out sm_main(")!=NULL;
        const char *entry=custom?"fragment Out sm_main(":"fragment SmPSStageOut sm_main(";
        const char *structure=custom?"struct In {":"struct SmPSStageIn {";
        char *fields=NULL;asprintf(&fields,"%s\n%s",structure,hl_varyings);
        ok=hl_edit(&s,structure,fields);free(fields);
        char resources[384];
        snprintf(resources,sizeof resources,
            "constant HLConstants &hl [[buffer(%d)]], HL_SHADOW_BINDINGS, texture2d<float> hl_c [[texture(%d)]]",
            HL_PS_BUFFER,HL_COOKIE_SLOT);
        ok=ok&&hl_param(&s,entry,resources);
        char diffuse[128],normal[256];
        snprintf(diffuse,sizeof diffuse,"tex%d.sample(smp%d,pi.hl_uv).rgb",material==5&&!custom?1:0,material==5&&!custom?1:0);
        strcpy(normal,material==6?"normalize(cross(dfdx(pi.hl_world),dfdy(pi.hl_world)))":"normalize(pi.hl_normal)");
        if(material==2||material==3)snprintf(normal,sizeof normal,"hl.light.x>0?normalize(pi.hl_normal):hl_normalmap(pi.hl_world,normalize(pi.hl_normal),pi.hl_uv,tex1.sample(smp1,pi.hl_uv).xyz*2.0f-1.0f)");
        if(custom&&material==4&&!strstr(source,"RW_CHROME"))snprintf(normal,sizeof normal,"m.k[3].w>.5f?hl_normalmap(pi.hl_world,normalize(pi.hl_normal),pi.hl_uv,(nmap.sample(smp0,pi.hl_uv).xyz*2.0f-1.0f)*float3(1.0f,m.k[7].y,1.0f)):normalize(pi.hl_normal)");
        char *term=NULL;asprintf(&term,"hl_light(pi.hl_world,(%s),%s,pi.hl_fog,hl,HL_CALL_ARGS,hl_c,%d,%s)%s",normal,diffuse,material==2||material==3,
            material==4||material==5?"true":"false",material==5&&!custom?" * hl_paint_weight(si.col[0].rgb,hl)":"");
        if((material==4||material==5)&&strstr(source,"float3 carBeam = float3(0);")) {
            // In pool mode feed incident beam lux to paint before either diffuse limit.
            const char *k=custom?"m":"mk";
            char *capture=NULL;
            asprintf(&capture,
                "bool sumPaint = %s.k[14].w > 0.f && %s.k[13].z > 0.f && hl.light.x > 0.f;\n"
                "    float3 paintBeam = hl_light(pi.hl_world,(%s),%s,pi.hl_fog,hl,HL_CALL_ARGS,hl_c,0,true,sumPaint);\n"
                "    float3 carBeam = sumPaint ? paintBeam : float3(0);",k,k,normal,diffuse);
            ok=ok&&hl_edit(&s,"bool car=false) {","bool car=false,bool incident=false) {")&&
                hl_edit(&s," if(!HL_PROBE(shoulder)){float lux=e/k.light.y;",
                    " if(incident)return fog*(e/k.light.y);\n if(!HL_PROBE(shoulder)){float lux=e/k.light.y;")&&
                hl_edit(&s,"float3 carBeam = float3(0);",capture);
            free(capture);free(term);
            asprintf(&term,"(sumPaint ? float3(0) : paintBeam)%s",custom?"":" * hl_paint_weight(si.col[0].rgb,hl)");
        }
        char *code=NULL;
        if(custom) {
            /* Car paint has a local shoulder; add before it. */
            const char *anchor=strstr(source,"RW_CHROME")?
                "    if (m.k[1].w>0.5f) {":
                "    if (m.k[1].w > 0.5f) {                       // NFS_HIGHLIGHTS=rolloff";
            /* Carry the active paint diffuse weight out of the normal-map
             * branch. Its luminance shades the beam without tinting it with
             * the sky or adding the specular and environment terms again. */
            if(!strstr(source,"RW_CHROME")) {
                ok=ok&&hl_edit(&s,"    Out o;\n","    Out o;\n    float3 hl_diffuse=v0.rgb;\n");
                ok=ok&&hl_edit(&s,"        o.c0 = float4((D * dif * tex.rgb",
                    "        hl_diffuse=D*dif;\n        o.c0 = float4((D * dif * tex.rgb");
                asprintf(&code,"    o.c0.rgb += %s * hl_paint_weight(hl_diffuse*shade,hl);\n%s",term,anchor);
            } else asprintf(&code,"    o.c0.rgb += %s;\n%s",term,anchor);
            ok=ok&&hl_edit(&s,anchor,code);
        } else if(material==5&&strstr(s,"NFS_CAR_LIGHT=hdr")) {
            /* The t0 shoulder lives in sm_body. Pass its extra light explicitly. */
            ok=ok&&hl_param(&s,"static void sm_body(","float3 hl_add");
            char *call=strstr(s,"    sm_body(si, so, c, ci, cb, aux");
            char *end=call?strstr(call,");\n"):NULL;
            if(!end)ok=0;
            else {char *t=NULL;asprintf(&t,"%.*s,%s%s",(int)(end-s),s,term,end);free(s);s=t;}
            ok=ok&&hl_edit(&s,"    so.oc[0] = r0;\n","    r0.rgb += hl_add;\n    so.oc[0] = r0;\n");
        } else if(material==2||material==3) {
            asprintf(&code,"    so.oc[0].rgb = hl_road_colour(so.oc[0].rgb,%s,normalize(pi.hl_normal),hl);\n    SmPSStageOut r;\n",term);
            ok=ok&&hl_edit(&s,"    SmPSStageOut r;\n",code);
        } else {
            asprintf(&code,"    so.oc[0].rgb += %s;\n    SmPSStageOut r;\n",term);
            ok=ok&&hl_edit(&s,"    SmPSStageOut r;\n",code);
        }
        free(code);free(term);
    }
    if(!ok){free(s);return NULL;}return s;
}

int headlights_night_enabled(void) {
#ifndef HEADLIGHTS_CORE_ONLY
    extern int diag_on;int postfx_look_variant(const char *),postfx_look_listed(const char *);
    if(diag_on&&postfx_look_variant("beamold"))return 0;
    if(diag_on&&(postfx_look_variant("beamnew")||postfx_look_listed("beamnew")))return 1;
#endif
    static int cached=-1;
    int value=__atomic_load_n(&cached,__ATOMIC_ACQUIRE);
    if(value<0){const char *s=getenv("NFS_NIGHT_BEAM");value=!s||(strcmp(s,"0")&&strcasecmp(s,"off"));__atomic_store_n(&cached,value,__ATOMIC_RELEASE);}
    return value;
}
static int option=-1;
int headlights_enabled(void) {
#ifndef HEADLIGHTS_CORE_ONLY
    extern int diag_on;int postfx_look_variant(const char *),postfx_look_listed(const char *);
    /* Each held variant is one pass, too short for first-use shader compiles
     * and lamp maps: a list naming `headlighton` runs the feature all along. */
    if(diag_on&&(postfx_look_variant("beamnone")||postfx_look_variant("beamproxy")||
                 postfx_look_variant("headlightoff")||postfx_look_variant("nightold")||
                 postfx_look_variant("rtlampnocar")||postfx_look_variant("rtlampnowall")))return 0;
    if(diag_on&&(postfx_look_variant("headlighton")||postfx_look_listed("headlighton")))return 1;
#endif
    int value=__atomic_load_n(&option,__ATOMIC_ACQUIRE);
    if(value<0){const char *s=getenv("NFS_HEADLIGHT_PROJECTION");value=!(s&&(!strcmp(s,"0")||!strcasecmp(s,"off")));__atomic_store_n(&option,value,__ATOMIC_RELEASE);}
    return value;
}
#ifndef HEADLIGHTS_CORE_ONLY
#include "render_internal.h"

static HLConstants prepared;
static uint64_t prepared_frame;
static uint32_t prepared_view;
static int prepared_before_sky;
static int valid,casting,cast_index,cast_failed,clear_map,ray_receiver;
static int profile_arm,original_path,original_projection;
static uint32_t receiver_mesh;
static uint64_t culled_trees,culled_world;
static uint64_t cast_requested,cast_emitted;
static int receiver_family;
typedef struct { id<MTLTexture> depth[2], colour; } HLRasterMaps;
static HLRasterMaps raster_maps, half_maps, *active_maps=&raster_maps;
static id<MTLTexture> cookie;
static double view_inverse[4][4],view_origin[3];
static int clip_xyw[3]={0,1,3};
static uint32_t storage;
enum { low_rows=5000, high_rows=24000, scratch_bytes=1024*1024 };
static unsigned storage_rows;

const HLGpuLamp *headlights_ray_lamps(void) {
    return valid && ray_receiver && !casting && prepared_frame == frame_serial ? prepared.lamps : NULL;
}

const char *headlights_profile_arm(uint64_t serial) {
    if(!valid||prepared_frame!=serial)return NULL;
#define HL_ARM_NAME(name) #name,
    static const char *const names[]={HL_PROFILE_ARMS(HL_ARM_NAME)};
#undef HL_ARM_NAME
    return names[profile_arm];
}

static int hl_reserve(unsigned rows) {
    if(storage_rows>=rows)return 1;
    /* Each cull record is 12 bytes and can own one 64-byte matrix.
     * eFrameMallocMatrix requires one spare matrix at the arena end. */
    uint32_t next=gmalloc_try(rows*12+(rows+1)*64+scratch_bytes);
    if(!next)return 0;
    gfree(storage);
    storage=next;storage_rows=rows;
    ++counters.allocations;
    return 1;
}

static uint32_t hl_scratch(void) {
    return storage+storage_rows*12+(storage_rows+1)*64;
}
int headlights_casting(void) { return casting; }
void headlights_missed(void) { if(casting)cast_failed=1; }
id<MTLTexture> headlights_colour(void) {return active_maps->colour;}
id<MTLTexture> headlights_depth(void) {return active_maps->depth[cast_index];}
id<MTLRenderCommandEncoder> headlights_encoder(id<MTLCommandBuffer> command) {
    MTLRenderPassDescriptor *p=[MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture=headlights_colour();
    p.colorAttachments[0].loadAction=MTLLoadActionDontCare;p.colorAttachments[0].storeAction=MTLStoreActionDontCare;
    p.depthAttachment.texture=headlights_depth();
    p.depthAttachment.loadAction=clear_map?MTLLoadActionClear:MTLLoadActionLoad;
    p.depthAttachment.clearDepth=1;p.depthAttachment.storeAction=MTLStoreActionStore;
    clear_map=0;++counters.passes;
    if(gpt_on)gpt_render(p,"raster beam depth %s",cast_index ? "right" : "left");
    id<MTLRenderCommandEncoder> e=[command renderCommandEncoderWithDescriptor:p];
    if(gpt_on)gpt_name(e);
    return e;
}
void headlights_bind(id<MTLRenderCommandEncoder> e,const HLConstants *k,int receiver) {
    [e setVertexBytes:k length:sizeof *k atIndex:HL_VS_BUFFER];
    if(receiver) {
        [e setFragmentBytes:k length:sizeof *k atIndex:HL_PS_BUFFER];
        [e setFragmentTexture:ray_receiver ? rt_shadow_beam_map(0) : active_maps->depth[0] atIndex:HL_SHADOW_SLOT];
        [e setFragmentTexture:ray_receiver ? rt_shadow_beam_map(1) : active_maps->depth[1] atIndex:HL_SHADOW_SLOT+1];
        [e setFragmentTexture:cookie?:headlights_colour() atIndex:HL_COOKIE_SLOT];
    }
}
void headlights_drawn(int receiver) {
    if(receiver){++counters.receiver_draws;
        if(receiver_family==1)++counters.grass_draws;
        if(receiver_family==2)++counters.tree_draws;
        if(receiver_family==3)++counters.glass_draws;
    }else {++counters.caster_draws;++cast_emitted;}
}
static int hl_inverse(const double m[4][4],double out[4][4]) {
    double a[4][8];for(int i=0;i<4;++i)for(int j=0;j<8;++j)a[i][j]=j<4?m[i][j]:j-4==i;
    for(int i=0;i<4;++i) {
        int p=i;for(int j=i+1;j<4;++j)if(fabs(a[j][i])>fabs(a[p][i]))p=j;
        if(!isfinite(a[p][i])||fabs(a[p][i])<1e-12)return 0;
        for(int j=0;j<8;++j){double t=a[i][j];a[i][j]=a[p][j];a[p][j]=t;}
        double scale=a[i][i];for(int j=0;j<8;++j)a[i][j]/=scale;
        for(int k=0;k<4;++k)if(k!=i){double t=a[k][i];for(int j=0;j<8;++j)a[k][j]-=t*a[i][j];}
    }
    for(int i=0;i<4;++i)for(int j=0;j<4;++j){out[i][j]=a[i][j+4];if(!isfinite(out[i][j]))return 0;}
    return 1;
}
/* Clip x, y and w fix a point. Depth (z) differs from w by about the near distance, so an inverse that uses it turns the
 * rounding of a float WorldViewProj at kilometre coordinates into 0.2-2 m of placement error, new every frame: signs,
 * fences and barriers then shadowed themselves on and off. World-space roads cancel exactly and stayed steady. */
static int hl_set_view(const double vp[4][4]) {
    double m[4][4]={{0}};m[3][3]=1;
    clip_xyw[2]=vp[0][3]==0&&vp[1][3]==0&&vp[2][3]==0?2:3;   // a parallel camera has no w; its depth is exact
    for(int k=0;k<3;++k){view_origin[k]=vp[3][clip_xyw[k]];for(int i=0;i<3;++i)m[i][k]=vp[i][clip_xyw[k]];}
    return hl_inverse(m,view_inverse);
}
static void hl_object_world(const float (*wvp)[4],double world[4][4]) {
    for(int i=0;i<4;++i) {
        for(int j=0;j<3;++j) {
            world[i][j]=0;
            for(int k=0;k<3;++k)world[i][j]+=((double)wvp[clip_xyw[k]][i]-(i==3)*view_origin[k])*view_inverse[k][j];
        }
        world[i][3]=i==3;
    }
}
static int hl_reg(const SmResult *s,const char *name,int count) {
    for(int i=0;i<s->n_constants;++i) {
        const SmConstant *c=&s->constants[i];
        if(c->set==2&&c->count>=count&&!strcmp(c->name,name)&&c->reg+count<=256)return c->reg;
    }
    return -1;
}

/* Transform the local mesh bounds with the same packed matrix as hl_world.
 * Work in homogeneous coordinates so any positive W in the box is covered.
 * Leave two metres around the volume for raster edge interpolation and
 * rounding. An inconclusive box keeps the regular fragment receiver. */
static int hl_mesh_outside(const HLConstants *k,const float box[6]) {
    double mid[3],extent[3];
    for(int j=0;j<3;++j) {
        if(!isfinite(box[j])||!isfinite(box[j+3])||box[j]>box[j+3])return 0;
        mid[j]=((double)box[j]+box[j+3])*.5;
        extent[j]=((double)box[j+3]-box[j])*.5;
    }
    double centre[4],radius[4];
    for(int i=0;i<4;++i) {
        centre[i]=k->world[i][3];radius[i]=0;
        for(int j=0;j<3;++j) {
            centre[i]+=k->world[i][j]*mid[j];
            radius[i]+=fabs(k->world[i][j])*extent[j];
        }
        if(!isfinite(centre[i])||!isfinite(radius[i]))return 0;
    }
    const double wmax=centre[3]+radius[3];
    if(centre[3]-radius[3]<=.5||wmax>=2)return 0;
    for(int i=0;i<2;++i) {
        const HLGpuLamp *l=&k->lamps[i];
        if(l->position[3]==0)continue;
        double rel[3],half[3],nearest2=0;
        for(int j=0;j<3;++j) {
            rel[j]=centre[j]-l->position[j]*centre[3];
            half[j]=radius[j]+fabs(l->position[j])*radius[3];
            double d=fmax(0,fabs(rel[j])-half[j]);
            nearest2+=d*d;
        }
        double range=(l->right[3]+2)*wmax;
        if(nearest2>range*range)continue;
        int outside=0;
        for(int axis=0;axis<2&&!outside;++axis) {
            for(int sign=-1;sign<=1;sign+=2) {
                double lo=0,pad=0;
                for(int j=0;j<3;++j) {
                    double n=sign*l->vp[axis][j]-l->vp[3][j];
                    lo+=n*rel[j]-fabs(n)*half[j];
                    pad+=fabs(n);
                }
                if(lo>2*wmax*pad){outside=1;break;}
            }
        }
        if(!outside)return 0;
    }
    return 1;
}

void headlights_record_receiver(uint32_t q) {
    receiver_mesh=0;
    if(!q||casting||!valid||prepared_frame!=frame_serial||original_projection)return;
    /* Sorted queue records from 006E0200. Strip and skinned payloads do not
     * have rigid mesh bounds. Only share this witness with world receivers. */
    const uint32_t base=0x0093E878u, stride=0x44;
    if(q<base||(q-base)%stride)return;
    unsigned index=(q-base)/stride;
    if(index>=4096||index>=M32(0x00982CDCu)||M32(q+4)||M32(q+32))return;
    uint32_t effect=M32(q+16),target=M32(0x00982A20u);
    if(!effect||!target||target!=M32(prepared_view+0x60))return;
    unsigned family=M32(effect+4);
    if(family==0||family==1||family==3)receiver_mesh=M32(q);
}

int headlights_draw(const SmResult *vs,uint64_t pixel_hash,int main_target,HLConstants *out) {
    if(!headlights_enabled())return 0;
    int material=headlights_material(pixel_hash);
    /* Classification is stable during asynchronous compilation; only draw
     * admission follows the held/current look. */
    if(material>=6&&!headlights_night_enabled())return 0;
    /* 0x00982A20 is the render-target table entry being drawn (7 words at
     * 0093DAB8, word 1 its view id); each eView points at its entry at +0x60
     * (006B91A0 sets eViews[1]+0x60 to entry 0, the back buffer). */
    uint32_t target=M32(0x00982A20u);
    int main_view=target&&prepared_view&&target==M32(prepared_view+0x60);
    int opaque=dev.rs[7]==1&&dev.rs[14]&&!dev.rs[27]&&dev.rs[168]&&
        !mat_water_draw.mesh&&!mat_grass_draw.mesh;
    if(!casting&&headlights_night_enabled()&&material&&dev.rs[7]==1&&dev.rs[168]&&!mat_water_draw.mesh)
        opaque=(!dev.rs[27]&&dev.rs[14])||material==6||material==7||mat_grass_draw.mesh;
    if(casting) {
        if(!material||!opaque)return 0;
    } else if(!headlights_admit(1,frame_serial,prepared_frame,valid,
                    main_view,main_target,opaque,material))return 0;
    int wvp=hl_reg(vs,"WorldViewProj",4);
    if(wvp<0){headlights_missed();return 0;}
    *out=prepared;
    double world[4][4],inverse[4][4];
    hl_object_world(&dev.vsc[wvp],world);
    for(int i=0;i<4;++i)for(int j=0;j<4;++j)out->world[j][i]=world[i][j];
    /* Subtract an enabled lamp origin in double precision BEFORE packing the
     * vertex transform. Interpolating kilometre-sized world coordinates loses
     * millimetres per fragment and corrupts the receiver-plane derivatives.
     * Both caster and receiver now rasterize the same lamp-relative metres;
     * the projection helper uses only the VP's linear columns (w=0). */
    int anchor=prepared.lamps[0].position[3]>0?0:1;
    for(int i=0;i<3;++i) {
        double origin=prepared.lamps[anchor].position[i];
        out->world[i][3]=(float)(world[3][i]-origin);
        for(int lamp=0;lamp<2;++lamp)out->lamps[lamp].position[i]-=origin;
    }
    if(!hl_inverse(world,inverse)){headlights_missed();return 0;}
    for(int i=0;i<3;++i)for(int j=0;j<3;++j)out->normal[i][j]=inverse[i][j];
    int fog=hl_reg(vs,"Fog_Br_Plus_Bm",1),amount=hl_reg(vs,"FogValue",1),eye=hl_reg(vs,"LocalEyePos",1);
    if(fog>=0&&amount>=0){
        memcpy(out->fog,dev.vsc[fog],12);out->fog[3]=dev.vsc[amount][0];
        memcpy(prepared.fog,out->fog,sizeof out->fog);
    }
    // Car VSs do not carry fog constants. Reuse this frame's atmosphere from
    // the preceding world casters/receivers, with this car's own local eye.
    if(eye>=0)memcpy(out->local_eye,dev.vsc[eye],16);
    if(!casting&&!original_path) {
        uint32_t mesh=0;
        if(material<=3&&!mat_grass_draw.mesh)mesh=receiver_mesh;
        if(material==6&&out->light[0]>0)mesh=mat_trees_draw.mesh;
        if(mesh) {
            float box[6];memcpy(box,G+mesh,sizeof box);
            if(hl_mesh_outside(out,box)) {
                if(diag_on) {
                    if(material==6)++culled_trees;
                    else ++culled_world;
                }
                return 0;
            }
        }
    }
    out->frame[0]=(uint32_t)frame_serial;out->frame[1]=(uint32_t)prepared_frame;
    out->frame[2]=valid;out->frame[3]=casting?cast_index:ray_receiver;
    if(diag_on&&!casting) {
        if(original_path)out->frame[2]|=HL_FRAME_ORIGINAL;
        if(profile_arm>HL_PROFILE_all)out->frame[2]|=(uint32_t)profile_arm<<1;
        else if(profile_arm) {
            int family=mat_grass_draw.mesh?HL_PROFILE_grass:
                material==6?HL_PROFILE_trees:material==7?HL_PROFILE_glass:
                material>=4?HL_PROFILE_car:HL_PROFILE_world;
            if(profile_arm==HL_PROFILE_all||profile_arm==family)return 0;
        }
    }
    if(casting)++cast_requested;
    else receiver_family=mat_grass_draw.mesh?1:material==6?2:material==7?3:0;
    return casting?HL_CASTER:HL_RECEIVER;
}
static HLVec3 hl_cross(HLVec3 a,HLVec3 b){return (HLVec3){a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
static int hl_unit(HLVec3 *v) {
    double r=hypot(hypot(v->x,v->y),v->z);if(!isfinite(r)||r<1e-8)return 0;
    v->x/=r;v->y/=r;v->z/=r;return 1;
}
static uint32_t hl_player(Cpu *c,HLLamp lamps[2],uint32_t scratch) {
    uint32_t list=M32(0x0092D87Cu),n=M32(0x0092D884u),player=0;
    if(!list||!n||n>8)return 0;
    for(unsigned i=0;i<n;++i){uint32_t p=M32(list+i*4);if(p&&!M32(p+0x1c)){player=p;break;}}
    if(!player)return 0;
    c->ecx=player;uint32_t sim=call_guest(c,M32(M32(player)+4),0,NULL);if(!sim)return 0;
    c->ecx=sim;uint32_t id=call_guest(c,M32(M32(sim)+0x70),0,NULL);
    list=M32(0x009B37CCu);n=M32(0x009B37D4u);if(!id||!list||n>256)return 0;
    uint32_t conn=0;
    for(unsigned i=0;i<n;++i){uint32_t p=M32(list+4*i);if(p&&M32(p+0x30)==id&&M32(p+0x28)==3&&!M8(p+0x60)){conn=p;break;}}
    uint32_t info=conn?M32(conn+0x44):0;if(!info)return 0;
    c->ecx=conn;call_guest(c,M32(M32(conn)+0x18),1,&scratch);
    float pose[16];memcpy(pose,G+scratch,64);
    for(unsigned i=0;i<16;++i)if(!isfinite(pose[i]))return 0;
    uint32_t on=M32(info+0x1620),broken=M32(info+0x1624);
    /* ForceHeadlightsOn is the same retail override used by 00742950.
     * With no active state bits and no override, daytime flare sprites do not
     * count as illumination. Broken bits always win. */
    if(M32(0x009B092Cu))on|=3;
    uint32_t end=info+0x104,p=M32(end);unsigned seen=0;
    for(unsigned count=0;p&&p!=end&&count<256;++count,p=M32(p)) {
        uint32_t h=M32(p+8);int i=h==0x9DB90133u?0:h==0xD09091C6u?1:-1;
        if(i<0||(seen&(1u<<i)))continue;seen|=1u<<i;
        if(!(on&(1u<<i))||(broken&(1u<<i)))continue;
        float xyz[3],dir[3];memcpy(xyz,G+p+0x10,12);memcpy(dir,G+p+0x20,12);
        HLLamp *l=&lamps[i];double pos[3],f[3];
        for(int col=0;col<3;++col){pos[col]=pose[12+col];f[col]=0;for(int r=0;r<3;++r){pos[col]+=xyz[r]*pose[4*r+col];f[col]+=dir[r]*pose[4*r+col];}}
        l->position=(HLVec3){pos[0],pos[1],pos[2]};l->forward=(HLVec3){f[0],f[1],f[2]};
        l->up=(HLVec3){pose[8],pose[9],pose[10]};
        if(!hl_unit(&l->forward))continue;
        l->right=hl_cross(l->forward,l->up);if(!hl_unit(&l->right))continue;
        l->up=hl_cross(l->right,l->forward);if(!hl_unit(&l->up))continue;
        l->enabled=isfinite(pos[0])&&isfinite(pos[1])&&isfinite(pos[2]);
    }
    return lamps[0].enabled||lamps[1].enabled?conn:0;
}
static int hl_resources(void) {
    if(profile_arm==HL_PROFILE_half_map)active_maps=&half_maps;
    else active_maps=&raster_maps;
    if(!active_maps->colour||!active_maps->depth[0]||!active_maps->depth[1]){
        NSUInteger size=active_maps==&half_maps?HL_MAP_SIZE/2:HL_MAP_SIZE;
        MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm width:size height:size mipmapped:NO];
        d.storageMode=MTLStorageModePrivate;d.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead;
        if(!active_maps->colour){active_maps->colour=[mtl newTextureWithDescriptor:d];if(active_maps->colour)++counters.allocations;}
        d.pixelFormat=MTLPixelFormatDepth32Float;d.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead;
        for(int i=0;i<2;++i)if(!active_maps->depth[i]){
            active_maps->depth[i]=[mtl newTextureWithDescriptor:d];if(active_maps->depth[i])++counters.allocations;
        }
    }
    return active_maps->colour&&active_maps->depth[0]&&active_maps->depth[1];
}
static int hl_planes(uint32_t platform,const HLGpuLamp *l) {
    float planes[6][4];
    for(int i=0;i<6;++i) {
        double len=0;
        for(int j=0;j<4;++j){planes[i][j]=i==4?l->vp[2][j]:l->vp[3][j]+(i<4&&!(i&1)?1:-1)*l->vp[i/2][j];if(j<3)len+=planes[i][j]*planes[i][j];}
        if(!isfinite(len)||len<1e-12)return 0;
        for(int j=0;j<4;++j)planes[i][j]/=sqrt(len);
    }
    memcpy(G+platform+0x140,planes,sizeof planes);return 1;
}
/* Reuse the stock section BVHs, but walk EVERY resident section rather than
 * WhatSectionsShouldWeDraw's drivable/PVS list (00731870). No camera/sun list
 * reuse: TreeCull (00729640) tests the installed lamp planes. */
static int hl_cull(Cpu *c,uint32_t entry) {
    uint32_t end=0x009AA478u,p=M32(end);unsigned n=0;
    for(;p&&p!=end&&n<4096;++n,p=M32(p)) {
        if(M32(p+0x28)){c->ecx=p;call_guest(c,0x00729640u,1,&entry);}
    }
    ++counters.traversals;
    return p==end;
}
/* Device bindings own references (d3d9.m dev_bind). The casting pass's guest
 * Set* calls move those references, so the snapshot holds its own reference
 * to each binding and is rebound through the same counting, never copied. */
void d3d9_addref_guest(uint32_t guest);
void d3d9_release_guest(uint32_t guest);
static void hl_bindings(const Device *d,void (*f)(uint32_t)) {
    for(int i=0;i<20;++i)if(d->tex[i])f(d->tex[i]);
    for(int i=0;i<16;++i)if(d->stream[i])f(d->stream[i]);
    for(int i=0;i<4;++i)if(d->rt[i])f(d->rt[i]);
    if(d->indices)f(d->indices);
    if(d->ds)f(d->ds);
}
static void hl_rebind(uint32_t *slot,uint32_t guest) {
    if(*slot==guest)return;
    if(guest)d3d9_addref_guest(guest);
    uint32_t old=*slot;*slot=guest;
    if(old)d3d9_release_guest(old);
}
static void hl_restore(const Device *saved) {
    for(int i=0;i<20;++i)hl_rebind(&dev.tex[i],saved->tex[i]);
    for(int i=0;i<16;++i)hl_rebind(&dev.stream[i],saved->stream[i]);
    for(int i=0;i<4;++i)hl_rebind(&dev.rt[i],saved->rt[i]);
    hl_rebind(&dev.indices,saved->indices);hl_rebind(&dev.ds,saved->ds);
    uint64_t draws=dev.draws,frame_draws=dev.frame_draws;
    dev=*saved;dev.draws=draws;dev.frame_draws=frame_draws; /* every binding already equal */
    hl_bindings(saved,d3d9_release_guest);
}

static void hl_set_lamps(const HLLamp lamps[2],float blend,float strength) {
    for(int i=0;i<2;++i) {
        hl_pack_lamp(&lamps[i],&prepared.lamps[i],blend);
        prepared.lamps[i].position[3]*=strength;
    }
}

static int hl_cast_maps(Cpu *c,uint32_t cull,uint32_t entry,uint32_t view,
                        uint32_t platform,uint32_t camera,const HLLamp lamps[2],
                        float blend,float strength,unsigned *peak) {
    Cpu saved=*c;
    Device device=dev;
    uint8_t entry_save[0xD0],view_save[0x70],camera_save[0x2c0],platform_save[0x1a0];
    uint32_t target=M32(0x00982A20u),effect=M32(0x00982C80u),arena[2],failed[2];
    memcpy(entry_save,G+entry,sizeof entry_save);memcpy(view_save,G+view,sizeof view_save);
    memcpy(camera_save,G+camera,sizeof camera_save);memcpy(platform_save,G+platform,sizeof platform_save);
    memcpy(arena,G+0x00915F84u,sizeof arena);memcpy(failed,G+0x00915F94u,sizeof failed);
    hl_bindings(&device,d3d9_addref_guest);
    memset(prepared.fog,0,sizeof prepared.fog);
    hl_set_lamps(lamps,blend,strength);
    uint32_t matrix=storage+storage_rows*12,scratch=hl_scratch();
    casting=1;cast_failed=0;cast_requested=cast_emitted=0;
    for(int i=0;i<2&&!cast_failed;++i) {
        cast_index=i;clear_map=1;ensure_cmd();
        M32(0x00915F94u)=M32(0x00915F98u)=0;
        /* The first caster combines clear + draw. Disabled/empty lamps still
         * get a clear, so no receiver can read the preceding frame's map. */
        if(!lamps[i].enabled){id<MTLRenderCommandEncoder> empty=headlights_encoder(cmd);[empty endEncoding];continue;}
        if(!hl_planes(platform,&prepared.lamps[i])){cast_failed=1;break;}
        memcpy(G+camera+0x40,prepared.lamps[i].position,12);memcpy(G+camera+0x50,prepared.lamps[i].forward,12);
        uint32_t args[3]={view,entry,0x6000};call_guest(c,0x004FAE40u,3,args);
        memcpy(G+entry+0xa0,prepared.lamps[i].position,12);memcpy(G+entry+0xb0,prepared.lamps[i].forward,12);
        M32(entry+0xc0)=M32(view+0xc);M32(entry+0xc4)=UINT32_MAX;
        M32(entry+0x88)=M32(entry+0x8c)=storage;M32(entry+0x90)=matrix;
        M32(0x00915F84u)=matrix;M32(0x00915F88u)=scratch;
        int complete=hl_cull(c,entry);
        uint32_t end=M32(entry+0x8c);
        if(peak&&end>=storage&&*peak<(end-storage)/12)*peak=(end-storage)/12;
        /* DrawAScenery silently stops at the end pointer. A full table
         * cannot prove all casters fit, so never submit the partial list. */
        if(!complete||end<storage||end>=matrix||M32(0x00915F94u)){cast_failed=1;break;}
        /* Culling matrices live until the queue drains. Submission uses a
         * separate bounded arena and cannot consume receiver frame memory. */
        M32(0x00915F84u)=scratch;M32(0x00915F88u)=scratch+scratch_bytes;
        uint32_t a[2]={view,0x20};c->ecx=cull;call_guest(c,0x00723FA0u,2,a);
        call_guest(c,0x006E2F50u,0,NULL);
        /* OnRender submits body AND wheel transforms; its culling uses the
         * same temporary lamp planes. Other cars include off-camera blockers. */
        uint32_t list=M32(0x009B37CCu),n=M32(0x009B37D4u);
        if(n>256)cast_failed=1;
        uint32_t car=M32(0x0093DEBCu),dv=M32(0x00982BDCu);
        if(car&&dv) {
            M32(0x00982C80u)=car;c->ecx=car;call_guest(c,M32(M32(car)+4),0,NULL);
            uint32_t decl[2]={dv,M32(car+0x4c)};call_guest(c,M32(M32(dv)+0x15c),2,decl);
            uint32_t fx=M32(car+0x48),begin[3]={fx,scratch+128,0};
            call_guest(c,M32(M32(fx)+0xfc),3,begin);
            a[1]=0;
            for(unsigned j=0;list&&j<n&&j<256;++j){uint32_t conn=M32(list+4*j);if(conn){c->ecx=conn;call_guest(c,M32(M32(conn)+0xc),2,a);}}
            c->ecx=car;call_guest(c,M32(M32(car)+8),0,NULL);
            call_guest(c,M32(M32(fx)+0x10c),1,&fx);M32(0x00982C80u)=0;
        } else cast_failed=1;
        call_guest(c,0x006E2F50u,0,NULL);end_encoder();
        if(clear_map){id<MTLRenderCommandEncoder> empty=headlights_encoder(cmd);[empty endEncoding];}
        if(M32(0x00915F94u))cast_failed=1;
        if(diag_on&&gpt_on&&frame_serial%120<2)
            diag_event("headlights_map: frame=%llu lamp=%d size=%lu rows=%u draws_so_far=%llu",
                       (unsigned long long)frame_serial,i,(unsigned long)headlights_depth().width,
                       (end-storage)/12,(unsigned long long)cast_emitted);
    }
    if(cast_requested!=cast_emitted)cast_failed=1;
    casting=0;
    memcpy(G+entry,entry_save,sizeof entry_save);memcpy(G+view,view_save,sizeof view_save);
    memcpy(G+camera,camera_save,sizeof camera_save);memcpy(G+platform,platform_save,sizeof platform_save);
    memcpy(G+0x00915F84u,arena,sizeof arena);memcpy(G+0x00915F94u,failed,sizeof failed);
    M32(0x00982A20u)=target;M32(0x00982C80u)=effect;
    /* Restoring an older constant-version number can alias a ring upload. */
    device.ver_vsc=dev.ver_vsc+1;device.ver_psc=dev.ver_psc+1;device.ver_vsi=dev.ver_vsi+1;
    device.ver_psi=dev.ver_psi+1;device.ver_vsb=dev.ver_vsb+1;device.ver_psb=dev.ver_psb+1;
    hl_restore(&device);pass_dirty=1;*c=saved;
    return !cast_failed;
}

static void hl_cull_diagnostic(float blend,unsigned used,int complete) {
    static unsigned peaks[2];
    static uint64_t last[2];
    int high=blend>0;
    if(used<=peaks[high]&&complete&&frame_serial-last[high]<120)return;
    if(used>peaks[high])peaks[high]=used;
    last[high]=frame_serial;
    diag_event("autobeam_cull: frame=%llu far=%d rows=%u peak=%u capacity=%u valid=%d",
               (unsigned long long)frame_serial,high?AUTOBEAM_HIGH_RANGE:AUTOBEAM_LOW_RANGE,
               used,peaks[high],storage_rows,complete);
}

void headlights_prepare(Cpu *c,uint32_t view,uint32_t flags) {
    /* The direct bulbs also run with road projection disabled. */
    if(casting||view!=0x00919650u||flags!=0x20)return;
    extern int daynight_grid_lamps(int);
    int grid=daynight_grid_lamps(1);
    if(!headlights_enabled())return;
    if(prepared_before_sky && M32(c->esp)==0x006DED37u) {
        prepared_before_sky=0;
        return;
    }
    valid=0;ray_receiver=0;profile_arm=0;original_path=original_projection=0;receiver_mesh=0;memset(&prepared,0,sizeof prepared);
    int automatic=autobeam_enabled();
    float level=daynight_lamp_level();
    if(!(level>0)){if(automatic)autobeam_reset();return;}
    uint32_t cull=c->ecx,platform=M32(view),camera=M32(view+0x40);
    if(M32(0x00925E90u)!=6){if(automatic)autobeam_reset();return;}
    if(!cull||!platform||!camera||q_active||!hl_reserve(low_rows))return;
    Cpu saved=*c;HLLamp lamps[2]={0};
    uint32_t player=hl_player(c,lamps,hl_scratch());
    *c=saved;
    if(!player){if(automatic)autobeam_reset();return;}
    // Preserve the race camera's original automatic beam history.
    if(automatic && grid)autobeam_reset();
    float blend=automatic&&!grid?autobeam_frame(player,frame_serial):0;
    double vp[4][4];for(int i=0;i<4;++i)for(int j=0;j<4;++j)vp[i][j]=MF32(platform+0x80+16*i+4*j);
    NightLightScale scale=night_light_scale(daynight_headlight_scale(), level);
    if(diag_on && diag_shot_due(frame_serial)) {
        char line[1024];
        int at=snprintf(line,sizeof line,"headlights_view: frame=%llu geometry=",
            (unsigned long long)frame_serial);
        const HLVec3 axes[]={lamps[0].position,lamps[0].right,lamps[0].up,lamps[0].forward};
        for(int i=0;i<4;++i)at+=snprintf(line+at,sizeof line-at,"%.12g,%.12g,%.12g,",axes[i].x,axes[i].y,axes[i].z);
        for(int i=0;i<4;++i)for(int j=0;j<4;++j)at+=snprintf(line+at,sizeof line-at,"%.12g%s",vp[i][j],i==3&&j==3?"":",");
        diag_event("%s",line);
        // Reference road plane .65 m below the lamp, at known forward ranges.
        // Normalized screen coordinates allow distance-labelled capture ROIs;
        // actual sloping/curved scenery still needs inspection in the capture.
        const HLLamp *sample=lamps[0].enabled?&lamps[0]:&lamps[1];
        for(int distance=5;distance<=100;distance+=5) {
            HLVec3 p=sample->position;
            const HLVec3 f=sample->forward,u=sample->up;
            p.x+=distance*f.x-.65*u.x;p.y+=distance*f.y-.65*u.y;p.z+=distance*f.z-.65*u.z;
            double pos[4]={p.x,p.y,p.z,1},q[4]={0};
            for(int i=0;i<4;++i)for(int j=0;j<4;++j)q[i]+=pos[j]*vp[j][i];
            if(q[3]>0)diag_event("headlights_range: frame=%llu metres=%d screen=%.6f,%.6f lux=%.6f scale=%.3f",
                (unsigned long long)frame_serial,distance,.5+.5*q[0]/q[3],.5-.5*q[1]/q[3],
                hl_pair_lux(lamps,p,u),scale.unit);
        }
    }
    if(!hl_set_view(vp))return;
    prepared_frame=frame_serial;prepared_view=view;
    int mode=hl_diagnostic_mode();
    original_path=mode==HL_DIAG_PROFILE||mode==HL_DIAG_ORIGINAL||(diag_on&&postfx_look_variant("beamorig"));
    original_projection=original_path||mode==HL_DIAG_PROJECTION_ORIGINAL||(diag_on&&postfx_look_variant("projectionorig"));
    if(headlights_night_enabled()&&scale.unit>1) {
        if(!cookie) {
            uint32_t args[3]={0x28EEFA9Cu,0,0};
            Cpu lookup=*c;uint32_t ti=call_guest(c,0x00503400u,3,args);*c=lookup;
            uint32_t texture=ti&&M32(ti)?M32(M32(ti)+0x18):0;
            Obj *o=texture?obj(texture):NULL;
            RenderTex *t=o&&o->kind==K_TEXTURE?gpu_tex(o):NULL;
            if(t)cookie=t->tex;
            if(diag_on)diag_event("headlights_cookie: HEADLIGHTS hash=28EEFA9C loaded=%d",cookie!=nil);
        }
        prepared.light[0]=cookie?1.0f/(float)cookie.height:0.0f;prepared.light[1]=scale.unit;
        prepared.light[2]=NIGHT_LIGHT_KNEE;
        prepared.optics[0]=1.05f;
        prepared.optics[1]=.85f;
        prepared.optics[2]=HL_ROAD_CODE_GAIN;
        prepared.optics[3]=hl_near_fill()?.5f:1;
        /* Soft optics do not use the earlier road exponent. */
        static int realistic=-1;
        if(realistic<0){
            const char *s=getenv("NFS_REALISTIC_REACH");
            realistic=!(s&&(!strcmp(s,"0")||!strcasecmp(s,"off")));
        }
        if(realistic)prepared.optics[1]=-1;
        if(diag_on) {
            int postfx_look_variant(const char *);
            if(postfx_look_variant("beamnear"))prepared.optics[3]=.5f;
            if(postfx_look_variant("beamoldnear"))prepared.optics[3]=1;
            if(postfx_look_variant("poolold")||postfx_look_variant("nightlookold"))prepared.optics[3]=2;
            if(postfx_look_variant("beam3")||postfx_look_variant("beam3raw")){prepared.optics[1]=.85f;prepared.optics[2]=.039f;prepared.optics[3]=0;}
            if(postfx_look_variant("beamstep1")){prepared.light[2]=.38f;prepared.optics[0]=prepared.optics[1]=prepared.optics[3]=0;}
            prepared.light[3]=postfx_look_variant("beammask");
            if(postfx_look_variant("beamdepth"))profile_arm=HL_PROFILE_depth;
            if(postfx_look_variant("beamnormal"))profile_arm=HL_PROFILE_normal;
            if(postfx_look_variant("beamspill"))profile_arm=HL_PROFILE_spill;
            if(postfx_look_variant("cookieorig"))profile_arm=HL_PROFILE_cookie_original;
            if(postfx_look_variant("cookiezero"))profile_arm=HL_PROFILE_cookie_zero;
        }
    }
    if(mode==HL_DIAG_PROFILE&&frame_serial%3==1) {
        /* Reference frames flank each knockout. Rotate the order between
         * cycles to balance render/simulation cadence. */
        uint64_t pair=frame_serial/3;
        if(prepared.light[0]) {
            unsigned arms=HL_PROFILE_reflectance;
            profile_arm=1+(pair+pair/arms)%arms;
        } else {
            static const int projection_arms[]={HL_PROFILE_all,HL_PROFILE_depth,HL_PROFILE_half_map,HL_PROFILE_cookie};
            unsigned arms=sizeof projection_arms/sizeof projection_arms[0];
            profile_arm=projection_arms[(pair+pair/arms)%arms];
        }
    }
    if(prepared.light[0] && rt_shadow_requested()) {
        hl_set_lamps(lamps,blend,scale.strength);
        if(rt_shadow_beams(prepared.lamps)) {
            valid=ray_receiver=1;
            if(diag_on && (diag_shot_due(frame_serial) || (gpt_on && frame_serial%120==0))) {
                NSUInteger rays=0;
                for(unsigned i=0;i<2;++i)
                    if(prepared.lamps[i].position[3]>0)rays+=rt_shadow_beam_map(i).width*rt_shadow_beam_map(i).height;
                diag_event("rt_shadows_beam: frame=%llu rays=%lu maps=%llu reculls=%llu",
                    (unsigned long long)frame_serial,(unsigned long)rays,(unsigned long long)counters.passes,
                    (unsigned long long)counters.traversals);
            }
            return;
        }
    }
    if(!hl_resources())return;
    call_guest(c,0x006E2F50u,0,NULL); /* finish preceding sky/queue before snapshot */
    end_encoder();
    uint32_t entry=0;unsigned count=M32(cull+0x9c0);
    for(unsigned i=0;i<count&&i<12;++i)if(M32(cull+i*0xd0+0x80)==view){entry=cull+i*0xd0;break;}
    if(!entry){*c=saved;return;}
    if(blend>0&&!hl_reserve(high_rows)) {
        autobeam_cast_failed();
        blend=0;
        if(diag_on)diag_event("autobeam_fallback: frame=%llu workspace allocation failed",
                              (unsigned long long)frame_serial);
    }
    unsigned peak=0;
    unsigned *count_rows=diag_on&&automatic?&peak:NULL;
    valid=hl_cast_maps(c,cull,entry,view,platform,camera,lamps,blend,scale.strength,count_rows);
    if(count_rows)hl_cull_diagnostic(blend,peak,valid);
    if(blend>0&&!valid) {
        // Replace both maps, even if only one high map failed. Receivers
        // must see exactly the projection and orientation that rendered them.
        autobeam_cast_failed();
        peak=0;
        valid=hl_cast_maps(c,cull,entry,view,platform,camera,lamps,0,scale.strength,count_rows);
        if(count_rows) {
            hl_cull_diagnostic(0,peak,valid);
            diag_event("autobeam_fallback: frame=%llu valid=%d",(unsigned long long)frame_serial,valid);
        }
    }
    *c=saved;
    if(diag_on){static uint64_t last;if(frame_serial-last>=120){last=frame_serial;diag_event("headlights: valid=%d lamps=%d/%d allocations=%llu passes=%llu casters=%llu receivers=%llu reculls=%llu grass=%llu tree=%llu glass=%llu tree_culled=%llu world_culled=%llu",valid,lamps[0].enabled,lamps[1].enabled,(unsigned long long)counters.allocations,(unsigned long long)counters.passes,(unsigned long long)counters.caster_draws,(unsigned long long)counters.receiver_draws,(unsigned long long)counters.traversals,(unsigned long long)counters.grass_draws,(unsigned long long)counters.tree_draws,(unsigned long long)counters.glass_draws,(unsigned long long)culled_trees,(unsigned long long)culled_world);}}
}

void f_006DE210_orig(Cpu *c);
void f_006DE210(Cpu *c) {
    /* The primary scene calls StuffScenery immediately after this sky draw.
     * Its cull object is at caller ESP+0xe0. The three sky arguments and
     * return address place it at entry ESP+0xf0. Build the maps before the
     * sky opens the multisampled scene pass so the world can keep it open.
     * Ray maps read the vehicle roster, which the sky draw leaves unchanged. */
    if (M32(c->esp) == 0x006DED21u) {
        prepared_before_sky=0;
        if (render_msaa_samples() > 1 && headlights_enabled() && daynight_lamp_level() > 0 &&
            !q_active &&
            !(diag_on && (hl_diagnostic_mode() || postfx_look_variant("beamskyorig")))) {
            Cpu saved=*c;
            c->ecx=c->esp+0xf0;
            headlights_prepare(c,0x00919650u,0x20);
            *c=saved;
            prepared_before_sky=1;
            /* Keep the sky draw outside the receiver scope. */
            int scene_valid=valid;
            valid=0;
            f_006DE210_orig(c);
            valid=scene_valid;
            return;
        }
    }
    f_006DE210_orig(c);
}
#endif

#include "render_internal.h"
#include "render_gbuffer.h"
#include "daynight.h"
#include "hdr_output.h"
#include "lighting_colour.h"
#if NFS_GAME == NFS_GAME_MW
#include "night_lamps.h"
#endif
#include "particles_physical.h"
#include "pipeline_cache.h"
#include "rt_bounce.h"
#include "rt_bounce_msl.h"
#include "rt_native.h"
#include "rt_path.h"
#include "rt_scene.h"
#include "rt_shadow_msl.h"
#include "rt_vehicles.h"
#include "rt_world.h"
#include <MetalFX/MetalFX.h>
#include <math.h>
#include <simd/simd.h>

#if NFS_GAME == NFS_GAME_MW
extern int daynight_bounce_live(void);
enum { PATH_INPUT_SCALE = 1 };
#define PATH_FLOW 0x00925E90u
#define PATH_SIM_TIME 0x009885D8u
#else
extern int carbon_shadow_light(float position[4], float direct[4], float ambient[3]);
extern void carbon_bounce_lamps(void (*offer)(void *,const RTBounceEmitter *),void *context);
enum { PATH_INPUT_SCALE = 2 };
#define PATH_FLOW 0x00A99BBCu
#define PATH_SIM_TIME 0x00B4CFD8u
#endif

enum { LAMP_SIDE = 32, LAMP_STEP = 8, REFERENCE_SAMPLES = 256, ERROR_GROUPS = 256, ERROR_THREADS = 128 };
// Age out the samples shared with the reference before scoring the live history.
enum { PROOF_COMPARE_FRAME = REFERENCE_SAMPLES + 96 };
enum { PATH_CAPTURE_HITS = 1, PATH_CAPTURE_LIGHTING = 2, PATH_LIGHTING_CHANNELS = 7 };
enum { PATH_RADIANCE, PATH_NORMAL, PATH_MOTION, PATH_ALBEDO, PATH_SPECULAR, PATH_ROUGHNESS,
       PATH_DIRECT, PATH_DEPTH, PATH_DENOISED, PATH_RESULT,
       PATH_HISTORY_0, PATH_HISTORY_1, PATH_GUIDE_0, PATH_GUIDE_1, PATH_TEXTURES };

typedef struct {
    simd_float4x4 inverse, view, clip_to_previous;
    simd_float4 sun, sunlight, sky, lamp_origin;
    simd_uint4 grid; // seed, held proof frame, world mask, car mask
    simd_float4 surface; // road wetness, textured materials, omit reflected cars, capture mode
} PathFrame;

typedef struct {
    simd_float4 position, color;
    simd_float4 shape, emission;
} PathLamp;

static const char path_msl[] = RT_BOUNCE_MATERIAL_MSL
#if NFS_GAME == NFS_GAME_MW
NIGHT_LAMP_RADIANCE_MSL
#endif
"struct PathFrame {\n"
" float4x4 inverse,view,clip_to_previous;\n"
" float4 sun,sunlight,sky,lamp_origin;\n"
" uint4 grid;\n"
" float4 surface;\n"
"};\n"
"struct PathLamp { float4 position,color,shape,emission; };\n"
"struct PathCar { packed_float3 x,y,z,position; uint fields[5]; };\n"
"struct PathCarPrimitive { WorldOpacity opacity; uint normal,albedo; };\n"
"struct PathMaterial { texture2d<half> diffuse; uint flags,padding; };\n"
"struct PathUV { half2 uv[3]; };\n"
"struct PathScene {\n"
" const device BounceInstance *instances; const device BounceGeometry *geometry;\n"
" const device uint *normals; const device PathCar *cars;\n"
" const device PathMaterial *world_materials,*car_materials; const device PathUV *world_uv;\n"
"};\n"
"struct PathHit { float distance; float3 normal,albedo; uint id; };\n"
"struct PathFinish { float roughness,reflectance,strength; };\n"
"constant PathFinish pt_finish[] = {\n"
" {1.f,0.f,0.f}, {.20f,.08f,.72f}, {.11f,.04f,.86f},\n"
" {.13f,.04f,.9f}, {1.f,0.f,0.f}, {.72f,0.f,0.f}\n"
"};\n"
"static float3 pt_delight(float3 color,uint material) {\n"
" if(material!=PT_PRELIT)return color;\n"
" // Invert a bounded shadow curve on prelit diffuse, preserving hue and bright texels.\n"
" float luma=dot(color,float3(.2126f,.7152f,.0722f));\n"
" return min(1.f,color*(1.f+.7f*max(0.f,1.f-3.f*luma)));\n"
"}\n"
"static float3 pt_sample(const device PathMaterial &material,float2 uv,float3 fallback,float distance) {\n"
" if(!(material.flags&PT_TEXTURED) || !all(isfinite(uv)))return pt_delight(fallback,material.flags&7u);\n"
" constexpr sampler texture_sampler(coord::normalized,address::repeat,filter::linear,mip_filter::linear);\n"
" float mip=clamp(log2(max(1.f,distance*.065f)),0.f,float(material.diffuse.get_num_mip_levels()-1u));\n"
" float2 size=max(1.f,float2(material.diffuse.get_width(),material.diffuse.get_height())*exp2(-ceil(mip)));\n"
" float2 edge=.5f/size;\n"
" if(!(material.flags&PT_WRAP_U))uv.x=clamp(uv.x,edge.x,1.f-edge.x);\n"
" if(!(material.flags&PT_WRAP_V))uv.y=clamp(uv.y,edge.y,1.f-edge.y);\n"
" return pt_delight(float3(material.diffuse.sample(texture_sampler,uv,level(mip)).rgb),material.flags&7u);\n"
"}\n"
"static float2 pt_uv(float2 a,float2 b,float2 c,float2 hit) { return a+(b-a)*hit.x+(c-a)*hit.y; }\n"
"static uint pt_hash(uint x) {\n"
" x^=x>>16; x*=0x7feb352du; x^=x>>15; x*=0x846ca68bu; return x^(x>>16);\n"
"}\n"
"static float pt_rand(uint seed) { return float(pt_hash(seed)>>8)*0x1p-24f; }\n"
"static float3 pt_disk(float3 n,float2 sample,float radius) {\n"
" float c,s=sincos(6.28318531f*sample.y,c);\n"
" float3 t=normalize(cross(abs(n.z)<.999f?float3(0,0,1):float3(0,1,0),n));\n"
" return sqrt(sample.x)*radius*(c*t+s*cross(n,t));\n"
"}\n"
"static float2 pt_sequence(uint pixel,uint frame) {\n"
" float2 rotation=float2(pt_rand(pixel),pt_rand(pixel^0x9e3779b9u));\n"
" return fract(rotation+float(frame&4095u)*float2(.754877666f,.569840291f));\n"
"}\n"
"static float3 pt_cosine(float3 n,float2 sample) {\n"
" return pt_disk(n,sample,1.f)+sqrt(1.f-sample.x)*n;\n"
"}\n"
"static ray pt_ray(float3 p,float3 d,float range) {\n"
" ray r; r.origin=p; r.direction=d; r.min_distance=.012f; r.max_distance=range; return r;\n"
"}\n"
"static float3 pt_sky(float3 dir,constant PathFrame &k) {\n"
" return k.sky.xyz*mix(.22f,1.8f,saturate(dir.z));\n"
"}\n"
"static bool pt_visible(ray r,RT_SHADOW_PARAMS,uint2 masks,uint fixture=0) {\n"
" if(r.max_distance<=r.min_distance)return true;\n"
" bool world=fixture ? rt_shadow_world_blocked(r,RT_SHADOW_ARGS,fixture)\n"
"                    : rt_shadow_hit(r,shadow_world,shadow_world_alpha,masks.x);\n"
" return !world && !rt_shadow_hit(r,shadow_cars,shadow_cars_alpha,masks.y);\n"
"}\n"
"static float3 pt_sun(float3 p,float3 n,float3 d,constant PathFrame &k,RT_SHADOW_PARAMS) {\n"
" float cosine=dot(n,d);\n"
" if(cosine<=0.f)return 0;\n"
" ray r=pt_ray(p+.035f*n,d,160.f);\n"
" return pt_visible(r,RT_SHADOW_ARGS,k.grid.zw)?cosine*k.sunlight.xyz:float3(0);\n"
"}\n"
"struct LampSample { float3 radiance,position,emission; uint fixture; };\n"
"static LampSample pt_lamp(float3 p,float3 n,constant PathFrame &k,\n"
"                          const device PathLamp *lamps,const device ushort4 *cells) {\n"
" LampSample sample={};\n"
" if(k.lamp_origin.z==0.f)return sample;\n"
" int2 cell=int2(floor((p.xy-k.lamp_origin.xy)/float(PT_LAMP_STEP)));\n"
" if(any(cell<0)||any(cell>=PT_LAMP_SIDE))return sample;\n"
" ushort4 nearby=cells[cell.y*PT_LAMP_SIDE+cell.x];\n"
" float closest=1e10f;\n"
" for(uint i=0;i<4;++i) {\n"
"  ushort index=nearby[i]; if(!index)break;\n"
"  PathLamp lamp=lamps[index];\n"
"  float3 delta=lamp.position.xyz-p; float d2=dot(delta,delta);\n"
"  if(k.surface.y && d2<lamp.emission.w)\n"
"   sample.emission=max(sample.emission,lamp.emission.rgb*(1.f-smoothstep(0.f,lamp.emission.w,d2)));\n"
"  float cosine=dot(n,delta)*rsqrt(max(d2,.0001f));\n"
"  if(d2>=min(closest,lamp.position.w)||cosine<=0.f)continue;\n"
"#if PT_INPUT_SCALE == 2\n"
"  float inner=lamp.color.w;\n"
"  float scale=inner<0.f ? (-3.f*inner)/(2.f*d2-inner) :\n"
"   saturate((lamp.position.w-d2)/max(.001f,lamp.position.w-inner*inner))*36.f/max(d2,36.f);\n"
"  scale*=cosine*lamp.shape.x;\n"
"  float peak=scale*max(lamp.color.r,max(lamp.color.g,lamp.color.b));\n"
"  float limited=PT_LAMP_KNEE*(1.f-exp(-peak/PT_LAMP_KNEE));\n"
"  scale*=limited/max(peak,1e-6f);\n"
"#else\n"
"  float scale=night_lamp_incident(d2,lamp.shape.x,lamp.shape.y,lamp.position.w*.36f,lamp.position.w,cosine);\n"
"  if(k.surface.y) {\n"
"   if(lamp.shape.w)scale*=1.f-smoothstep(0.f,4.2f,-delta.z);\n"
"   // Reuse the raster lamp shoulder in illuminance units before multiplying albedo.\n"
"   float lux=scale*lamp.color.w;\n"
"   scale=PT_LAMP_CODE_GAIN*night_lamp_shoulder(lux,PT_LAMP_KNEE)/max(lamp.color.w,1e-6f);\n"
"  }\n"
"#endif\n"
"  closest=d2; sample.radiance=scale*lamp.color.xyz; sample.position=lamp.position.xyz;\n"
"  sample.fixture=as_type<uint>(lamp.shape.z);\n"
" }\n"
" return sample;\n"
"}\n"
"static float3 pt_lamp_light(float3 p,float3 n,LampSample lamp,constant PathFrame &k,RT_SHADOW_PARAMS) {\n"
" if(!any(lamp.radiance>0.f))return 0;\n"
" ray r=rt_shadow_segment(p,lamp.position,n);\n"
" r.max_distance=max(r.min_distance,r.max_distance-.12f);\n"
" return pt_visible(r,RT_SHADOW_ARGS,k.grid.zw,lamp.fixture)?lamp.radiance:float3(0);\n"
"}\n"
"static float3 pt_forward_lamp(float3 color,float3 radiance) {\n"
" // Match the forward receiver response for surfaces without diffuse albedo.\n"
" float peak=max(color.r,max(color.g,color.b))/PT_LAMP_CODE_GAIN;\n"
" return color*radiance*((1.12f/PT_LAMP_CODE_GAIN)/(1.f+peak*peak));\n"
"}\n"
"static PathHit pt_hit(ray r,const thread PathScene &scene,constant PathFrame &k,\n"
" RT_SHADOW_PARAMS,bool omit_cars=false) {\n"
" intersector<triangle_data,instancing> q; q.assume_geometry_type(geometry_type::triangle);\n"
" auto world=q.intersect(r,shadow_world,k.grid.z,shadow_world_alpha);\n"
" if(world.type!=intersection_type::none)r.max_distance=world.distance;\n"
" if(!omit_cars) {\n"
"  auto car=q.intersect(r,shadow_cars,k.grid.w,shadow_cars_alpha);\n"
"  if(car.type!=intersection_type::none) {\n"
"   const device PathCarPrimitive &m=*(const device PathCarPrimitive *)car.primitive_data;\n"
"   const device PathCar &t=scene.cars[car.instance_id];\n"
"   float3 color=bounce_unpack(m.albedo);\n"
"   if(k.surface.y)color=pt_sample(scene.car_materials[car.instance_id],\n"
"      pt_uv(m.opacity.uv[0],m.opacity.uv[1],m.opacity.uv[2],car.triangle_barycentric_coord),color,car.distance);\n"
"   return {car.distance,bounce_transform_normal(t.x,t.y,t.z,m.normal),color,car.instance_id+1u};\n"
"  }\n"
" }\n"
" if(world.type!=intersection_type::none) {\n"
"  const device BounceInstance &instance=scene.instances[world.instance_id];\n"
"  uint geometry=instance.geometry.x+world.geometry_id; BounceGeometry g=scene.geometry[geometry];\n"
"  uint primitive=g.normal+world.primitive_id; float3 color=bounce_unpack(g.albedo);\n"
"  if(k.surface.y) {\n"
"   PathUV uv=scene.world_uv[primitive];\n"
"   color=pt_sample(scene.world_materials[geometry],\n"
"       pt_uv(float2(uv.uv[0]),float2(uv.uv[1]),float2(uv.uv[2]),world.triangle_barycentric_coord),color,world.distance);\n"
"  }\n"
"  return {world.distance,bounce_normal(instance,scene.normals[primitive]),color,0x80000000u|world.instance_id};\n"
" }\n"
" return {};\n"
"}\n"
"static float3 pt_radiance(ray r,PathHit hit,uint seed,const device PathLamp *lamps,\n"
" const device ushort4 *cells,constant PathFrame &k,RT_SHADOW_PARAMS) {\n"
" if(!hit.id)return pt_sky(r.direction,k);\n"
" float3 n=all(isfinite(hit.normal))?hit.normal:-r.direction;\n"
" if(dot(n,r.direction)>0.f)n=-n;\n"
" float3 p=r.origin+r.direction*hit.distance;\n"
" LampSample lamp=pt_lamp(p,n,k,lamps,cells);\n"
" float sun_weight=max(0.f,dot(n,k.sun.xyz))*max(k.sunlight.x,max(k.sunlight.y,k.sunlight.z));\n"
" float lamp_weight=max(lamp.radiance.x,max(lamp.radiance.y,lamp.radiance.z));\n"
" float probability=lamp_weight/max(sun_weight+lamp_weight,1e-6f);\n"
" float3 light=0;\n"
" if(lamp_weight>0.f && pt_rand(seed+3)<probability)\n"
"  light=pt_lamp_light(p,n,lamp,k,RT_SHADOW_ARGS)/max(probability,1e-6f);\n"
" else if(sun_weight>0.f) {\n"
"  float2 sample=float2(pt_rand(seed+4),pt_rand(seed+5));\n"
"  float3 d=normalize(k.sun.xyz+pt_disk(k.sun.xyz,sample,.014f));\n"
"  light=pt_sun(p,n,d,k,RT_SHADOW_ARGS)/max(1.f-probability,1e-6f);\n"
" }\n"
" return hit.albedo*light+lamp.emission;\n"
"}\n"
"static half4 pt_history(half3 radiance,uint2 pixel,uint2 size,uint2 material,float2 motion,float4 old,\n"
" texture2d<half,access::read> history,texture2d<uint,access::read> guide) {\n"
" half4 current=half4(radiance,1);\n"
" float2 previous=round(float2(pixel)+motion);\n"
" if(!all(isfinite(previous)) || any(previous<0.f) || any(previous>=float2(size)) || old.w<=0.f)return current;\n"
" uint2 match=guide.read(uint2(previous)).xy;\n"
" float depth=old.z/old.w;\n"
" // As perspective depth approaches 1, tighten the tolerance in depth-buffer units.\n"
" if(!(depth>=0.f && depth<1.f) || abs(as_type<float>(match.y)-depth)>.003f*(1.f-depth))return current;\n"
" if((match.x>>16)!=(material.x>>16) || dot(gb_normal(uint2(match.x,0)),gb_normal(material))<.99f)return current;\n"
" half4 prior=history.read(uint2(previous));\n"
" float count=min(float(prior.a)+1.f,gb_is_car(material)?8.f:24.f);\n"
" return half4(half3(mix(float3(prior.rgb),float3(radiance),1.f/count)),half(count));\n"
"}\n"
"kernel void path_trace(constant PathFrame &k [[buffer(1)]],\n"
" const device BounceInstance *instances [[buffer(2)]],const device BounceGeometry *geometry [[buffer(3)]],\n"
" const device uint *normals [[buffer(4)]],const device PathCar *car_instances [[buffer(5)]],\n"
" const device PathLamp *lamps [[buffer(6)]],const device ushort4 *cells [[buffer(7)]],\n"
" device float4 *mean [[buffer(8)]],constant uint &reset [[buffer(9)]],RT_SHADOW_BINDINGS,\n"
" const device PathMaterial *world_materials [[buffer(15)]],const device PathUV *world_uv [[buffer(16)]],\n"
" const device PathMaterial *car_materials [[buffer(17)]],\n"
"#if PT_LIGHTING_CAPTURE\n"
" device half4 *lighting [[buffer(18)]],\n"
"#endif\n"
" depth2d<float,access::read> depth [[texture(0)]],texture2d<uint,access::read> gb [[texture(1)]],\n"
" texture2d<half,access::read> raster [[texture(2)]],texture2d<half,access::write> color [[texture(3)]],\n"
" texture2d<half,access::write> normal [[texture(4)]],texture2d<half,access::write> motion [[texture(5)]],\n"
" texture2d<half,access::write> diffuse [[texture(6)]],texture2d<half,access::write> specular [[texture(7)]],\n"
" texture2d<half,access::write> roughness [[texture(8)]],texture2d<half,access::write> direct [[texture(9)]],\n"
" texture2d<half,access::read> history [[texture(10)]],texture2d<half,access::write> next_history [[texture(11)]],\n"
" texture2d<uint,access::read> guide [[texture(12)]],texture2d<uint,access::write> next_guide [[texture(13)]],\n"
" texture2d<uint,access::write> hit_ids [[texture(14)]],\n"
" uint2 p [[thread_position_in_grid]]) {\n"
" uint2 size=uint2(color.get_width(),color.get_height()); if(any(p>=size))return;\n"
" uint2 input_pixel=p*PT_INPUT_SCALE+PT_INPUT_SCALE/2;\n"
" uint i=p.y*size.x+p.x; uint seed=pt_hash(i^pt_hash(k.grid.x));\n"
" float2 uv=(float2(p)+.5f)/float2(size);\n"
" float2 clip=uv*float2(2,-2)+float2(-1,1);\n"
" float d=depth.read(input_pixel); uint2 v=gb.read(input_pixel).xy;\n"
" uint material=k.surface.y ? min((v.x>>24)&7u,PT_RASTER) : 0u;\n"
" bool glass=material==PT_GLASS;\n"
" if(glass)d=float(v.y>>10)/4194303.f;\n"
" float4 clip_position=float4(clip,d,1);\n"
" float4 h=k.inverse*clip_position; float3 x=h.xyz/h.w;\n"
" float3 n=float3(0,0,1),albedo=1;\n"
" half4 stable=half4(raster.read(input_pixel).rgb,0);\n"
" half3 indirect=0,reference_indirect=0;\n"
" float3 spec=0; float material_roughness=1.f; uint2 ids=0;\n"
" float3 sun=0,local=0,emission=0;\n"
" float4 old=k.clip_to_previous*clip_position;\n"
" float2 mv=0;\n"
" bool primary=d<1.f && isfinite(d) && gb_class(v) && all(isfinite(x));\n"
" if(primary && material!=PT_RASTER) {\n"
"  n=normalize((transpose(k.view)*float4(gb_normal(v),0)).xyz);\n"
"  float4 near=k.inverse*float4(clip,0,1);\n"
"  float3 view_ray=normalize(near.xyz/near.w-x);\n"
"  if(dot(n,view_ray)<0.f)n=-n;\n"
"  uint green=v.x>>24; if(k.surface.y)green=(green&248u)|(green>>5);\n"
"  albedo=pt_delight(max(.02f,float3((v.x>>16)&255u,green,v.y&255u)/255.f),material);\n"
"  PathScene scene={instances,geometry,normals,car_instances,world_materials,car_materials,world_uv};\n"
"  LampSample lamp=pt_lamp(x,n,k,lamps,cells);\n"
"  sun=pt_sun(x,n,k.sun.xyz,k,RT_SHADOW_ARGS);\n"
"  local=pt_lamp_light(x,n,lamp,k,RT_SHADOW_ARGS); emission=lamp.emission;\n"
"  PathFinish finish=pt_finish[material];\n"
"  if(material==PT_ROAD) {\n"
"   finish.strength*=k.surface.x; finish.roughness=mix(.95f,finish.roughness,k.surface.x);\n"
"  }\n"
"  material_roughness=finish.roughness;\n"
"  float3 reflected=0;\n"
"  if(finish.strength>.001f) {\n"
"   float grazing=1.f-saturate(dot(n,view_ray));\n"
"   float fresnel=mix(finish.reflectance,1.f,grazing*grazing*grazing*grazing*grazing);\n"
"   spec=finish.strength*fresnel;\n"
"   float3 axis=reflect(-view_ray,n);\n"
"   float2 gloss_sample=pt_sequence(i^0x59c7b5u,k.grid.x);\n"
"   float3 l=normalize(axis+pt_disk(axis,gloss_sample,finish.roughness*finish.roughness));\n"
"   ray glossy=pt_ray(x+.02f*n,dot(l,n)>0.f?l:axis,100.f);\n"
"   PathHit hit=pt_hit(glossy,scene,k,RT_SHADOW_ARGS,k.surface.z!=0.f); ids.y=hit.id;\n"
"   reflected=spec*pt_radiance(glossy,hit,seed^0x15f7a42du,lamps,cells,k,RT_SHADOW_ARGS);\n"
"  }\n"
"  float3 transmitted=0;\n"
"  if(glass) {\n"
"   ray through=pt_ray(x-.035f*n,-view_ray,60.f);\n"
"   PathHit inside=pt_hit(through,scene,k,RT_SHADOW_ARGS);\n"
"   float3 transmission=pt_radiance(through,inside,i,lamps,cells,k,RT_SHADOW_ARGS);\n"
"   transmitted=.55f*albedo*(1.f-spec)*transmission;\n"
"  }\n"
"  albedo*=(glass?.035f:1.f)*(1.f-spec);\n"
"  stable=half4(half3(albedo*(sun+local)+transmitted+emission),1);\n"
"  float2 sample=pt_sequence(i,k.grid.x);\n"
"  float3 origin=x+.035f*n;\n"
"  ray first=pt_ray(origin,pt_cosine(n,sample),80.f);\n"
"  // Pair opposite azimuths and complementary radial halves.\n"
"  ray second=pt_ray(origin,pt_cosine(n,fract(sample+.5f)),80.f);\n"
"  float3 a=pt_radiance(first,pt_hit(first,scene,k,RT_SHADOW_ARGS),seed,lamps,cells,k,RT_SHADOW_ARGS);\n"
"  float3 b=pt_radiance(second,pt_hit(second,scene,k,RT_SHADOW_ARGS),seed^0x9e3779b9u,lamps,cells,k,RT_SHADOW_ARGS);\n"
"  indirect=half3(albedo*(.5f*(a+b))+reflected);\n"
"  reference_indirect=half3(albedo*a+reflected);\n"
"  if(k.surface.w==1.f && gb_is_car(v)) {\n"
"   intersector<triangle_data,instancing> q; q.assume_geometry_type(geometry_type::triangle);\n"
"   float3 start=near.xyz/near.w; ray primary=pt_ray(start,-view_ray,length(start-x)+.5f);\n"
"   auto car=q.intersect(primary,shadow_cars,k.grid.w,shadow_cars_alpha);\n"
"   if(car.type!=intersection_type::none)ids.x=car.instance_id+1u;\n"
"  }\n"
" }\n"
" if(primary && material==PT_RASTER && k.lamp_origin.z!=0.f) {\n"
"  n=normalize((transpose(k.view)*float4(gb_normal(v),0)).xyz);\n"
"  float4 near=k.inverse*float4(clip,0,1);\n"
"  if(dot(n,near.xyz/near.w-x)<0.f)n=-n;\n"
"  LampSample lamp=pt_lamp(x,n,k,lamps,cells);\n"
"  float3 input=float3(stable.rgb);\n"
"  local=pt_forward_lamp(input,pt_lamp_light(x,n,lamp,k,RT_SHADOW_ARGS));\n"
"  stable.rgb=half3(input+local);\n"
" }\n"
" if(!glass && gb_has_motion(v)) mv=gb_motion(v)/float(PT_INPUT_SCALE);\n"
" else if(d<1.f && all(isfinite(old)) && old.w>0.f)\n"
"  mv=(old.xy/old.w*float2(.5f,-.5f)+.5f-uv)*float2(size);\n"
" half4 accumulated=half4(indirect,stable.a);\n"
" if(!reset && stable.a>0)accumulated=pt_history(indirect,p,size,v,mv,old,history,guide);\n"
" next_history.write(accumulated,p); next_guide.write(uint4(v.x,as_type<uint>(d),0,0),p);\n"
" color.write(half4(indirect,1),p); direct.write(stable,p); normal.write(half4(half3(n),1),p);\n"
" motion.write(half4(half2(mv),0,0),p); diffuse.write(half4(half3(albedo),1),p);\n"
" specular.write(half4(half3(spec),0),p); roughness.write(half4(half(material_roughness)),p);\n"
" if(k.surface.w==1.f)hit_ids.write(uint4(ids,0,0),p);\n"
"#if PT_LIGHTING_CAPTURE\n"
" if(k.surface.w==2.f) {\n"
"  device half4 *row=lighting+PT_LIGHTING_CHANNELS*i;\n"
"  row[0]=half4(half3(albedo),half(material));\n"
"  row[1]=half4(raster.read(input_pixel).rgb,half(gb_class(v)));\n"
"  row[2]=half4(half3(n),half(x.z));\n"
"  row[3]=half4(half3(albedo*sun),stable.a);\n"
"  row[4]=half4(half3(albedo*local),half(k.surface.x));\n"
"  row[5]=half4(half3(emission),0);\n"
"  row[6]=half4(accumulated.rgb,accumulated.a);\n"
" }\n"
"#endif\n"
" if(k.grid.y>0u && k.grid.y<=PT_REFERENCE) {\n"
"  // Accumulate one path per held frame for a 256-spp reference.\n"
"  float4 sample=float4(float3(stable.rgb)+float3(reference_indirect),1);\n"
"  mean[i]=k.grid.y==1u?sample:mix(mean[i],sample,1.f/float(k.grid.y));\n"
" }\n"
"}\n"
"vertex float4 path_fullscreen(uint i [[vertex_id]]) {\n"
" return float4(float2((i<<1)&2,i&2)*float2(2,-2)+float2(-1,1),0,1);\n"
"}\n"
"struct PathDepth { float z [[depth(any)]]; };\n"
"fragment PathDepth path_depth(float4 p [[position]],depth2d<float,access::read> input [[texture(0)]]) {\n"
" return {input.read(uint2(p.xy)*PT_INPUT_SCALE+PT_INPUT_SCALE/2)};\n"
"}\n"
"static float3 pt_mean(const device float4 *mean,float2 uv,uint2 size) {\n"
" float2 p=clamp(uv*float2(size)-.5f,0.f,float2(size-1));\n"
" uint2 a=uint2(p), b=min(a+1u,size-1u); float2 w=fract(p);\n"
" return mix(mix(mean[a.y*size.x+a.x].xyz,mean[a.y*size.x+b.x].xyz,w.x),\n"
"            mix(mean[b.y*size.x+a.x].xyz,mean[b.y*size.x+b.x].xyz,w.x),w.y);\n"
"}\n"
"kernel void path_compose(texture2d<half,access::read> denoised [[texture(0)]],\n"
" texture2d<half> raster [[texture(1)]],texture2d<half,access::write> output [[texture(2)]],\n"
" texture2d<half> direct [[texture(3)]],texture2d<half> history [[texture(4)]],\n"
" const device float4 *mean [[buffer(0)]],constant uint &reference [[buffer(1)]],\n"
" uint2 p [[thread_position_in_grid]]) {\n"
" uint2 size=uint2(output.get_width(),output.get_height()); if(any(p>=size))return;\n"
" constexpr sampler s(coord::normalized,filter::linear);\n"
" float2 uv=(float2(p)+.5f)/float2(size);\n"
" half4 stable=direct.sample(s,uv);\n"
" half3 rgb=stable.rgb;\n"
" if(stable.a>0) {\n"
"  half4 accumulated=history.sample(s,uv);\n"
"  // Keep MetalFX dominant until the reprojected average has enough samples.\n"
"  half weight=half(.8f)*saturate((accumulated.a-half(3))*half(1.f/12.f));\n"
"  rgb+=mix(denoised.read(p).rgb,accumulated.rgb,weight);\n"
" }\n"
" if(reference)rgb=half3(pt_mean(mean,uv,uint2(direct.get_width(),direct.get_height())));\n"
" output.write(half4(rgb,raster.sample(s,uv).a),p);\n"
"}\n"
"kernel void path_error(texture2d<half,access::read> denoised [[texture(0)]],texture2d<half> raw [[texture(1)]],\n"
" texture2d<half> direct [[texture(2)]],\n"
" const device float4 *mean [[buffer(0)]],device float4 *sums [[buffer(1)]],\n"
" uint i [[thread_position_in_grid]],uint lane [[thread_index_in_simdgroup]],uint width [[threads_per_simdgroup]]) {\n"
" constexpr sampler s(coord::normalized,filter::linear);\n"
" uint2 hi=uint2(denoised.get_width(),denoised.get_height()),lo=uint2(raw.get_width(),raw.get_height());\n"
" const float3 luma=float3(.2126f,.7152f,.0722f); float3 sum=0;\n"
" for(uint j=i;j<hi.x*hi.y;j+=PT_ERROR_LANES) {\n"
"  uint2 p=uint2(j%hi.x,j/hi.x); float2 uv=(float2(p)+.5f)/float2(hi);\n"
"  float a=dot(luma,pt_mean(mean,uv,lo));\n"
"  float b=dot(luma,float3(denoised.read(p).rgb))-a;\n"
"  float c=dot(luma,float3(raw.sample(s,uv).rgb)+float3(direct.sample(s,uv).rgb))-a;\n"
"  sum+=float3(a*a,b*b,c*c);\n"
" }\n"
" float3 reduced=float3(simd_sum(sum.x),simd_sum(sum.y),simd_sum(sum.z));\n"
" if(lane==0u)sums[i/width]=float4(reduced,0);\n"
"}\n";

static id<MTLFXTemporalDenoisedScaler> scaler;
static id<MTLTexture> textures[PATH_TEXTURES];
static id<MTLComputePipelineState> trace_pso, compose_pso, error_pso;
static id<MTLRenderPipelineState> depth_pso;
static id<MTLDepthStencilState> depth_state;
static id<MTLFunction> cutout;
static id<MTLBuffer> mean, placeholder, lamps_buffer, cell_buffer;
static id<MTLTexture> hit_ids, discard_ids;
static NSArray *filter_atlases, *filters;
static unsigned init_state;
static unsigned gpu_failed;
static BOOL held;
static unsigned held_frames;
static uint64_t held_at_frame;
static simd_float4x4 held_camera;
static simd_float2 lamp_origin;

// F10 rows: whether this Mac can show the ray-tracing rows (M3 or later) and the path-tracing row (also macOS 26 and the MetalFX denoiser).
int rt_menu_ray_tracing(void) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    return device && rt_scene_supported(device) && device.supportsRaytracingFromRender;
}
int rt_menu_path_tracing(void) {
    if (@available(macOS 26.0,*)) {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        return rt_menu_ray_tracing() && [MTLFXTemporalDenoisedScalerDescriptor supportsDevice:device];
    }
    return 0;
}

int rt_path_requested(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *value = getenv("NFS_PATH_TRACE");
        enabled = value && (!strcmp(value,"on") || !strcmp(value,"1"));
    }
    return enabled;
}

enum { PATH_LIVE, PATH_PT2, PATH_HITS, PATH_OMIT_CARS, PATH_LIGHTING };
static unsigned path_control(void) {
    static int control = -1;
    if (control < 0) {
        const char *value = diag_on ? getenv("BOOT_DIAG_PT_CONTROL") : NULL;
        control = !value ? PATH_LIVE : !strcmp(value,"pt2") ? PATH_PT2 :
            !strcmp(value,"hits") ? PATH_HITS : !strcmp(value,"omit-cars") ? PATH_OMIT_CARS :
            !strcmp(value,"lighting") ? PATH_LIGHTING : PATH_LIVE;
    }
    return (unsigned)control;
}

int rt_path_materials(void) {
    return rt_path_requested() && path_control() != PATH_PT2;
}

static float path_hold_time(void) {
    if (!diag_on) return -1;
    static BOOL read;
    static float at = -1;
    if (!read) {
        read = YES;
        const char *value = getenv("BOOT_DIAG_PT_HOLD");
        if (value) {
            char *end;
            float seconds = strtof(value,&end);
            if (end != value && !*end && isfinite(seconds) && seconds > 0) at = seconds;
        }
    }
    return at;
}

int rt_path_hold(void) {
    float at = path_hold_time();
    if (at < 0 || M32(PATH_FLOW) != 6) return 0;
    float now = MF32(PATH_SIM_TIME);
    if (!held && now >= at) {
        held = YES;
        held_at_frame = dev.frames;
        diag_event("pt2 hold sim=%.6f frame=%llu",now,(unsigned long long)dev.frames);
    }
    if (held && dev.frames == held_at_frame+8) {
        diag_shot_request(dev.frames+1);
        fprintf(stderr,"pt2 still off frame=%llu sim=%.6f\n",(unsigned long long)dev.frames+1,now);
    }
    return held;
}

static id<MTLTexture> path_texture(MTLPixelFormat format, MTLTextureUsage usage, BOOL full) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
        width:RT_PATH_WIDTH*(full?2:1) height:RT_PATH_HEIGHT*(full?2:1) mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = usage;
    return [mtl newTextureWithDescriptor:d];
}

static BOOL path_build(void) {
    if (@available(macOS 26.0,*)) {
        if (![MTLFXTemporalDenoisedScalerDescriptor supportsDevice:mtl]) return NO;
        MTLFXTemporalDenoisedScalerDescriptor *d = [MTLFXTemporalDenoisedScalerDescriptor new];
        d.inputWidth = RT_PATH_WIDTH; d.inputHeight = RT_PATH_HEIGHT;
        d.outputWidth = 2*RT_PATH_WIDTH; d.outputHeight = 2*RT_PATH_HEIGHT;
        d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRGBA16Float;
        d.depthTextureFormat = MTLPixelFormatDepth32Float;
        d.normalTextureFormat = MTLPixelFormatRGBA16Float;
        d.motionTextureFormat = MTLPixelFormatRG16Float;
        d.diffuseAlbedoTextureFormat = d.specularAlbedoTextureFormat = MTLPixelFormatRGBA8Unorm;
        d.roughnessTextureFormat = MTLPixelFormatR16Float;
        scaler = [d newTemporalDenoisedScalerWithDevice:mtl];
        if (!scaler) return NO;
        MTLTextureUsage write = MTLTextureUsageShaderWrite;
        textures[PATH_RADIANCE] = path_texture(d.colorTextureFormat,write | MTLTextureUsageShaderRead | scaler.colorTextureUsage,NO);
        textures[PATH_NORMAL] = path_texture(d.normalTextureFormat,write | scaler.normalTextureUsage,NO);
        textures[PATH_MOTION] = path_texture(d.motionTextureFormat,write | scaler.motionTextureUsage,NO);
        textures[PATH_ALBEDO] = path_texture(d.diffuseAlbedoTextureFormat,write | scaler.diffuseAlbedoTextureUsage,NO);
        textures[PATH_SPECULAR] = path_texture(d.specularAlbedoTextureFormat,write | scaler.specularAlbedoTextureUsage,NO);
        textures[PATH_ROUGHNESS] = path_texture(d.roughnessTextureFormat,write | scaler.roughnessTextureUsage,NO);
        textures[PATH_DIRECT] = path_texture(d.colorTextureFormat,write | MTLTextureUsageShaderRead,NO);
        textures[PATH_DEPTH] = path_texture(d.depthTextureFormat,MTLTextureUsageRenderTarget | scaler.depthTextureUsage,NO);
        textures[PATH_DENOISED] = path_texture(d.outputTextureFormat,MTLTextureUsageShaderRead | scaler.outputTextureUsage,YES);
        textures[PATH_RESULT] = path_texture(d.outputTextureFormat,write | MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget,YES);
        for (unsigned i=0;i<2;++i) {
            MTLTextureUsage history = write | MTLTextureUsageShaderRead;
            textures[PATH_HISTORY_0+i] = path_texture(MTLPixelFormatRGBA16Float,history,NO);
            textures[PATH_GUIDE_0+i] = path_texture(MTLPixelFormatRG32Uint,history,NO);
        }
        for (unsigned i=0;i<PATH_TEXTURES;++i) if (!textures[i]) return NO;
        scaler.colorTexture = textures[PATH_RADIANCE];
        scaler.normalTexture = textures[PATH_NORMAL];
        scaler.motionTexture = textures[PATH_MOTION];
        scaler.diffuseAlbedoTexture = textures[PATH_ALBEDO];
        scaler.specularAlbedoTexture = textures[PATH_SPECULAR];
        scaler.roughnessTexture = textures[PATH_ROUGHNESS];
        scaler.depthTexture = textures[PATH_DEPTH];
        scaler.outputTexture = textures[PATH_DENOISED];
        scaler.motionVectorScaleX = scaler.motionVectorScaleY = 1;
        scaler.depthReversed = NO;
        scaler.preExposure = 1;
    } else {
        return NO;
    }

    NSString *source = [NSString stringWithFormat:
        @"#define GB_COMPACT 0\n#define PT_LAMP_SIDE %d\n#define PT_LAMP_STEP %d\n"
         "#define PT_REFERENCE %d\n#define PT_ERROR_LANES %d\n#define PT_INPUT_SCALE %du\n"
         "#define PT_LIGHTING_CAPTURE %d\n#define PT_LIGHTING_CHANNELS %du\n"
         "#define PT_LAMP_KNEE %.6ff\n#define PT_LAMP_CODE_GAIN %.6ff\n"
         "#define PT_GLASS %du\n#define PT_ROAD %du\n#define PT_PRELIT %du\n#define PT_RASTER %du\n"
         "#define PT_TEXTURED %du\n#define PT_WRAP_U %du\n#define PT_WRAP_V %du\n%s%s%s%s",
        LAMP_SIDE,LAMP_STEP,REFERENCE_SAMPLES,ERROR_GROUPS*ERROR_THREADS,PATH_INPUT_SCALE,
        path_control()==PATH_LIGHTING,PATH_LIGHTING_CHANNELS,
        (double)NIGHT_LIGHT_KNEE,(double)HL_ROAD_CODE_GAIN,
        RT_PATH_GLASS,RT_PATH_ROAD,RT_PATH_PRELIT,RT_PATH_RASTER,RT_PATH_TEXTURED,RT_PATH_WRAP_U,RT_PATH_WRAP_V,
        rt_shadow_msl,RT_OPACITY_INTERSECTION_MSL,GBUFFER_READ_MSL,path_msl];
    NSError *error = nil;
    id<MTLLibrary> lib = pipeline_library_source(source,"diffuse path tracing",&error);
    cutout = [lib newFunctionWithName:@"world_cutout"];
    if (lib && cutout) {
        MTLComputePipelineDescriptor *trace = [MTLComputePipelineDescriptor new];
        trace.computeFunction = [lib newFunctionWithName:@"path_trace"];
        trace.label = @"Diffuse path tracing";
        trace.linkedFunctions = [MTLLinkedFunctions new];
        trace.linkedFunctions.functions = @[cutout];
        trace_pso = [mtl newComputePipelineStateWithDescriptor:trace options:0 reflection:nil error:&error];
        if (trace_pso) compose_pso = [mtl newComputePipelineStateWithFunction:[lib newFunctionWithName:@"path_compose"] error:&error];
        if (compose_pso) error_pso = [mtl newComputePipelineStateWithFunction:[lib newFunctionWithName:@"path_error"] error:&error];
        if (error_pso) {
            MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [lib newFunctionWithName:@"path_fullscreen"];
            d.fragmentFunction = [lib newFunctionWithName:@"path_depth"];
            d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
            depth_pso = [mtl newRenderPipelineStateWithDescriptor:d error:&error];
        }
    }
    if (!depth_pso || ERROR_THREADS%error_pso.threadExecutionWidth) {
        fprintf(stderr,"boot: path tracing pipeline: %s\n",error.localizedDescription.UTF8String ?: "missing Metal pipeline");
        return NO;
    }
    MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new];
    dd.depthCompareFunction = MTLCompareFunctionAlways;
    dd.depthWriteEnabled = YES;
    depth_state = [mtl newDepthStencilStateWithDescriptor:dd];
    placeholder = [mtl newBufferWithLength:sizeof(PathLamp) options:MTLResourceStorageModeShared];
    MTLTextureDescriptor *ids = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRG32Uint
        width:1 height:1 mipmapped:NO];
    ids.usage = MTLTextureUsageShaderWrite;
    discard_ids = [mtl newTextureWithDescriptor:ids];
    return depth_state && placeholder && discard_ids;
}

int rt_path_ready(void) {
    if (!rt_path_requested() || !rt_scene_supported(mtl) ||
#if NFS_GAME == NFS_GAME_MW
        !daynight_bounce_live() ||
#endif
        __atomic_load_n(&gpu_failed,__ATOMIC_RELAXED)) return 0;
    unsigned state = __atomic_load_n(&init_state,__ATOMIC_ACQUIRE);
    if (state) {
        // The proof opens with a held raster shot at the same pose and exposure.
        if (path_hold_time() >= 0 && (!held || dev.frames <= held_at_frame+8)) return 0;
        return state == 2 && (!rt_path_materials() || rt_world_path_materials());
    }
    __atomic_store_n(&init_state,1,__ATOMIC_RELEASE);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        BOOL ok = path_build();
        fprintf(stderr,"boot: path tracing %s\n",ok?"ready":"unavailable");
        __atomic_store_n(&init_state,ok?2:3,__ATOMIC_RELEASE);
    });
    return 0;
}

#if NFS_GAME == NFS_GAME_PRIVATE
typedef struct {
    NSMutableData *__unsafe_unretained rows;
    simd_float2 origin;
} PathLampCollector;

static void path_lamp_carbon(void *context,const RTBounceEmitter *lamp) {
    PathLampCollector *collector = context;
    float radius = lamp->position[3], inner = lamp->rgb[3];
    simd_float2 local = (simd_float2){lamp->position[0],lamp->position[1]}-collector->origin;
    if (collector->rows.length/sizeof(PathLamp) >= UINT16_MAX ||
        simd_any(local < -radius) || simd_any(local > LAMP_SIDE*LAMP_STEP+radius)) return;
    simd_float3 rgb = (simd_float3){lamp->rgb[0],lamp->rgb[1],lamp->rgb[2]}/(float)M_PI;
    if (inner < 0) rgb *= (simd_float3){1,.65f,.15f};
    PathLamp p = {
        .position={lamp->position[0],lamp->position[1],lamp->position[2],radius*radius},
        .color={rgb.x,rgb.y,rgb.z,inner},
        .shape={lamp->shape[0],0,0,0},
        .emission={fminf(8,4*rgb.x),fminf(8,4*rgb.y),fminf(8,4*rgb.z),.45f*.45f}
    };
    [collector->rows appendBytes:&p length:sizeof p];
}
#endif

static BOOL path_lamps(PathFrame *f,simd_float2 eye) {
#if NFS_GAME == NFS_GAME_MW
    float strength = daynight_headlight_scale()*daynight_lamp_level()/NIGHT_LIGHT_ILLUMINANCE_DIVISOR;
    if (strength <= .0001f) return YES;
#endif
    simd_float2 origin = {floorf(eye.x/LAMP_STEP)*LAMP_STEP-(LAMP_SIDE*LAMP_STEP/2),
                          floorf(eye.y/LAMP_STEP)*LAMP_STEP-(LAMP_SIDE*LAMP_STEP/2)};
    f->lamp_origin = (simd_float4){origin.x,origin.y,1,0};
#if NFS_GAME == NFS_GAME_MW
    unsigned count;
    const NightLamp *list = night_lamps_current(&count);
    if (!count) {
        f->lamp_origin.z = 0;
        return YES;
    }
    NSUInteger length = (MIN(count,UINT16_MAX-1u)+1)*sizeof(PathLamp);
    id<MTLBuffer> lamps = [mtl newBufferWithLength:length options:MTLResourceStorageModeShared];
    if (!lamps) return NO;
    PathLamp *packed = lamps.contents;
    float white[3];
    lighting_colour_white(NIGHT_LAMP_WARM_K,white);
    unsigned live = 0;
    for (unsigned i=0;i<count && live<UINT16_MAX-1u;++i) {
        const NightLamp *l = &list[i];
        simd_float2 relative = (simd_float2){l->position[0],l->position[1]}-origin;
        if (simd_any(relative < -l->radius) || simd_any(relative > LAMP_SIDE*LAMP_STEP+l->radius)) continue;
        float luma = lighting_colour_luminance(l->rgb);
        float light = luma*strength/M_PI;
        if (light <= 0) continue;
        PathLamp p = {
            .position={l->position[0],l->position[1],l->position[2],l->radius*l->radius},
            .color={light*white[0],light*white[1],light*white[2],luma},
            .shape={night_lamp_gain(l),night_lamp_soft(l),0,l->gain<=0}
        };
        memcpy((char *)&p.shape+2*sizeof(float), &l->fixture, sizeof l->fixture);
        // Type 13 flares are warm bulbs. Auxiliary scenery lights supply their
        // own RGB, so coloured signs and tunnel fixtures keep their tint.
        if (l->gain > 0) {
            float peak = fmaxf(l->rgb[0],fmaxf(l->rgb[1],l->rgb[2]));
            float emission = fminf(8.f,4.f*light)/fmaxf(peak,.001f);
            p.emission = (simd_float4){emission*l->rgb[0],emission*l->rgb[1],emission*l->rgb[2],.45f*.45f};
        } else {
            p.emission = (simd_float4){fminf(8.f,5.f*light)*white[0],fminf(8.f,5.f*light)*white[1],
                fminf(8.f,5.f*light)*white[2],.72f*.72f};
        }
        packed[++live] = p;
    }
#else
    __attribute__((objc_precise_lifetime)) NSMutableData *rows = [NSMutableData dataWithLength:sizeof(PathLamp)];
    PathLampCollector collector = {.rows=rows,.origin=origin};
    carbon_bounce_lamps(path_lamp_carbon,&collector);
    unsigned live = (unsigned)(rows.length/sizeof(PathLamp))-1;
    const PathLamp *packed = rows.bytes;
#endif
    if (!live) {
        f->lamp_origin.z = 0;
        return YES;
    }
    // A static 2D grid selects four nearby emitters. The shader resolves the
    // nearest facing one in 3D, then uses the existing fixture-aware shadow.
    if (cell_buffer && lamps_buffer && simd_all(origin == lamp_origin) &&
        lamps_buffer.length == (live+1)*sizeof(PathLamp) &&
        !memcmp((const PathLamp *)lamps_buffer.contents+1,packed+1,live*sizeof(PathLamp))) return YES;
    id<MTLBuffer> cells = [mtl newBufferWithLength:LAMP_SIDE*LAMP_SIDE*sizeof(simd_ushort4) options:MTLResourceStorageModeShared];
    if (!cells) return NO;
    simd_ushort4 *indices = cells.contents;
    float distance[LAMP_SIDE*LAMP_SIDE][4];
    for (unsigned i=0;i<LAMP_SIDE*LAMP_SIDE;++i)
        for (unsigned j=0;j<4;++j) distance[i][j] = INFINITY;
    for (unsigned i=1;i<=live;++i) {
        const PathLamp *l = &packed[i];
        simd_float2 local = (l->position.xy-origin)/LAMP_STEP;
        float radius = sqrtf(l->position.w)/LAMP_STEP+1;
        simd_int2 lo = {MAX(0,(int)floorf(local.x-radius)),MAX(0,(int)floorf(local.y-radius))};
        simd_int2 hi = {MIN(LAMP_SIDE-1,(int)floorf(local.x+radius)),MIN(LAMP_SIDE-1,(int)floorf(local.y+radius))};
        for (int y=lo.y;y<=hi.y;++y) for (int x=lo.x;x<=hi.x;++x) {
            unsigned cell = (unsigned)y*LAMP_SIDE+(unsigned)x;
            simd_float2 delta = (simd_float2){x+.5f,y+.5f}-local;
            float d2 = simd_length_squared(delta);
            for (unsigned j=0;j<4;++j) if (d2<distance[cell][j]) {
                for (unsigned k=3;k>j;--k) {
                    distance[cell][k] = distance[cell][k-1];
                    indices[cell][k] = indices[cell][k-1];
                }
                distance[cell][j] = d2;
                indices[cell][j] = (uint16_t)i;
                break;
            }
        }
    }
    // Retain only the populated range for comparisons across frames.
    lamps_buffer = [mtl newBufferWithBytes:packed length:(live+1)*sizeof(PathLamp) options:MTLResourceStorageModeShared];
    cell_buffer = cells;
    lamp_origin = origin;
    return lamps_buffer != nil;
}

static BOOL path_filters(id<MTLBuffer> world, id<MTLBuffer> cars) {
    if (filters && filter_atlases[0] == world && filter_atlases[1] == cars) return YES;
    id<MTLIntersectionFunctionTable> a = rt_scene_probe_filters(trace_pso,cutout,world);
    id<MTLIntersectionFunctionTable> b = world == cars ? a : rt_scene_probe_filters(trace_pso,cutout,cars);
    if (!a || !b) return NO;
    filter_atlases = @[world,cars];
    filters = @[a,b];
    return YES;
}

static void path_reside(id<MTLComputeCommandEncoder> enc,NSArray *resources) {
    id<MTLResource> __unsafe_unretained batch[256];
    for (NSUInteger i=0; i<resources.count; i+=256) {
        NSUInteger n=MIN(resources.count-i,256);
        [resources getObjects:(id __unsafe_unretained *)batch range:NSMakeRange(i,n)];
        [enc useResources:batch count:n usage:MTLResourceUsageRead];
    }
}

enum { SCENE_RASTER, SCENE_DEPTH, SCENE_SURFACE, SCENE_WORLD, SCENE_CARS, SCENE_MATERIALS,
       SCENE_TRANSFORMS, SCENE_WORLD_CHILDREN, SCENE_CAR_CHILDREN, SCENE_FILTERS, SCENE_ATLASES,
       SCENE_LAMPS, SCENE_CELLS, SCENE_MEAN, SCENE_PASS, SCENE_PATH_WORLD, SCENE_PATH_CARS, SCENE_OWNERS,
       SCENE_LIGHTING };

typedef struct {
    PathFrame frame;
    uint64_t serial;
    BOOL reset;
} PathEncode;

static void path_error(id<MTLCommandBuffer> cb,id<MTLBuffer> reference,uint64_t serial) {
    NSUInteger count = ERROR_GROUPS*ERROR_THREADS/error_pso.threadExecutionWidth;
    id<MTLBuffer> sums = [mtl newBufferWithLength:count*sizeof(simd_float4) options:MTLResourceStorageModeShared];
    if (!sums) return;
    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
    e.label = @"Path tracing reference error";
    [e setComputePipelineState:error_pso];
    [e setTexture:textures[PATH_RESULT] atIndex:0];
    [e setTexture:textures[PATH_RADIANCE] atIndex:1];
    [e setTexture:textures[PATH_DIRECT] atIndex:2];
    [e setBuffer:reference offset:0 atIndex:0];
    [e setBuffer:sums offset:0 atIndex:1];
    [e dispatchThreadgroups:MTLSizeMake(ERROR_GROUPS,1,1) threadsPerThreadgroup:MTLSizeMake(ERROR_THREADS,1,1)];
    [e endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status != MTLCommandBufferStatusCompleted) return;
        const simd_float4 *rows = sums.contents;
        simd_double4 sum = 0;
        for (NSUInteger i=0;i<count;++i) sum += __builtin_convertvector(rows[i],simd_double4);
        if (sum.x>0 && simd_all(isfinite(sum.xyz)))
            fprintf(stderr,"pt2 luma frame=%llu samples=%d denoised=%.4f%% bypass=%.4f%% pixels=%u\n",
                (unsigned long long)serial,REFERENCE_SAMPLES,100*sqrt(sum.y/sum.x),100*sqrt(sum.z/sum.x),
                4*RT_PATH_WIDTH*RT_PATH_HEIGHT);
    }];
}

static void path_dump_ids(id<MTLCommandBuffer> cb,NSData *owners,uint64_t serial) {
    const NSUInteger row = RT_PATH_WIDTH*8, length = row*RT_PATH_HEIGHT;
    id<MTLBuffer> out = [mtl newBufferWithLength:length options:MTLResourceStorageModeShared];
    if (!out) return;
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    [b copyFromTexture:hit_ids sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
        sourceSize:MTLSizeMake(RT_PATH_WIDTH,RT_PATH_HEIGHT,1) toBuffer:out destinationOffset:0
        destinationBytesPerRow:row destinationBytesPerImage:length];
    [b endEncoding];
    NSString *path = [NSString stringWithFormat:@"%s/pt3_hits_%llu.bin",diag_dir,(unsigned long long)serial];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status != MTLCommandBufferStatusCompleted) return;
        FILE *file = fopen(path.fileSystemRepresentation,"wb");
        if (!file) return;
        const uint32_t header[] = {0x33305450u,RT_PATH_WIDTH,RT_PATH_HEIGHT,(uint32_t)serial};
        const uint32_t count = (uint32_t)(owners.length/sizeof(uint32_t));
        fwrite(header,sizeof header,1,file);
        fwrite(out.contents,length,1,file);
        fwrite(&count,sizeof count,1,file);
        fwrite(owners.bytes,owners.length,1,file);
        fclose(file);
    }];
}

static void path_dump_lighting(id<MTLCommandBuffer> cb,id<MTLBuffer> out,uint64_t serial) {
    NSString *path = [NSString stringWithFormat:@"%s/pt4_lighting_%llu.bin",diag_dir,(unsigned long long)serial];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status != MTLCommandBufferStatusCompleted) return;
        FILE *file = fopen(path.fileSystemRepresentation,"wb");
        if (!file) return;
        const uint32_t header[] = {0x34305450u,RT_PATH_WIDTH,RT_PATH_HEIGHT,(uint32_t)serial};
        fwrite(header,sizeof header,1,file);
        fwrite(out.contents,out.length,1,file);
        fclose(file);
    }];
}

static void path_encode(id<MTLCommandBuffer> cb,const void *bytes,size_t size,NSArray *r) {
    if (size != sizeof(PathEncode)) abort();
    const PathEncode *f = bytes;
    MTLRenderPassDescriptor *depth = [MTLRenderPassDescriptor renderPassDescriptor];
    depth.depthAttachment.texture = textures[PATH_DEPTH];
    depth.depthAttachment.loadAction = MTLLoadActionDontCare;
    depth.depthAttachment.storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> z = [cb renderCommandEncoderWithDescriptor:depth];
    z.label = @"Path tracing depth";
    [z setRenderPipelineState:depth_pso];
    [z setDepthStencilState:depth_state];
    [z setFragmentTexture:r[SCENE_DEPTH] atIndex:0];
    [z drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [z endEncoding];

    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoderWithDescriptor:r[SCENE_PASS]];
    e.label = @"Diffuse path tracing";
    [e setComputePipelineState:trace_pso];
    [e setBytes:&f->frame length:sizeof f->frame atIndex:1];
    const uint32_t reset = f->reset;
    [e setBytes:&reset length:sizeof reset atIndex:9];
    NSArray *materials = r[SCENE_MATERIALS], *tables = r[SCENE_FILTERS], *atlases = r[SCENE_ATLASES];
    for (unsigned i=0;i<3;++i) [e setBuffer:materials[i] offset:0 atIndex:2+i];
    [e setBuffer:r[SCENE_TRANSFORMS] offset:0 atIndex:5];
    [e setBuffer:r[SCENE_LAMPS] offset:0 atIndex:6];
    [e setBuffer:r[SCENE_CELLS] offset:0 atIndex:7];
    [e setBuffer:r[SCENE_MEAN] offset:0 atIndex:8];
    [e setAccelerationStructure:r[SCENE_WORLD] atBufferIndex:10];
    [e setAccelerationStructure:r[SCENE_CARS] atBufferIndex:11];
    [e setIntersectionFunctionTable:tables[0] atBufferIndex:12];
    [e setIntersectionFunctionTable:tables[1] atBufferIndex:13];
    const uint32_t layers = 3;
    [e setBytes:&layers length:sizeof layers atIndex:14];
    [e useResource:atlases[0] usage:MTLResourceUsageRead];
    [e useResource:atlases[1] usage:MTLResourceUsageRead];
    path_reside(e,r[SCENE_WORLD_CHILDREN]);
    path_reside(e,r[SCENE_CAR_CHILDREN]);
    NSArray *world_paths = r[SCENE_PATH_WORLD], *car_paths = r[SCENE_PATH_CARS];
    [e setBuffer:world_paths[0] offset:0 atIndex:15];
    [e setBuffer:world_paths[1] offset:0 atIndex:16];
    [e setBuffer:car_paths[0] offset:0 atIndex:17];
    if (path_control() == PATH_LIGHTING) [e setBuffer:r[SCENE_LIGHTING] offset:0 atIndex:18];
    path_reside(e,world_paths[2]);
    path_reside(e,car_paths[1]);
    [e setTexture:r[SCENE_DEPTH] atIndex:0];
    [e setTexture:r[SCENE_SURFACE] atIndex:1];
    [e setTexture:r[SCENE_RASTER] atIndex:2];
    for (unsigned i=0;i<=PATH_DIRECT;++i) [e setTexture:textures[i] atIndex:3+i];
    const unsigned current = f->frame.grid.x&1, previous = current^1;
    [e setTexture:textures[PATH_HISTORY_0+previous] atIndex:10];
    [e setTexture:textures[PATH_HISTORY_0+current] atIndex:11];
    [e setTexture:textures[PATH_GUIDE_0+previous] atIndex:12];
    [e setTexture:textures[PATH_GUIDE_0+current] atIndex:13];
    [e setTexture:f->frame.surface.w == PATH_CAPTURE_HITS ? hit_ids : discard_ids atIndex:14];
    [e dispatchThreads:MTLSizeMake(RT_PATH_WIDTH,RT_PATH_HEIGHT,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
    [e endEncoding];
    if (f->frame.surface.w == PATH_CAPTURE_HITS) path_dump_ids(cb,r[SCENE_OWNERS],f->serial);
    if (f->frame.surface.w == PATH_CAPTURE_LIGHTING) path_dump_lighting(cb,r[SCENE_LIGHTING],f->serial);

    scaler.shouldResetHistory = f->reset;
    [scaler encodeToCommandBuffer:cb];
    uint32_t reference = f->frame.grid.y > PROOF_COMPARE_FRAME;
    e = [cb computeCommandEncoder];
    e.label = @"Path tracing scene colour";
    [e setComputePipelineState:compose_pso];
    [e setTexture:textures[PATH_DENOISED] atIndex:0];
    [e setTexture:r[SCENE_RASTER] atIndex:1];
    [e setTexture:textures[PATH_RESULT] atIndex:2];
    [e setTexture:textures[PATH_DIRECT] atIndex:3];
    [e setTexture:textures[PATH_HISTORY_0+current] atIndex:4];
    [e setBuffer:r[SCENE_MEAN] offset:0 atIndex:0];
    [e setBytes:&reference length:sizeof reference atIndex:1];
    [e dispatchThreads:MTLSizeMake(RT_PATH_WIDTH*2,RT_PATH_HEIGHT*2,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
    [e endEncoding];
    if (f->frame.grid.y == PROOF_COMPARE_FRAME) path_error(cb,r[SCENE_MEAN],f->serial);
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status == MTLCommandBufferStatusError &&
            !__atomic_exchange_n(&gpu_failed,1,__ATOMIC_RELAXED))
            fprintf(stderr,"boot: path tracing command: %s\n",done.error.localizedDescription.UTF8String);
    }];
}

static simd_float4x4 path_reprojection(simd_float4x4 current,simd_float4x4 previous) {
    if (!memcmp(&current,&previous,sizeof current)) return matrix_identity_float4x4;
    // Cancel the world translation in double precision before the GPU applies
    // the transform. The float round trip can move a stationary sample by a texel.
    simd_double4x4 current64, previous64;
    for (unsigned i=0;i<4;++i) {
        current64.columns[i] = __builtin_convertvector(current.columns[i],simd_double4);
        previous64.columns[i] = __builtin_convertvector(previous.columns[i],simd_double4);
    }
    simd_double4x4 relative = simd_mul(previous64,simd_inverse(current64));
    simd_float4x4 result;
    for (unsigned i=0;i<4;++i)
        result.columns[i] = __builtin_convertvector(relative.columns[i],simd_float4);
    return result;
}

static id<MTLTexture> path_scene(id<MTLTexture> raster,id<MTLTexture> depth,id<MTLTexture> surface,
                                uint32_t platform) {
    static uint64_t last_frame = UINT64_MAX;
    static simd_float4x4 last_projection;
    static simd_float3 last_eye, last_direction;
    static BOOL announced;
    if (!rt_path_ready() || q_active || last_frame == frame_serial ||
        platform < 0x10000u || (uint64_t)platform+0xc0 > (1ull<<32) ||
        raster.width != RT_PATH_WIDTH*PATH_INPUT_SCALE || raster.height != RT_PATH_HEIGHT*PATH_INPUT_SCALE ||
        depth.width != raster.width || depth.height != raster.height ||
        surface.width != raster.width || surface.height != raster.height ||
        !surface || surface.sampleCount != 1 || surface.pixelFormat != MTLPixelFormatRG32Uint) return nil;
    id<MTLAccelerationStructure> world = rt_world_tlas();
    NSArray *materials = rt_world_bounce_payload();
    id<MTLBuffer> world_atlas = rt_world_opacity_atlas();
    if (!world || !materials || !world_atlas) return nil;
    BOOL textured = rt_path_materials();
    NSArray *world_paths = textured ? rt_world_path_materials() : @[placeholder,placeholder,@[]];
    if (!world_paths) return nil;
    simd_float4x4 projection;
    memcpy(&projection,G+platform+0x80,sizeof projection);
    float det = simd_determinant(projection);
    if (!isfinite(det) || fabsf(det)<1e-6f) return nil;
    PathEncode f = {.serial=dev.frames+1};
    f.frame.inverse = simd_inverse(projection);
    memcpy(&f.frame.view,G+platform,sizeof f.frame.view);
    simd_float3 eye = -simd_mul(simd_transpose(f.frame.view),f.frame.view.columns[3]).xyz;
    simd_float3 direction = simd_transpose(f.frame.view).columns[2].xyz;
    if (!simd_all(isfinite(eye))) return nil;
    f.reset = last_frame+1 != frame_serial || simd_distance_squared(eye,last_eye)>36 ||
              simd_dot(direction,last_direction)<.90f;
    f.frame.clip_to_previous = path_reprojection(projection,f.reset ? projection : last_projection);
    f.frame.grid = (simd_uint4){(uint32_t)frame_serial,0,RT_WORLD_DIRECTIONAL_MASK,0xff};
    float wetness = 0;
#if NFS_GAME == NFS_GAME_MW
    lighting_particle_scene((float *)&f.frame.sky,(float *)&f.frame.sunlight,(float *)&f.frame.sun);
    uint32_t rain = M32(0x009196B8u);
    wetness = textured && rain ? MF32(rain+0x36A0) : 0;
#else
    if (!carbon_shadow_light((float *)&f.frame.sun,(float *)&f.frame.sunlight,(float *)&f.frame.sky)) return nil;
    f.frame.sun.xyz = simd_normalize(f.frame.sun.xyz);
#endif
    f.frame.surface = (simd_float4){fmaxf(0,fminf(1,wetness)),textured,path_control()==PATH_OMIT_CARS,0};
    if (!path_lamps(&f.frame,eye.xy)) return nil;

    end_pass();
    ensure_cmd();
    if (!rt_vehicles_prepare_shadows(cmd)) return nil;
    id<MTLAccelerationStructure> cars = rt_vehicles_tlas();
    id<MTLBuffer> transforms = rt_vehicles_raycost_instances();
    id<MTLBuffer> car_atlas = rt_vehicles_opacity_atlas() ?: placeholder;
    if (!cars || !transforms || !path_filters(world_atlas,car_atlas)) return nil;
    NSArray *car_paths = textured ? rt_vehicles_path_materials() : @[placeholder,@[]];
    if (!car_paths) return nil;
    if (held) {
        if (!mean) mean = [mtl newBufferWithLength:RT_PATH_WIDTH*RT_PATH_HEIGHT*sizeof(simd_float4)
            options:MTLResourceStorageModePrivate];
        if (!mean) return nil;
        if (memcmp(&held_camera,&projection,sizeof projection)) {
            held_camera = projection;
            held_frames = 0;
        }
        if (held_frames <= PROOF_COMPARE_FRAME) {
            f.frame.grid.y = ++held_frames;
            if (held_frames >= PROOF_COMPARE_FRAME) {
                diag_shot_request(f.serial);
                fprintf(stderr,"pt2 still %s frame=%llu sim=%.6f\n",
                    held_frames==PROOF_COMPARE_FRAME?"denoised":"reference",(unsigned long long)f.serial,MF32(PATH_SIM_TIME));
            }
        }
    }

    NSData *owners = NSData.data;
    id<MTLBuffer> lighting = nil;
    unsigned control = path_control();
    if (f.frame.grid.y == PROOF_COMPARE_FRAME && diag_dir && (control == PATH_HITS || control == PATH_OMIT_CARS)) {
        if (!hit_ids) hit_ids = path_texture(MTLPixelFormatRG32Uint,MTLTextureUsageShaderWrite,NO);
        if (hit_ids) {
            NSUInteger count = transforms.length/sizeof(MTLAccelerationStructureUserIDInstanceDescriptor);
            NSMutableData *data = [NSMutableData dataWithLength:count*sizeof(uint32_t)];
            uint32_t *list = data.mutableBytes;
            for (NSUInteger i=0;i<count;++i) list[i] = rt_vehicles_instance_owner((uint32_t)i);
            owners = data;
            f.frame.surface.w = PATH_CAPTURE_HITS;
        }
    }
    if (f.frame.grid.y == PROOF_COMPARE_FRAME && diag_dir && control == PATH_LIGHTING) {
        lighting = [mtl newBufferWithLength:RT_PATH_WIDTH*RT_PATH_HEIGHT*PATH_LIGHTING_CHANNELS*8u
            options:MTLResourceStorageModeShared];
        if (lighting) f.frame.surface.w = PATH_CAPTURE_LIGHTING;
    }

    MTLComputePassDescriptor *pass = [MTLComputePassDescriptor computePassDescriptor];
    gpt_compute(pass,"diffuse path tracing");
    NSArray *resources = @[raster,depth,surface,world,cars,materials,transforms,rt_world_blas(),rt_vehicles_blas(),
        filters,filter_atlases,lamps_buffer ?: placeholder,cell_buffer ?: placeholder,mean ?: placeholder,pass,
        world_paths,car_paths,owners,lighting ?: placeholder];
    rt_native_encode(cmd,path_encode,&f,sizeof f,resources);
    last_frame = frame_serial;
    last_projection = projection;
    last_eye = eye;
    last_direction = direction;
    if (!announced) {
        announced = YES;
        if (diag_on) diag_event("pt2 active %ux%u raster=%lux%lu samples=%lu -> %ux%u",
            RT_PATH_WIDTH,RT_PATH_HEIGHT,(unsigned long)raster.width,(unsigned long)raster.height,
            (unsigned long)raster.sampleCount,2*RT_PATH_WIDTH,2*RT_PATH_HEIGHT);
    }
    return textures[PATH_RESULT];
}

#if NFS_GAME == NFS_GAME_MW
id<MTLTexture> rt_path_scene(id<MTLTexture> raster,id<MTLTexture> depth,id<MTLTexture> surface) {
    return path_scene(raster,depth,surface,0x009842D0u);
}
#else
int rt_path_carbon_post(RenderTex *world,RenderTex *depth,uint32_t platform) {
    if (M32(PATH_FLOW) != 6 || M32(0x00A9FF64u) != 1 || render_hdr_output_enabled() ||
        !world || world->ms || !depth || depth->ms || !rt_path_ready()) return 0;
    id<MTLTexture> surface = render_gbuffer_for_scene(world->tex,depth->tex);
    id<MTLTexture> traced = path_scene(world->tex,depth->tex,surface,platform);
    if (!traced) return 0;
    MTLRegion rect = MTLRegionMake2D(0,0,traced.width,traced.height);
    blit_quad(traced,rect,world->tex,0,0,rect,1);
    return 1;
}
#endif

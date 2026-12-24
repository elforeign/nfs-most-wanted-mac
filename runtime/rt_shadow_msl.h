#pragma once
#include "rt_opacity_msl.h"

#define RT_SHADOW_PARAMS_MSL \
"#define RT_SHADOW_TABLE intersection_function_table<triangle_data,instancing>\n" \
"#define RT_SHADOW_PARAMS instance_acceleration_structure shadow_world, instance_acceleration_structure shadow_cars, RT_SHADOW_TABLE shadow_world_alpha, RT_SHADOW_TABLE shadow_cars_alpha, constant uint &shadow_layers\n" \
"#define RT_SHADOW_ARGS shadow_world,shadow_cars,shadow_world_alpha,shadow_cars_alpha,shadow_layers\n" \
"#define RT_SHADOW_BINDINGS instance_acceleration_structure shadow_world [[buffer(10)]], instance_acceleration_structure shadow_cars [[buffer(11)]], RT_SHADOW_TABLE shadow_world_alpha [[buffer(12)]], RT_SHADOW_TABLE shadow_cars_alpha [[buffer(13)]], constant uint &shadow_layers [[buffer(14)]]\n"

static const char rt_shadow_msl[] =
"#define RT_LOCAL_SHADOWS 1\n"
"#include <metal_stdlib>\n#include <metal_raytracing>\n"
"using namespace metal; using namespace metal::raytracing;\n"
RT_SHADOW_PARAMS_MSL
"static bool rt_shadow_hit(ray r, instance_acceleration_structure scene, RT_SHADOW_TABLE filters, uint mask=0xff) {\n"
" intersector<triangle_data,instancing> q; q.assume_geometry_type(geometry_type::triangle); q.accept_any_intersection(true);\n"
" return q.intersect(r,scene,mask,filters).type!=intersection_type::none;\n"
"}\n"
"static bool rt_shadow_hit_opaque(ray r,instance_acceleration_structure scene,uint mask=0xff) {\n"
" intersector<instancing> q; q.assume_geometry_type(geometry_type::triangle);\n"
" q.force_opacity(forced_opacity::opaque); q.accept_any_intersection(true);\n"
" return q.intersect(r,scene,mask).type!=intersection_type::none;\n"
"}\n"
"static float rt_shadow_nearest(ray r,instance_acceleration_structure scene,RT_SHADOW_TABLE filters,bool opaque,uint mask=0xff) {\n"
" if(opaque) {\n"
"  intersector<instancing> q; q.assume_geometry_type(geometry_type::triangle); q.force_opacity(forced_opacity::opaque);\n"
"  auto hit=q.intersect(r,scene,mask); return hit.type==intersection_type::none ? r.max_distance : hit.distance;\n"
" }\n"
" intersector<triangle_data,instancing> q; q.assume_geometry_type(geometry_type::triangle);\n"
" auto hit=q.intersect(r,scene,mask,filters); return hit.type==intersection_type::none ? r.max_distance : hit.distance;\n"
"}\n"
"static float rt_shadow_blocker(ray r,RT_SHADOW_PARAMS) {\n"
// Lamps and beam use RT_WORLD_DIRECTIONAL_MASK. Distant panorama terrain can cross the local road.
" if(shadow_layers&1)r.max_distance=rt_shadow_nearest(r,shadow_world,shadow_world_alpha,(shadow_layers&4)!=0,0x7f);\n"
" if((shadow_layers&2) && r.max_distance>r.min_distance)r.max_distance=rt_shadow_nearest(r,shadow_cars,shadow_cars_alpha,(shadow_layers&8)!=0);\n"
" return r.max_distance;\n"
"}\n"
"static ray rt_shadow_segment(float3 p,float3 lamp,float3 normal) {\n"
// Offset across the receiver plane and stop just short of the emitter housing.
// Both limits are in world metres, independent of the camera projection.
" float3 toward=lamp-p;\n"
" float n2=dot(normal,normal);\n"
" if(n2>1e-16f) p+=normal*((dot(normal,toward)<0 ? -.025f : .025f)*rsqrt(n2));\n"
" float3 delta=lamp-p; float distance=length(delta);\n"
" ray r; r.origin=p; r.direction=delta/max(distance,.012f); r.min_distance=.012f; r.max_distance=distance;\n"
" return r;\n"
"}\n"
"static bool rt_shadow_world_blocked(ray r,RT_SHADOW_PARAMS,uint fixture=0) {\n"
" if(!(shadow_layers&1) || r.max_distance<=r.min_distance)return false;\n"
" bool opaque=(shadow_layers&4)!=0;\n"
" if(!fixture)return opaque ? rt_shadow_hit_opaque(r,shadow_world,0x7f) : rt_shadow_hit(r,shadow_world,shadow_world_alpha,0x7f);\n"
" intersector<triangle_data,instancing> q; q.assume_geometry_type(geometry_type::triangle);\n"
" if(opaque)q.force_opacity(forced_opacity::opaque);\n"
// Continue just past a self hit. A nearby wall or a different lamp still
// blocks the segment, even when the ray crosses its own pole first.
" while(r.max_distance>r.min_distance) {\n"
"  auto hit=q.intersect(r,shadow_world,0x7f,shadow_world_alpha);\n"
"  if(hit.type==intersection_type::none)return false;\n"
"  if(hit.instance_id+1u!=fixture)return true;\n"
"  r.min_distance=nextafter(hit.distance,INFINITY);\n"
" }\n"
" return false;\n"
"}\n"
"static bool rt_shadow_vehicle_blocked(ray r,RT_SHADOW_PARAMS,uint mask=0xffu) {\n"
" return r.max_distance>r.min_distance && (shadow_layers&2) &&\n"
"     ((shadow_layers&8) ? rt_shadow_hit_opaque(r,shadow_cars,mask) : rt_shadow_hit(r,shadow_cars,shadow_cars_alpha,mask));\n"
"}\n"
"static float rt_shadow_transmission(ray r,float endcap,float world_endcap,float vehicle_fill,RT_SHADOW_PARAMS,bool clip_props=false,uint fixture=0) {\n"
" float vehicle_end=r.max_distance-endcap;\n"
" float prop_end=r.max_distance-1.8f;\n"
" r.max_distance-=world_endcap;\n"
" if(rt_shadow_world_blocked(r,RT_SHADOW_ARGS,fixture))return 0.f;\n"
// The bulb stays at its authored location as a struck lamp moves into the
// dynamic scene. Leave clearance for that housing, including its moving arm.
// Cars keep the original endpoint, even in the interval next to the bulb.
" r.max_distance=clip_props ? prop_end : vehicle_end;\n"
" if(rt_shadow_vehicle_blocked(r,RT_SHADOW_ARGS))return vehicle_fill;\n"
" if(clip_props) {\n"
"  r.min_distance=max(r.min_distance,prop_end); r.max_distance=vehicle_end;\n"
"  if(rt_shadow_vehicle_blocked(r,RT_SHADOW_ARGS,0x7fu))return vehicle_fill;\n"
" }\n"
" return 1.f;\n"
"}\n"
"static bool rt_shadow_visible(float3 p,float3 lamp,float3 normal,float endcap,RT_SHADOW_PARAMS) {\n"
" return rt_shadow_transmission(rt_shadow_segment(p,lamp,normal),endcap,endcap,0.f,RT_SHADOW_ARGS)>0.f;\n"
"}\n"
// Diametrically opposed strata limit the variance of a small horizontal
// luminaire. The frame cycle covers the disk area and adjacent texels vary
// their angles so a penumbra does not move as a single edge.
"static float2 rt_shadow_disk(uint phase,uint2 pixel) {\n"
" uint hash=(pixel.x+1u)*0x9e3779b9u^(pixel.y+1u)*0x85ebca6bu;\n"
" uint stratum=(hash^(hash>>13u)^(hash>>22u))&15u;\n"
" float r=sqrt((float((phase*5u+stratum*3u)&15u)+.5f)/16.f);\n"
" float a=2.39996323f*float(phase)+.19634954f*float(stratum);\n"
" return r*float2(cos(a),sin(a));\n"
"}\n"
// The horizontal emitting aperture is 48 cm across. Vehicle shadows can
// receive a small diffuse bounce from the surrounding pavement; structural
// occlusion still blocks the direct segment completely.
"constant float rt_lamp_aperture=.24f;\n"
"static float2 rt_shadow_lamp_samples(float3 p,float3 lamp,float3 normal,float2 disk,bool area,RT_SHADOW_PARAMS,bool street=false,uint fixture=0) {\n"
" constexpr float endcap=.20f,housing=.90f;\n"
" float bounce=.095f*saturate(normal.z);\n"
" bool clip_props=street && (shadow_layers&16);\n"
" ray centre=rt_shadow_segment(p,lamp,normal);\n"
" if(!area)return float2(rt_shadow_transmission(centre,endcap,endcap,bounce,RT_SHADOW_ARGS,clip_props,fixture));\n"
// Check the centre near the bulb so the displaced rays cannot leak around
// an occluder in that interval. An identified emitter's own fixture is skipped.
" centre.min_distance=max(centre.min_distance,centre.max_distance-housing);\n"
" centre.max_distance-=endcap;\n"
" if(rt_shadow_world_blocked(centre,RT_SHADOW_ARGS,fixture))return float2(0);\n"
" float3 offset=float3(disk*rt_lamp_aperture,0);\n"
" return float2(rt_shadow_transmission(rt_shadow_segment(p,lamp+offset,normal),endcap,housing,bounce,RT_SHADOW_ARGS,clip_props,fixture),\n"
"               rt_shadow_transmission(rt_shadow_segment(p,lamp-offset,normal),endcap,housing,bounce,RT_SHADOW_ARGS,clip_props,fixture));\n"
"}\n"
"static float rt_shadow_accumulate(float lux,float previous,float uncertainty) {\n"
" float limit=.25f*uncertainty;\n"
" return lux+.65f*clamp(previous-lux,-limit,limit);\n"
"}\n";

// The output uses the same projection and near plane as the raster beam
// maps. Hold the first 16 cm clear of the emitter as in the receiver rays.
static const char rt_shadow_beam_msl[] =
"struct BeamVertex {float4 pos [[position]];float2 uv;};\n"
"vertex BeamVertex vs_beam(uint v [[vertex_id]]) {float2 p=float2((v<<1)&2,v&2);\n"
" return {float4(p*float2(2,-2)+float2(-1,1),0,1),p};}\n"
"struct Beam {float4 position,right,up,forward;};\n"
"struct BeamDepth {float depth [[depth(any)]];};\n"
"fragment BeamDepth fs_beam_depth(BeamVertex i [[stage_in]],constant Beam &b [[buffer(0)]],RT_SHADOW_BINDINGS) {\n"
" if(b.position.w==0) return {1.f};\n"
" float3 direction=normalize(b.forward.xyz+b.right.xyz*(2*i.uv.x-1)+b.up.xyz*((1-2*i.uv.y)*b.up.w));\n"
" ray r; r.origin=b.position.xyz; r.direction=direction; r.min_distance=.16f; r.max_distance=b.right.w;\n"
" float blocker=rt_shadow_blocker(r,RT_SHADOW_ARGS);\n"
" if(blocker>=b.right.w)return {1.f};\n"
" float z=blocker*dot(direction,b.forward.xyz);\n"
" return {saturate((1.f-.1f/z)*(b.right.w/(b.right.w-.1f)))};\n"
"}\n";

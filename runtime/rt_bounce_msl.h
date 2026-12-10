#pragma once

#define RT_BOUNCE_GRID_MSL \
"struct BounceLobe { half4 rgb, depth; };\n" \
"struct BounceProbe { int4 cell; float4 position; BounceLobe lobes[6]; };\n" \
"constant float3 bounce_step=float3(4,4,1.5);\n" \
"constant int3 bounce_size=int3(9,9,4);\n" \
"constant float bounce_distance=24.f;\n" \
"static uint bounce_index(int3 cell) {\n" \
" int3 c=(cell%bounce_size+bounce_size)%bounce_size; return (c.z*9+c.y)*9+c.x;\n" \
"}\n" \
"static float3 bounce_axis(uint j) { float3 a=0; a[j>>1]=(j&1)?-1.f:1.f; return a; }\n"

// Only facing cells can support a receiver. The floor in the coverage
// denominator prevents a single corner with negligible weight taking over.
// Car body normals vary across the surface, so fade the facing and depth-axis
// thresholds that would otherwise draw hard bands through the paint.
#define RT_BOUNCE_GATHER_MSL \
RT_BOUNCE_GRID_MSL \
"struct BounceReceiver { float4x4 inverse; float4 raster, eye; int4 base; float4 time; };\n" \
"static float4 bounce_gather(float3 p,float3 n,const device BounceProbe *grid,int4 base,float now,bool car=false) {\n" \
" float3 local=p/bounce_step-float3(base.xyz);\n" \
" float3 margin=min(local,float3(bounce_size-1)-local);\n" \
" float edge=saturate(min(margin.x,min(margin.y,margin.z)));\n" \
" if(edge<=0.f)return 0;\n" \
" int3 c=int3(floor(local))+base.xyz; float3 f=fract(local);\n" \
" uint hi=f.x>=f.y ? (f.x>=f.z?0:2) : (f.y>=f.z?1:2);\n" \
" uint lo=f.x<f.y ? (f.x<f.z?0:2) : (f.y<f.z?1:2);\n" \
" if(hi==lo)lo=2;\n" \
" uint mid=3-hi-lo;\n" \
" float weights[4]={1-f[hi],f[hi]-f[mid],f[mid]-f[lo],f[lo]};\n" \
" uint axes[3]={hi,mid,lo}; float3 sum=0; float support=0, facing=0;\n" \
" float3 nw=abs(n)/max(dot(abs(n),float3(1)),1e-5f);\n" \
" for(uint i=0;i<4;++i) {\n" \
"  const device BounceProbe &probe=grid[bounce_index(c)]; int3 cell=c;\n" \
"  if(i<3)++c[axes[i]];\n" \
"  if(weights[i]==0)continue;\n" \
"  bool current=all(probe.cell.xyz==cell) && probe.cell.w==base.w;\n" \
"  float3 delta=p-(current ? probe.position.xyz : float3(cell)*bounce_step);\n" \
"  float back=dot(delta,n);\n" \
"  float facing_weight=weights[i];\n" \
"  if(car) {\n" \
"   facing_weight*=1.f-smoothstep(0.f,.5f,back); if(facing_weight<=0.f)continue;\n" \
"  } else if(back>.25f)continue;\n" \
"  facing+=facing_weight;\n" \
"  if(!current)continue;\n" \
"  float age=now-probe.position.w; if(age<0 || age>=.35f)continue;\n" \
"  float3 dw=abs(delta)/max(dot(abs(delta),float3(1)),1e-5f);\n" \
"  float3 rgb=0; float visibility=1;\n" \
"  for(uint k=0;k<3;++k) {\n" \
"   rgb+=nw[k]*float3(probe.lobes[2*k+uint(n[k]<0)].rgb.xyz);\n" \
"   if(dw[k]<(car?.20f:.25f))continue;\n" \
"   float3 depth=float3(probe.lobes[2*k+uint(delta[k]<0)].depth.xyz);\n" \
"   float d=abs(delta[k]); float excess=max(0.f,d-depth.x-.25f);\n" \
"   float variance=max(0.f,depth.y-depth.x*depth.x);\n" \
"   float moment=excess>0 ? variance/(variance+excess*excess) : 1.f;\n" \
"   float transmission=moment*saturate((depth.z+.55f-d)*4.f);\n" \
"   if(car)transmission=mix(1.f,transmission,smoothstep(.20f,.30f,dw[k]));\n" \
"   visibility=min(visibility,transmission);\n" \
"  }\n" \
"  float w=facing_weight*visibility*saturate((.35f-age)*20.f); support+=w; sum+=w*rgb;\n" \
" }\n" \
" return float4(sum/max(support,1e-5f),edge*smoothstep(.12f,.45f,support/max(.45f,facing)));\n" \
"}\n" \
"static float4 bounce_receive(float3 p,float3 plane,float3 to_eye,\n" \
" const device BounceProbe *grid,constant BounceReceiver &k,bool car=false) {\n" \
" float n2=dot(plane,plane);\n" \
" if(k.base.w==0 || !all(isfinite(p)) || !(n2>1e-16f))return 0;\n" \
" float3 n=plane*rsqrt(n2); if(!car && dot(n,to_eye)<0)n=-n;\n" \
" return bounce_gather(p,n,grid,k.base,k.time.x,car);\n" \
"}\n" \
"#if BOUNCE_CARBON\n" \
"static float3 bounce_relative(float4 position,constant BounceReceiver &k) {\n" \
" float2 xy=fma(position.xy,k.raster.xy,k.raster.zw);\n" \
" // The fragment's reciprocal clip W preserves depth precision for pixel-sized tangents.\n" \
" return (k.inverse*float4(xy,0,1)).xyz/position.w;\n" \
"}\n" \
"static float4 bounce_car_pixel(float4 position,float3 n,const device BounceProbe *grid,constant BounceReceiver &k) {\n" \
" float3 relative=bounce_relative(position,k);\n" \
" return bounce_receive(k.eye.xyz+relative,n,-relative,grid,k,true);\n" \
"}\n" \
"#endif\n" \
"static float4 bounce_pixel(float4 position,const device BounceProbe *grid,constant BounceReceiver &k) {\n" \
"#if BOUNCE_CARBON\n" \
" float3 relative=bounce_relative(position,k);\n" \
" float3 plane=cross(dfdx(relative),dfdy(relative));\n" \
" return bounce_receive(k.eye.xyz+relative,plane,-relative,grid,k);\n" \
"#else\n" \
" float2 xy=fma(position.xy,k.raster.xy,k.raster.zw);\n" \
" float4 h=k.inverse*float4(xy,position.z,1); float3 p=h.xyz/h.w;\n" \
" float3 plane=cross(dfdx(p),dfdy(p));\n" \
" return bounce_receive(p,plane,k.eye.xyz-p,grid,k);\n" \
"#endif\n" \
"}\n"

#define RT_BOUNCE_MATERIAL_MSL \
"struct BounceInstance { float4 x,y,z; uint4 geometry; };\n" \
"struct BounceGeometry { uint normal, albedo; };\n" \
"static float3 bounce_unpack(uint v) { return float3(v&1023,(v>>10)&1023,(v>>20)&1023)/1023.f; }\n" \
"static float3 bounce_transform_normal(float3 x,float3 y,float3 z,uint packed) {\n" \
" float3 n=bounce_unpack(packed)*2.f-1.f;\n" \
" float3 nx=cross(y,z),ny=cross(z,x),nz=cross(x,y);\n" \
" return normalize(nx*n.x+ny*n.y+nz*n.z)*sign(dot(x,nx));\n" \
"}\n" \
"static float3 bounce_normal(const device BounceInstance &i,uint packed) {\n" \
" return bounce_transform_normal(i.x.xyz,i.y.xyz,i.z.xyz,packed);\n" \
"}\n"

static const char rt_bounce_update_msl[] =
RT_BOUNCE_GRID_MSL
RT_BOUNCE_MATERIAL_MSL
"struct BounceEmitter { float4 position, rgb, shape; };\n"
"struct BounceParams { int4 base; float4 time; uint4 flags; int4 jobs[24]; BounceEmitter lights[25]; };\n"
"struct BounceRay { float3 direction,rgb; float distance; };\n"
"static uint bounce_hash(uint x) { x^=x>>16; x*=0x7feb352du; x^=x>>15; x*=0x846ca68bu; return x^(x>>16); }\n"
"static float bounce_random(uint x) { return float(bounce_hash(x)>>8)*0x1p-24f; }\n"
"static ray bounce_ray(float3 p,float3 d,float maximum) { ray r; r.origin=p; r.direction=d; r.min_distance=.012f; r.max_distance=maximum; return r; }\n"
"static float3 bounce_direct(BounceEmitter lamp,float3 p,float3 n,thread float3 &dir,thread float &distance) {\n"
" if(lamp.position.w<=0) {\n"
"  dir=lamp.position.xyz; distance=200.f; return lamp.rgb.xyz*max(0.f,dot(n,dir));\n"
" }\n"
" float3 delta=lamp.position.xyz-p; float d2=dot(delta,delta), r2=lamp.position.w*lamp.position.w;\n"
" distance=sqrt(d2); dir=delta/max(.012f,distance);\n"
" if(d2>=r2)return 0;\n"
" float a=max(0.f,dot(n,dir));\n"
" if(lamp.shape.z!=0) {\n"
"  float inner=lamp.rgb.w; float i2=max(0.f,inner)*max(0.f,inner);\n"
"  if(inner<0) return lamp.rgb.xyz*float3(1,.65,.15)*(a*(-3.f*inner)/(2.f*d2-inner));\n"
"  float falloff=saturate((r2-d2)/max(.001f,r2-i2))*36.f/max(d2,36.f);\n"
"  return lamp.rgb.xyz*(falloff*a*lamp.shape.x);\n"
" }\n"
" return lamp.rgb.xyz*(a*lamp.shape.x/(2.f*d2+lamp.shape.y)*saturate((r2-d2)/(.75f*r2)));\n"
"}\n"
"kernel void bounce_update(device BounceProbe *grid [[buffer(0)]],constant BounceParams &k [[buffer(1)]],\n"
" RT_SHADOW_BINDINGS,const device BounceInstance *instances [[buffer(2)]],\n"
" const device BounceGeometry *geometries [[buffer(3)]],const device uint *normals [[buffer(4)]],\n"
" uint job [[threadgroup_position_in_grid]],uint lane [[thread_index_in_threadgroup]]) {\n"
" int3 cell=k.jobs[job].xyz; uint index=bounce_index(cell);\n"
" device BounceProbe &previous=grid[index];\n"
" threadgroup float3 origin; threadgroup bool valid, reuse; threadgroup float blocked[6];\n"
" threadgroup BounceRay samples[16];\n"
" if(lane==0) {\n"
"  reuse=k.jobs[job].w!=0 && all(previous.cell.xyz==cell) && previous.cell.w==k.base.w;\n"
"  origin=reuse?previous.position.xyz:float3(cell)*bounce_step;\n"
"  valid=true;\n"
" }\n"
" threadgroup_barrier(mem_flags::mem_threadgroup);\n"
" if(!reuse) {\n"
"  if(lane<6) {\n"
"   float3 d=bounce_axis(lane);\n"
"   intersector<triangle_data,instancing> q; q.assume_geometry_type(geometry_type::triangle);\n"
"   if(shadow_layers&4)q.force_opacity(forced_opacity::opaque);\n"
"   auto hit=q.intersect(bounce_ray(origin,d,.5f),shadow_world,0xff,shadow_world_alpha);\n"
"   float clearance=.5f;\n"
"   if(hit.type!=intersection_type::none) {\n"
"    const device BounceInstance &i=instances[hit.instance_id];\n"
"    BounceGeometry g=geometries[i.geometry.x+hit.geometry_id];\n"
"    float3 n=bounce_normal(i,normals[g.normal+hit.primitive_id]);\n"
"    clearance=dot(n,d)>.57f ? -hit.distance : hit.distance;\n"
"   }\n"
"   blocked[lane]=clearance;\n"
"  }\n"
"  threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"  if(lane==0) {\n"
"   float3 move=0;\n"
"   for(uint i=0;i<6;++i)if(blocked[i]<.22f) {\n"
"    if(blocked[i^1]<.22f)valid=false;\n"
"    // A backface means the cell starts behind the surface. Cross the plane\n"
"    // before applying clearance so shallow cells do not move deeper inside.\n"
"    float near=blocked[i];\n"
"    move+=bounce_axis(i)*(near<0 ? .08f-near : near-.24f);\n"
"   }\n"
"   valid=valid && dot(move,move)<=.25f;\n"
"   origin+=move;\n"
"  }\n"
"  threadgroup_barrier(mem_flags::mem_threadgroup);\n"
" }\n"
" uint seed=bounce_hash(as_type<uint>(cell.x)*0x9e3779b9u ^ as_type<uint>(cell.y)*0x85ebca6bu ^ as_type<uint>(cell.z)*0xc2b2ae35u);\n"
" float z=1.f-(float(lane)+.5f)*.125f;\n"
" float a=6.2831853f*bounce_random(seed)+float(lane)*2.39996323f;\n"
" float radius=sqrt(1.f-z*z); float3 d=float3(radius*cos(a),radius*sin(a),z);\n"
" // A fixed world-cell rotation moves all strata without coupling them to the camera.\n"
" float angle=6.2831853f*bounce_random(seed+1); d.yz=float2(cos(angle)*d.y-sin(angle)*d.z,sin(angle)*d.y+cos(angle)*d.z);\n"
" float3 rgb=0; float depth=bounce_distance;\n"
" if(valid) {\n"
"  intersector<triangle_data,instancing> q; q.assume_geometry_type(geometry_type::triangle);\n"
"  if(shadow_layers&4)q.force_opacity(forced_opacity::opaque);\n"
"  auto hit=q.intersect(bounce_ray(origin,d,bounce_distance),shadow_world,0xff,shadow_world_alpha);\n"
"  if(hit.type!=intersection_type::none) {\n"
"   depth=hit.distance;\n"
"   const device BounceInstance &instance=instances[hit.instance_id];\n"
"   BounceGeometry g=geometries[instance.geometry.x+hit.geometry_id];\n"
"   float3 n=bounce_normal(instance,normals[g.normal+hit.primitive_id]);\n"
"   if(dot(n,d)>0)n=-n;\n"
"   float3 p=origin+d*depth;\n"
"   float total=0; float3 chosen=0, direction=0, irradiance=0; float pdf_weight=0, maximum=0;\n"
"   bool exact=k.flags.x<=4;\n"
"   if(k.flags.y&4) irradiance=float3(3.14159265359f);\n"
"   else for(uint i=0;i<k.flags.x;++i) {\n"
"    float3 dir; float distance; float3 value=bounce_direct(k.lights[i],p,n,dir,distance);\n"
"    float w=dot(value,float3(.2126,.7152,.0722));\n"
"    if(w<=0)continue;\n"
"    float limit=distance-(k.lights[i].position.w>0 ? .20f : 0.f);\n"
"    if(exact) {\n"
"     if((k.flags.y&1) || rt_shadow_transmission(bounce_ray(p+n*.025f,dir,limit),0,0,0,RT_SHADOW_ARGS)>0)\n"
"      irradiance+=value;\n"
"     continue;\n"
"    }\n"
"    total+=w;\n"
"    if(bounce_random(seed^bounce_hash(lane+16u*(i+25u*k.flags.z)))*total<w) {\n"
"     chosen=value; pdf_weight=w; direction=dir;\n"
"     maximum=limit;\n"
"    }\n"
"   }\n"
"   if(pdf_weight>0 && ((k.flags.y&1) || rt_shadow_transmission(bounce_ray(p+n*.025f,direction,maximum),0,0,0,RT_SHADOW_ARGS)>0))\n"
"    irradiance=chosen*(total/pdf_weight);\n"
"   rgb=bounce_unpack(g.albedo)*irradiance*((k.flags.y&2)?1.f:0.31830988618f);\n"
"  }\n"
" }\n"
" samples[lane]={d,rgb,depth};\n"
" threadgroup_barrier(mem_flags::mem_threadgroup);\n"
" if(lane<6 && valid) {\n"
"  float3 axis=bounce_axis(lane), sum=0; float wsum=0, first=0, second=0, nearest=bounce_distance;\n"
"  for(uint i=0;i<16;++i) {\n"
"   BounceRay s=samples[i]; float w=max(0.f,dot(axis,s.direction));\n"
"   sum+=w*s.rgb; wsum+=w;\n"
"   float axial=s.distance==bounce_distance ? bounce_distance : s.distance*w;\n"
"   first+=w*axial; second+=w*axial*axial;\n"
"   if(w>.70f)nearest=min(nearest,axial);\n"
"  }\n"
"  float old=reuse?exp(-max(0.f,k.time.x-previous.position.w)/.08f):0.f;\n"
"  previous.lobes[lane].rgb=half4(half3(mix(sum/wsum,reuse?float3(previous.lobes[lane].rgb.xyz):float3(0),old)),0);\n"
"  previous.lobes[lane].depth=half4(half(first/wsum),half(second/wsum),half(nearest),0);\n"
" }\n"
" threadgroup_barrier(mem_flags::mem_threadgroup|mem_flags::mem_device);\n"
" if(lane==0) { previous.cell=int4(cell,valid?k.base.w:0); previous.position=float4(origin,k.time.x); }\n"
"}\n";

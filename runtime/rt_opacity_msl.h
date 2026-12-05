#pragma once

// Matches RTSceneOpacity and the raster alpha tests in both scene builders.
#define RT_OPACITY_MSL \
"struct WorldOpacity { packed_float2 uv[3]; uint offset, width, height, state; float reference; };\n" \
"static int world_address(int x,int n,uint mode) { return mode==1 ? (x%n+n)%n : clamp(x,0,n-1); }\n" \
"static bool world_covered(const device WorldOpacity &o,float2 bc,const device uchar *atlas) {\n" \
" float2 uv=float2(o.uv[0])*(1-bc.x-bc.y)+float2(o.uv[1])*bc.x+float2(o.uv[2])*bc.y;\n" \
" uv.x=(o.state&3)==1 ? fract(uv.x) : saturate(uv.x);\n" \
" uv.y=((o.state>>2)&3)==1 ? fract(uv.y) : saturate(uv.y);\n" \
" float2 p=uv*float2(o.width,o.height)-0.5; int2 ij=int2(floor(p)); float2 f=fract(p);\n" \
" float a[4]; for (uint k=0;k<4;++k) {\n" \
"   int x=world_address(ij.x+(k&1),o.width,o.state&3);\n" \
"   int y=world_address(ij.y+(k>>1),o.height,(o.state>>2)&3);\n" \
"   a[k]=atlas[o.offset+y*o.width+x];\n" \
" }\n" \
" float alpha=mix(mix(a[0],a[1],f.x),mix(a[2],a[3],f.x),f.y);\n" \
" return (o.state&16) ? alpha>=o.reference : floor(alpha+0.5)>o.reference;\n" \
"}\n"

#define RT_OPACITY_INTERSECTION_MSL \
"#include <metal_stdlib>\n#include <metal_raytracing>\n" \
"using namespace metal; using namespace metal::raytracing;\n" \
RT_OPACITY_MSL \
"[[intersection(triangle, triangle_data, instancing)]] bool world_cutout(\n" \
" float2 bc [[barycentric_coord]], const device void *data [[primitive_data]],\n" \
" const device uchar *atlas [[buffer(0)]]) {\n" \
" return world_covered(*(const device WorldOpacity *)data,bc,atlas);\n" \
"}\n"

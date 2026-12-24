#pragma once

extern int car_shadow_roll;

// Distance from each receiver to the nearest floor, side or roof.
// Narrow the upper body toward the cabin. The shortest separation also
// works at 90 degrees, where the floor plane has no vertical intercept.
// Return the contact weight and the blend out of the ordinary floor.
#define CAR_ROLL_MSL \
"static float2 car_roll(float3 d,float4 x,float4 y,float height) {\n" \
"    float3 up=cross(x.xyz,y.xyz);\n" \
"    float z=dot(d,up);\n" \
"    float roof=smoothstep(.45f*height,height,z);\n" \
"    float2 extent=float2(x.w,y.w)*(1.f-roof*float2(.45f,.22f));\n" \
"    float2 p=float2(dot(d,x.xyz),dot(d,y.xyz));\n" \
"    float2 outside=p-clamp(p,-extent,extent);\n" \
"    float3 delta=x.xyz*outside.x+y.xyz*outside.y+up*(z-clamp(z,0.f,height));\n" \
"    // Fall off faster beyond the silhouette than directly below it.\n" \
"    float gap=length(delta*float3(2,2,1));\n" \
"    float weight=(1.f-smoothstep(.04f,.95f,gap))*mix(.85f,.60f,roof);\n" \
"    return float2(weight,1.f-smoothstep(.80f,.96f,up.z));\n" \
"}\n"

#define CAR_SHADOW_MSL \
"#include <metal_raytracing>\n" \
"using namespace metal;\n" \
"using namespace raytracing;\n" \
CAR_ROLL_MSL \
"struct CarShadowParams {\n" \
"    float4x4 inverse;\n" \
"    float4 viewport, control, player;\n" \
"    float4 lamps[4], beams[2][4], center, x, y;\n" \
"};\n" \
"static float car_shadow_alpha(float retail, float contact, float coverage, bool fade) {\n" \
"    return fade ? mix(retail, contact, coverage) : max(retail, contact * coverage);\n" \
"}\n" \
"static float car_shadow_contact(float3 p, instance_acceleration_structure cars) {\n" \
"    constexpr float3 directions[] = {float3(.60f,0,.80f),\n" \
"        float3(-.30f,.519615f,.80f), float3(-.30f,-.519615f,.80f)};\n" \
"    intersector<instancing> query;\n" \
"    query.assume_geometry_type(geometry_type::triangle);\n" \
"    query.force_opacity(forced_opacity::opaque);\n" \
"    ray r; r.origin = p + float3(0,0,.025f); r.min_distance = .012f; r.max_distance = .85f;\n" \
"    float sum = 0;\n" \
"    for (uint i = 0; i < 3; ++i) {\n" \
"        r.direction = directions[i];\n" \
"        auto hit = query.intersect(r, cars, 0x7fu);\n" \
"        if (hit.type != intersection_type::none) sum += 1.f - smoothstep(.25f,.85f,hit.distance);\n" \
"    }\n" \
"    return sum / 3.f;\n" \
"}\n" \
"static float car_shadow_coverage(float3 p, constant CarShadowParams &k) {\n" \
"    if (k.control.x > 0) return 1.f;\n" \
"    float coverage = 0;\n" \
"    for (uint i = 0; i < uint(k.control.y); ++i) {\n" \
"        float3 delta = k.lamps[i].xyz - p;\n" \
"        float reach = dot(delta, delta) * k.lamps[i].w;\n" \
"        coverage = max(coverage, (1.f - smoothstep(.36f,1.f,reach)) * k.control.z);\n" \
"    }\n" \
"    for (uint i = 0; i < 2; ++i) {\n" \
"        constant float4 *b = k.beams[i];\n" \
"        if (b[0].w <= 0) continue;\n" \
"        float3 delta = p - b[0].xyz;\n" \
"        float depth = dot(delta, b[3].xyz);\n" \
"        if (depth <= .10f || depth >= b[1].w) continue;\n" \
"        float x = abs(dot(delta, b[1].xyz)) / depth;\n" \
"        float y = abs(dot(delta, b[2].xyz)) / (depth * b[2].w);\n" \
"        float cone = (1.f - smoothstep(.50f,1.f,x)) * (1.f - smoothstep(.65f,1.f,y));\n" \
"        float reach = 1.f - smoothstep(b[1].w*.60f,b[1].w,depth);\n" \
"        coverage = max(coverage, cone * reach * saturate(b[0].w));\n" \
"    }\n" \
"    return coverage;\n" \
"}\n" \
"static float car_shadow_shade(float retail, float4 raster, constant CarShadowParams &k,\n" \
"                              instance_acceleration_structure cars) {\n" \
"    if (retail <= .001f) return retail;\n" \
"    float2 clip = raster.xy * k.viewport.xy + k.viewport.zw;\n" \
"    float4 h = k.inverse * float4(clip,raster.z,1.f);\n" \
"    if (h.w <= 0.f) return retail;\n" \
"    float3 p = h.xyz / h.w;\n" \
"    float strip = k.player.w > 0.f ? smoothstep(3.25f,4.f,distance(p,k.player.xyz)) : 1.f;\n" \
"    if (CAR_ROLL && k.center.w>1.f) {\n" \
"        float2 roll=car_roll(p-k.center.xyz,k.x,k.y,k.center.w-1.f);\n" \
"        strip*=mix(1.f,roll.x,roll.y);\n" \
"    }\n" \
"    if (strip == 0.f) return 0.f;\n" \
"    float coverage = car_shadow_coverage(p,k);\n" \
"    if (coverage <= .001f) return retail;\n" \
"    float contact = k.control.w == 2.f ? 0.f : car_shadow_contact(p,cars);\n" \
"    float alpha = (k.control.x > 0 ? .42f : .60f) * contact * smoothstep(0.f,.16f,retail);\n" \
"    if (k.control.x == 2.f && k.control.w == 1.f) return strip * max(alpha,retail * smoothstep(0.f,.60f,contact));\n" \
"    if (k.control.x > 0 && contact > 0.f) return max(retail,alpha);\n" \
"    return car_shadow_alpha(retail,alpha,coverage,k.control.w != 3.f);\n" \
"}\n"

static inline NSString *car_shadow_source(const char *source) {
    const char *fragment = strstr(source," sm_main(");
    const char *args = fragment ? strstr(fragment,") {\n") : NULL;
    const char *alpha = args ? strstr(args,"    if (aux.alpha_func") : NULL;
    const char *colour = alpha && strstr(alpha,"alpha_test(aux.alpha_func, o.c0.w") ? "o.c0.w" :
                         alpha && strstr(alpha,"sm_alpha_test(aux.alpha_func, so.oc[0].w") ? "so.oc[0].w" : NULL;
    if (!colour) return nil;
    return [NSString stringWithFormat:@"#define CAR_ROLL %d\n%s%.*s, constant CarShadowParams &car_k [[buffer(18)]], "
        "instance_acceleration_structure car_as [[buffer(19)]]%.*s    %s = car_shadow_shade(%s,pi.pos,car_k,car_as);\n%s",
        car_shadow_roll,CAR_SHADOW_MSL,(int)(args-source),source,(int)(alpha-args),args,colour,colour,alpha];
}

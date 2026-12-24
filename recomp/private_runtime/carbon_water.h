/* WATER's PCA prefix and stage wrapper come from the exact retail program.
 * The optional fragment changes colour only. The guest VS and render state
 * still own geometry, fog, alpha tests and the final treatment. */
#pragma once
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#define CARBON_WATER_PS UINT64_C(0x07c9fc01039a69d6)
#define CARBON_WATER_VS UINT64_C(0x40594822c2c52d84)

enum {
    CARBON_WATER_COLOUR = 0x113,
    CARBON_WATER_MASK = 0x114,
    CARBON_WATER_PLANAR = 0x115
};

typedef struct {
    float sky[4], haze[4], ambient[4], direct[4], sun[4];
    float basis[3][4], shore[4], animation[4];
    float options[4];  /* cube usable, planar usable, rain, night */
} CarbonWaterConstants;

static inline int carbon_water_pair(uint64_t ps, uint64_t vs) {
    return ps == CARBON_WATER_PS && vs == CARBON_WATER_VS;
}

static inline int carbon_water_enabled(void) {
    const char *value = getenv("NFS_CARBON_WATER");
    return !value || !*value || !strcasecmp(value,"on") || !strcmp(value,"1");
}

static inline unsigned carbon_water_diagnostic(int diagnostics_active) {
    if (!diagnostics_active) return 0;
    static int mode = -1;
    if (mode < 0) {
        const char *value = getenv("BOOT_DIAG_WATER");
        mode = value && !strcmp(value,"mask") ? CARBON_WATER_MASK :
               value && !strcmp(value,"planar") ? CARBON_WATER_PLANAR : 0;
    }
    return (unsigned)mode;
}

static inline int carbon_water_cube_ready(uint64_t frame, const uint64_t faces[6],
                                           int render_target_cube, int active, int pending_mips) {
    if (!render_target_cube || active || pending_mips) return 0;
    for (unsigned i = 0; i < 6; ++i)
        if (!faces[i] || faces[i] > frame || frame - faces[i] > 1) return 0;
    return 1;
}

static inline unsigned carbon_water_variant(unsigned diagnostic, int enabled, uint64_t ps, uint64_t vs,
                                             int primary, int has_inputs, int planar) {
    if (!primary || !carbon_water_pair(ps,vs)) return 0;
    if (diagnostic == CARBON_WATER_MASK) return diagnostic;
    if (diagnostic == CARBON_WATER_PLANAR) return planar ? diagnostic : 0;
    return enabled && has_inputs ? CARBON_WATER_COLOUR : 0;
}

/* Water-space axes are retail t1.xyz/t5.xyz. Reflection directions rotate
 * back to render-space via the mesh transform, with Z up. */
#define CARBON_WATER_MSL(...) #__VA_ARGS__ "\n"
static const char carbon_water_msl_types[] = CARBON_WATER_MSL(
struct CarbonWater {
    float4 sky, haze, ambient, direct, sun, basis[3], shore, animation, options;
};
inline float water_fresnel(float nv) {
    const float f0 = (0.33f / 2.33f) * (0.33f / 2.33f);
    const float x = 1.0f - saturate(nv);
    return f0 + (1.0f - f0) * (x*x) * (x*x) * x;
}
inline float3 water_unit(float3 v) {
    return v * rsqrt(max(dot(v,v), 1e-8f));
}
inline float3 water_world(float3 v, constant CarbonWater &w) {
    return float3(dot(w.basis[0].xyz,v), dot(w.basis[1].xyz,v), dot(w.basis[2].xyz,v));
}
inline float3 water_linear(float3 rgb) {
    return select(rgb / 12.92f, pow(max((rgb + .055f) / 1.055f, 0.0f), float3(2.4f)), rgb > .04045f);
}
inline float3 water_code(float3 rgb) {
    return select(12.92f * rgb, 1.055f * pow(rgb,float3(1.0f/2.4f)) - .055f, rgb > .0031308f);
}
inline float water_ggx(float nv, float nl, float nh, float vh, float roughness) {
    float a2 = roughness*roughness*roughness*roughness;
    float d = 1.0f + (a2 - 1.0f)*nh*nh;
    float distribution = a2 / max(3.14159265f*d*d, 1e-6f);
    float gv = nl * sqrt(max(nv*nv*(1.0f-a2)+a2,0.0f));
    float gl = nv * sqrt(max(nl*nl*(1.0f-a2)+a2,0.0f));
    return min(2.0f, water_fresnel(vh)*distribution*0.5f*nl/max(gv+gl, 1e-4f));
}
);

static const char carbon_water_msl_project[] = CARBON_WATER_MSL(
    float3 wave = r0.xyz * k7.y + k7.z;
    float4 projector = si.tex[2];
    projector *= rsqrt(max(dot(projector,projector), 1e-8f));
    float2 planar_uv = (projector.xy + wave.xy*k10.z)/max(projector.w,1e-5f);
);

static const char carbon_water_msl_colour[] = CARBON_WATER_MSL(
    constexpr sampler detail_sampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    constexpr sampler shore_sampler(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler cube_sampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float3 pos = si.tex[1].xyz;
    float rain = w.options.z;
    // A fixed rotation and independent scroll keep the detail off the PCA phase.
    float2 uv = float2(dot(pos.xy, float2(.819152f,.573576f)),
                       dot(pos.xy, float2(-.573576f,.819152f))) * w.animation.x + w.animation.yz;
    float2 detail = (detail_map.sample(detail_sampler,uv).rg * 2.0f - 1.0f);
    float3 normal = water_unit(si.tex[5].xyz + wave*w.animation.w +
                              float3(detail,0.0f)*mix(.075f,.18f,rain)*w.ambient.w);
    float3 n = water_unit(water_world(normal,w));
    float3 v = water_unit(water_world(c[6].xyz-pos,w));
    float nv = saturate(dot(n,v));
    float3 reflected = reflect(-v,n);
    float3 sky = mix(w.haze.xyz,w.sky.xyz,sqrt(saturate(reflected.z)));
    if (w.options.x > 0.0f) {
        // Direct3D cube directions use the capture camera's Y-up axes.
        float3 cube = water_linear(max(cube_map.sample(cube_sampler, reflected.xzy).rgb, 0.0f));
        sky = mix(sky,cube,.30f);
    }
    // At grazing incidence the distant surface sees the horizon. The
    // perturbed normal alone pulls saturated zenith blue into sunset haze.
    // Use the mean water plane for this angular footprint, retaining local
    // waves, Fresnel, glints and any valid planar image.
    float horizon = w.sky.w * (1.0f - smoothstep(.25f,.55f,abs(v.z)));
    if (horizon > 0.0f) sky = mix(sky,w.haze.xyz,horizon);
    if (w.options.y > 0.0f && projector.w > 1e-5f &&
        all(planar_uv >= 0.0f) && all(planar_uv <= 1.0f)) {
        float3 planar = water_linear(saturate(tex2.sample(smp2,planar_uv,bias(aux.lodbias[2])).rgb));
        float edge = min(min(planar_uv.x,planar_uv.y),min(1.0f-planar_uv.x,1.0f-planar_uv.y));
        float weight = .25f * saturate(20.0f*edge) * smoothstep(.002f,.035f,max(planar.r,max(planar.g,planar.b)));
        sky = mix(sky,planar,weight);
    }
    float depth = shore_map.sample(shore_sampler, (pos.xy-w.shore.xy)*w.shore.zw).r;
    float3 absorption = mix(float3(.06f,.20f,.16f),float3(.011f,.041f,.08f), depth);
    float3 scatter = absorption * (w.ambient.xyz + .16f*w.direct.xyz);
    // Haze attenuates the transmitted blue-green body colour on the
    // long path too. Keep it dimmer than the reflected sky.
    if (horizon > 0.0f) scatter = mix(scatter,.55f*w.haze.xyz,horizon);
    float3 l = water_unit(w.sun.xyz);
    float3 h = water_unit(v+l);
    float roughness = mix(w.haze.w,.42f,rain);
    float glint = water_ggx(nv,saturate(dot(n,l)),saturate(dot(n,h)),saturate(dot(v,h)),roughness);
    glint *= (1.0f-rain)*(1.0f-rain)*(1.0f-w.options.w);
    float3 linear = mix(scatter,sky,water_fresnel(nv)) + glint*w.direct.xyz;
    so.oc[0] = float4(water_code(max(linear,0.0f)),k10.x);
);

static const char carbon_water_msl_preview[] = CARBON_WATER_MSL(
    so.oc[0] = float4(tex2.sample(smp2,saturate(planar_uv),bias(aux.lodbias[2])).rgb,k10.x);
);
#undef CARBON_WATER_MSL

/* Cut at the first instruction after PCA reconstruction. Keep the translator's
 * ABI, texture bias and alpha wrapper. Missing anchors keep the native draw. */
static inline char *carbon_water_source(const char *msl, unsigned variant) {
    if (variant < CARBON_WATER_COLOUR || variant > CARBON_WATER_PLANAR) return NULL;
    const char *body = strstr(msl,"static void sm_body(");
    const char *body_args = body ? strstr(body,") {\n") : NULL;
    const char *cut = body_args ? strstr(body_args,"    // dp4 r0.w, t2, t2\n") : NULL;
    const char *end = cut ? strstr(cut,"\n}\n\nstruct SmPSStageIn") : NULL;
    const char *stage = end ? strstr(end,"sampler smp2 [[sampler(2)]])") : NULL;
    const char *call = stage ? strstr(stage,"smp1, tex2, smp2);") : NULL;
    if (!call) return NULL;
    const char *colour_args = ", constant CarbonWater &w, texture2d<float> detail_map, "
                              "texturecube<float> cube_map, texture2d<float> shore_map";
    const char *colour_stage = ", constant CarbonWater &w [[buffer(7)]], "
        "texture2d<float> detail_map [[texture(3)]], texturecube<float> cube_map [[texture(4)]], "
        "texture2d<float> shore_map [[texture(5)]]";
    const char *colour_call = ", w, detail_map, cube_map, shore_map";
    const char *mask = "    so.oc[0] = float4(1.0f, 0.0f, 1.0f, k10.x);\n";
    int colour = variant == CARBON_WATER_COLOUR;
    int preview = variant == CARBON_WATER_PLANAR;
    size_t size = strlen(msl) + sizeof carbon_water_msl_types + sizeof carbon_water_msl_project +
        sizeof carbon_water_msl_colour + sizeof carbon_water_msl_preview +
        strlen(colour_args) + strlen(colour_stage) + strlen(colour_call) + strlen(mask) + 1;
    char *out = (char *)malloc(size);
    if (!out) return NULL;
    char *write = out;
#define WATER_COPY(ptr,n) do { size_t len = (size_t)(n); memcpy(write,(ptr),len); write += len; } while (0)
#define WATER_STRING(ptr) WATER_COPY((ptr),strlen(ptr))
    WATER_COPY(msl,body-msl);
    if (colour) WATER_STRING(carbon_water_msl_types);
    WATER_COPY(body,body_args-body);
    if (colour) WATER_STRING(colour_args);
    WATER_COPY(body_args,cut-body_args);
    if (colour || preview) WATER_STRING(carbon_water_msl_project);
    WATER_STRING(colour ? carbon_water_msl_colour : preview ? carbon_water_msl_preview : mask);
    if (colour) {
        stage += strlen("sampler smp2 [[sampler(2)]]");
        call += strlen("smp1, tex2, smp2");
        WATER_COPY(end,stage-end);
        WATER_STRING(colour_stage);
        WATER_COPY(stage,call-stage);
        WATER_STRING(colour_call);
    } else {
        call = end;
    }
    WATER_STRING(call);
    *write = '\0';
#undef WATER_COPY
#undef WATER_STRING
    return out;
}

// Optional sky replacement; original geometry, scattering and cloud motion survive.
#include "daynight_sky.h"
#include "daynight.h"
#include "host.h"
#include "lighting_colour.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <strings.h>

static int enabled;
static int dusk_look;
static int dusk_zenith = 1; // NFS_DUSK_ZENITH: 0 off, 1 car reflections, 2 the visible sky too
static int sun_context;
int sun_screen;
static int sun_hide;
static unsigned sun_draws, sun_polys;
static int moon_flare_context;
static unsigned moon_flare_draws[32], moon_flare_polys[32];

__attribute__((constructor)) static void sky_configure(void) {
    // The same rule as the clock (daynight.c): on unless switched off. A night
    // sky that waits for an explicit "on" leaves the daylight sun's flare at
    // the moon's bearing and no night dome while the clock runs by default.
    const char *e = getenv("NFS_DAYNIGHT");
    enabled = lighting_env_d65() || !(e && (!strcmp(e, "0") || !strcasecmp(e, "off")));
    e = getenv("NFS_SUN_HIDE");
    sun_hide = !(e && (!strcmp(e, "0") || !strcasecmp(e, "off")));
    e = getenv("NFS_DUSK_LOOK");
    dusk_look = !(e && (!strcmp(e, "0") || !strcasecmp(e, "off")));
    e = getenv("NFS_DUSK_ZENITH");
    dusk_zenith = !(e && *e) ? 1 : !strcmp(e, "0") || !strcasecmp(e, "off") ? 0 : !strcasecmp(e, "sky") ? 2 : 1;
}

void daynight_sky_configure(void);
void daynight_sky_configure(void) { sky_configure(); }

// J2 exposes the sampled orbit in the object, but no clock accessor. The phase
// identifies daylight; at its endpoints the opposing light's positive Z gives
// the distance below the horizon. The blend ends 75 minutes past it (60 with NFS_DUSK_LOOK=off).
float daynight_sky_factor(float phase, float light_z, float tilt) {
    if (!isfinite(phase) || !isfinite(light_z) || !isfinite(tilt)) return 0;
    double hour;
    if (phase > .05f && phase < .95f) hour = 6 + 12 * (phase - .05) / .9;
    else {
        float height = fmaxf(.001f, fabsf(cosf(tilt)));
        double delta = asin(fminf(1, fmaxf(0, light_z / height))) * (12 / 3.14159265358979323846);
        hour = phase <= .05f ? 6 - delta : 18 + delta;
    }
    DaynightSample s;
    daynight_sample(hour, 0, tilt, &s);
    return s.night;
}

static float sky_night(void) {
    if (!enabled || M32(0x00925E90u) != 6) return 0;
    uint32_t tod = M32(0x009B392Cu);
    if (!tod) return 0;
    return daynight_sky_factor(MF32(tod + 8), MF32(tod + 0x188), MF32(tod + 0x10));
}

int daynight_sky_texture(uint32_t hash) { return hash == 0xbc6f56d9u; }

// This producer queues only the two type-21 solar sprites. The night dome
// supplies the moon's disc and glow; lamps and headlights use other producers.
void f_00503830_orig(Cpu *c);
void f_00503830(Cpu *c) {
    if (sky_night() > .001f) { c->esp += 4; return; }
    f_00503830_orig(c);
}

// The screen-space SunInfo streaks are a second solar producer, independent
// of the type-21 world sprites. They run before the visual-treatment chain
// and otherwise cover the night dome's moon with the daylight sun's halo.
void f_006D04E0_orig(Cpu *c);
void f_006D04E0(Cpu *c) {
    if (sky_night() > .001f) { c->esp += 8; return; } // ret 4
    if (c->ecx != 0x93e018u || !sun_hide) {
        if (diag_on && c->ecx == 0x93e018u) sun_screen = -1;
        f_006D04E0_orig(c);
        sun_screen = 0;
        return;
    }
    // Let the guest read the latest fraction unfiltered. render_draw applies
    // the bounded two-sample average before SunInfo builds the glare layers.
    float weight = MF32(0x93e020);
    MF32(0x93e020) = 1;
    sun_screen = 1;
    f_006D04E0_orig(c);
    sun_screen = 0;
    MF32(0x93e020) = weight;
}

// The skybox effect's three complete ps_1_1 bytecode programs, including CTAB.
static int sky_pass(uint64_t hash) {
    switch (hash) {
        case 0xd39c842f6c968e98ull: return 1;
        case 0x6208e43ebe37c4d5ull: return 2;
        case 0xf70a7745b3cd5d57ull: return 3;
        default: return 0;
    }
}

// Diagnostic-only context at 00505380's polygon submission; the flare argument
// is in its standard EBP frame. The original solar counter includes every view;
// the separate bearing counter selects primary-view sprite centres, not pixels.
void f_006BE750_orig(Cpu *c);
void flare_streaks_poly(Cpu *c);
void f_006BE750(Cpu *c) {
    flare_streaks_poly(c);   // lamp streaks (flare_streaks.c): world flare polygons only, Off by default
    if (!diag_on) { f_006BE750_orig(c); return; }
    int flare = M32(c->esp) == 0x00505E4Eu;
    int type = flare ? M8(M32(c->ebp + 12) + 0x2c) : -1;
    int solar = type == 21;
    int onmoon = 0;
    uint32_t tod = M32(0x009B392Cu);
    // Render's ePoly has four float4 positions. Compare its centre's view ray
    // with the moon in world space, in the primary view only (five degrees).
    if (flare && type < 32 && c->ecx && M32(c->ecx + 4) == 1 && tod) {
        uint32_t camera = M32(c->ecx + 0x40), poly = M32(c->esp + 4);
        if (camera && poly) {
            float light[3] = {MF32(tod + 0x180), MF32(tod + 0x184), MF32(tod + 0x188)};
            float moon[3], ray[3] = {0};
            daynight_sky_moon(MF32(tod + 8), light, MF32(tod + 0xc), moon);
            float dot = 0, len2 = 0;
            for (int j = 0; j < 3; ++j) {
                for (int i = 0; i < 4; ++i) ray[j] += MF32(poly + i * 16 + j * 4) * .25f;
                ray[j] -= MF32(camera + 0x40 + j * 4);
                dot += ray[j] * moon[j]; len2 += ray[j] * ray[j];
            }
            onmoon = len2 > 0 && dot / (sqrtf(len2) * 83666.0f) > .996194698f;
        }
    }
    if (solar) ++sun_polys;
    if (onmoon) ++moon_flare_polys[type];
    int previous = sun_context;
    int previous_moon = moon_flare_context;
    sun_context = solar;
    moon_flare_context = onmoon ? type + 1 : 0;
    f_006BE750_orig(c);
    sun_context = previous;
    moon_flare_context = previous_moon;
}

// Night recipe decoded from the later game's sky effect (pixel program
// ps_3_0; constants c4..c13 are quoted as literals below). Its inputs are the
// dome-local position and a dome texture coordinate. Here both come from the
// view ray (texcoord4, written by the patched vertex program) on an ellipsoid
// with the decoded zenith height 7000 and the horizon radius at which the
// decoded cloud fade reaches zero (sqrt(14700^2 - 7000^2)); the planar cloud
// coordinate is this port's choice. One texture carries three planes:
// alpha = cloud density, red = cloud shading, green = the moon's face.
// dn[0] = night factor and night sky colour, dn[1] = moon position and gain.
// Clouds retain the decoded half level; the moon has its own emission gain.
static const char *const sky_night_msl =
    "    if (dn[0].x > 0.0f) {\n"
    "        float3 dv = pi.texcoord4.xyz; float dl = length(dv);\n"
    "        float3 V = dl > 0.0f ? dv / dl : float3(0.0f, 0.0f, 1.0f);\n"
    "        V.z = max(V.z, 0.0f); V = normalize(V + float3(0.0f, 0.0f, 1e-4f));\n"
    "        float3 P = V * rsqrt((V.x * V.x + V.y * V.y) / (12926.33f * 12926.33f) + V.z * V.z / (7000.0f * 7000.0f));\n"
    "        float3 toM = dn[1].xyz - P; float dist = length(toM); float3 D = toM / dist;\n"
    "        float3 T1 = normalize(cross(D, float3(0.0f, 0.0995037f, 0.995037f)));\n"
    "        float3 T2 = normalize(cross(D, T1));\n"
    "        float3 Q = P + V * (dist - dot(V, D)) - dn[1].xyz;\n"
    "        float2 muv = (float2(dot(T1, Q), dot(T2, Q)) * float2(1.21f, 1.0f) + 3200.0f) * 0.00015625f;\n"
    "        float face = dn_tex.sample(dn_smp, clamp(muv, 0.002f, 0.998f), level(0.0f)).g;\n"
    "        float glow = min(1.0f / pow(length(Q) * 0.000477f, 0.57f), 0.915f);\n"
    // The face plane is white outside its disc. Bound its emission before
    // the highlight shoulder, and resolve its shallow markings in clear sky.
    // Retain the decoded lunar contribution under native overcast cover.
    "        float rho = length(2.0f * (muv - 0.5f));\n"
    "        float disc = (0.10f + 0.75f * saturate((face - 0.90f) * 10.0f)) * (1.0f - smoothstep(0.98f, 1.02f, rho));\n"
    "        float halo = 0.025f * exp(-max(rho - 1.0f, 0.0f) * 8.0f);\n"
    "        float lunar = mix((disc + halo) * (dn[1].w / 3.2f), face * pow(glow, 1.7f) * dn[1].w, saturate(c[0].z * 1.25f));\n"
    "        float3 sky = (1.0f - P.z * 0.000142857f) * dn[0].yzw + lunar * float3(0.99f, 1.0f, 0.92f);\n"
    "        float e = saturate(length(float3(0.0f, 0.0f, 7000.0f) - P) * 6.80272e-05f); e *= e;\n"
    "        float4 cl = dn_tex.sample(dn_smp, (P.xy * (0.5f / 12926.33f) + 0.5f) * 2.77f + pi.texcoord4.w * float2(-0.14f, -0.28f));\n"
    "        float a = (1.0f - e * e) * cl.a * saturate(c[0].z * 1.25f);\n"
    "        float g = saturate(glow * 0.357143f);\n"
    "        float rim = g * g * (3.0f - 2.0f * g) * 200.0f * pow(a * (1.0f - a), 3.07f);\n"
    "        float gap = 1.0f - glow; gap *= gap;\n"
    "        float body = a * cl.r * cl.r * 0.34f * gap * gap;\n"
    "        float3 night = sky * (1.0f - a) + (rim + body) * (12.5f * dn[0].z);\n"
    "        float peak = max(night.r, max(night.g, night.b));\n"
    "        if (peak > 0.7f) night *= (0.7f + 0.25f * (1.0f - exp(-(peak - 0.7f) * 4.0f))) / peak;\n"
    "        r.c0.rgb = mix(r.c0.rgb, night, dn[0].x);\n"
    "    }\n";

// Twilight grade over the night dome, amber at the horizon to blue overhead (NFS_DUSK_LOOK).
// dn[2] = the overhead colour. The first one, (.10, .24, .56), has the ratios of real sky light, but the scene holds
// display values: decoded it is 6.4 times as much blue as green, and paint that mirrors it turns violet. The second is
// CIE daylight at 20 000 K (x .254, y .260: 1.8 times as much blue as green) at the first one's luminance.
static const float dusk_overhead[2][3] = {{.10f, .24f, .56f}, {.221f, .262f, .343f}};
static const char *const sky_dusk_msl =
    "        float twilight = smoothstep(0.0f, 0.25f, dn[0].x) * (1.0f - dn[0].x);\n"
    "        float3 dusk = mix(float3(1.25f, 0.48f, 0.15f), dn[2].xyz, smoothstep(0.18f, 0.78f, V.z));\n"
    "        r.c0.rgb += dusk * (1.0f - a * 0.6f) * twilight;\n";

static char *splice(const char *src, const char *at, size_t cut, const char *text) {
    char *out = malloc(strlen(src) + strlen(text) + 1);
    if (!out) return NULL;
    size_t a = at - src;
    memcpy(out, src, a); strcpy(out + a, text); strcat(out, at + cut);
    return out;
}

#define D65_MSL_Y "float3(0.2126f, 0.7152f, 0.0722f)"
#define D65_MSL_RGB(rgb) "    " rgb " = float3(dot(" rgb ", " D65_MSL_Y "));\n"

// Apply white only to the decoded fog varying (or the separate fog
// addend on the low-detail normal-map path). The extinction math stays
// in the original vertex program, including its distance and view inputs.
char *daynight_fog_shader(const char *src, const uint32_t *tokens, uint32_t count, int vertex) {
    if (!lighting_mode_d65() || !src) return NULL;
    uint64_t key = 1469598103934665603ull;
    for (size_t i = 0; i < (size_t)count * 4; ++i)
        key = (key ^ ((const uint8_t *)tokens)[i]) * 1099511628211ull;
    const char *anchor = NULL, *white = NULL;
    if (vertex) {
        // These translated console paths export a separate in-scatter term.
        if (strstr(src, "vertex GlassOut ")) {
            anchor = "GlassOut o; o.pos = oPos;";
            white = D65_MSL_RGB("oColor1.xyz");
        } else if (strstr(src, "vertex TreesOut ")) {
            anchor = "TreesOut o; o.pos = oPos;";
            white = D65_MSL_RGB("oTexCoord2.xyz");
        } else if (strstr(src, "vertex WaterOut ")) {
            anchor = "o.t6=oTexCoord6;";
            white = D65_MSL_RGB("oTexCoord6.xyz");
        } else if (strstr(src, "vertex GrassOut ")) {
            // The grass variants put fog in different interpolants. Their
            // common scatter scale is applied once, before the output write.
            static const char scale[] = " * g.k[9].www));\n";
            const char *at = strstr(src, scale);
            if (at && at - src >= 6) {
                const char *rgb = at - 6; // rN.xyz at the scatter scale's input
                if (rgb[0] == 'r' && rgb[1] >= '0' && rgb[1] <= '9' &&
                    !memcmp(rgb + 2, ".xyz", 4)) {
                    char neutral[96];
                    snprintf(neutral, sizeof neutral,
                             "    %.6s = float3(dot(%.6s, " D65_MSL_Y "));\n", rgb, rgb);
                    return splice(src, at + sizeof scale - 1, 0, neutral);
                }
            }
        }
        if (!anchor)
        switch (key) {
            case 0x090160e8e9a32d2cull: case 0xed211730ccb25f1eull: // WORLD
            case 0x96681b7c39f397a7ull: // tree
                anchor = "    r.texcoord2 = so.tex[2];";
                white = D65_MSL_RGB("so.tex[2].xyz");
                break;
            case 0x6d1a1765677d50deull: case 0x3883f8ffc7e49878ull: // normal map
            case 0x3b7041897590c529ull: case 0x74e7d294d4b2ecd6ull: // lit glass
                anchor = "    r.texcoord4 = so.tex[4];";
                white = D65_MSL_RGB("so.tex[4].xyz");
                break;
            case 0xbb253668a28870f5ull: case 0x8bbb8dfef2edae21ull: // reflective world
                anchor = "    r.texcoord5 = so.tex[5];";
                white = D65_MSL_RGB("so.tex[5].xyz");
                break;
            case 0xeaa7aabc9baf0607ull: // unshadowed glass
                anchor = "    r.texcoord3 = so.tex[3];";
                white = D65_MSL_RGB("so.tex[3].xyz");
                break;
            case 0x6ec3dbaf015942f1ull: // low-detail normal map
                anchor = "    // mad oD0.xyz, r0, r1, r2\n";
                white = D65_MSL_RGB("r2.xyz");
                break;
            case 0x43afa2430c786f3dull: // dome scattering, grey at the horizon
                anchor = "    r.texcoord3 = so.tex[3];";
                white = "    float3 sky_ray = si.v[0].xyz - c[10].xyz;\n"
                        "    float sky_height = saturate(sky_ray.z / max(length(sky_ray), 1e-5f));\n"
                        "    so.tex[3].xyz = mix(float3(dot(so.tex[3].xyz, " D65_MSL_Y
                        ")), so.tex[3].xyz, smoothstep(0.0f, 0.25f, sky_height));\n";
                break;
        }
    } else {
        switch (sky_pass(key)) {
            case 1: // The base pass separates the cloud RGB before adding it.
                anchor = "    // mad r0.xyz, r1, r0.w, t0 ";
                white = D65_MSL_RGB("r1.xyz");
                break;
            case 2: case 3: // Separate cloud texture passes.
                anchor = "    return r;\n";
                white = D65_MSL_RGB("r.c0.rgb");
                break;
        }
    }
    const char *at = anchor ? strstr(src, anchor) : NULL;
    return at ? splice(src, at, 0, white) : NULL;
}

// The dome's vertex program leaves texcoord4 unused: carry the view ray
// (dome-local position minus eye) and the game's own cloud scroll in it.
char *daynight_sky_patch_vertex(const char *src) {
    static const char old[] = "r.texcoord4 = so.tex[4];";
    const char *at = src ? strstr(src, old) : NULL;
    if (!at || !strstr(src, "si.v[0]") || !strstr(src, "constant float4 *c ")) return NULL;
    return splice(src, at, sizeof old - 1, "r.texcoord4 = float4(si.v[0].xyz - c[10].xyz, c[11].x);");
}

char *daynight_sky_patch(const char *src, int pass) {
    if (!src || pass < 1 || pass > 3) return NULL;
    const char *in = strstr(src, "struct SmPSStageIn {");
    const char *member = in ? strstr(in, "[[position]];") : NULL;
    const char *stage = strstr(src, "fragment SmPSStageOut sm_main(");
    const char *args = stage ? strstr(stage, ") {\n") : NULL;
    const char *ret = args ? strstr(args, "    return r;\n") : NULL;
    if (!ret || !member || member > stage) return NULL;
    char *a = splice(src, ret, 0, pass == 1 ? sky_night_msl : "    r.c0.a *= 1.0f - dn[0].x;\n");
    if (a && pass == 1 && lighting_mode_d65()) {
        static const char native_sky[] =
            "float3 sky = (1.0f - P.z * 0.000142857f) * dn[0].yzw + lunar * float3(0.99f, 1.0f, 0.92f);";
        const char *at = strstr(a, native_sky);
        // Use the same horizon scattering as the day pass, retaining the
        // night atmosphere at elevation and the white lunar emission.
        char *neutral = at ? splice(a, at, sizeof native_sky - 1,
            "float3 atmosphere = (1.0f - P.z * 0.000142857f) * dn[0].yzw;\n"
            "        float3 horizon = float3(dot(pi.texcoord3.xyz, " D65_MSL_Y "));\n"
            "        float3 sky = mix(horizon, atmosphere, smoothstep(0.0f, 0.25f, V.z)) + lunar * 0.992098f;") : NULL;
        free(a);
        a = neutral;
    }
    if (a && pass == 1 && dusk_look && !lighting_mode_d65()) {
        static const char blend[] = "        r.c0.rgb = mix(r.c0.rgb, night, dn[0].x);\n";
        const char *at = strstr(a, blend);
        char *dusk = at ? splice(a, at + sizeof blend - 1, 0, sky_dusk_msl) : NULL;
        free(a);
        a = dusk;
    }
    char *b = a ? splice(a, a + (args - src), 0, ", constant float4 *dn [[buffer(6)]], texture2d<float> dn_tex [[texture(14)]], sampler dn_smp [[sampler(14)]]") : NULL;
    free(a);
    if (!b || pass != 1) return b;
    char *c = splice(b, b + (member - src) + 13, 0, "\n    float4 texcoord4 [[user(texcoord4)]];");
    free(b);
    return c;
}

// Moon position in the decoded dome's units: the decoded effect fixes it at
// (-50000, 60000, 30000); here the lighting model's moon direction replaces
// the fixed bearing at the same distance, so disc, glow and shadows agree.
void daynight_sky_moon(float phase, const float light[3], float azimuth, float out[3]) {
    float len = sqrtf(light[0] * light[0] + light[1] * light[1] + light[2] * light[2]);
    if (!isfinite(len) || len < 1e-6f) { out[0] = -50000; out[1] = 60000; out[2] = 30000; return; }
    // Rounding can pin phase to an endpoint on either side of the handover.
    // There the sun points along its horizon bearing and the moon opposes it.
    // A half-length margin excludes the midnight projection's rounding noise.
    float horizon = (cosf(azimuth) * light[0] + sinf(azimuth) * light[1]) *
                    (phase <= .05f ? -1 : 1);
    int day = (phase > .05f && phase < .95f) ||
              horizon > len * .5f;
    float k = (day ? -83666.0f : 83666.0f) / len;
    for (int i = 0; i < 3; ++i) out[i] = light[i] * k;
}

#if defined(__OBJC__) && !defined(DN_SKY_CORE_ONLY)
#if !defined(NFS_PUBLIC) && __has_include("daynight_sky_private.inc")
#include "daynight_sky_private.inc"
#endif

// The sky's helper picture, drawn by the port: no other game's data is needed, so a player's build has the dusk sky and
// the moon too. Alpha = cloud density, red = cloud shading, green = the moon's face (1.0 bright land, 0.9 dark seas).
// The noise wraps at the edges: the clouds repeat the picture.
enum { OWN_SKY = 256 };
static float sky_lattice(unsigned x, unsigned y, unsigned seed) {
    unsigned h = x * 374761393u + y * 668265263u + seed * 2246822519u;
    h = (h ^ h >> 13) * 1274126177u;
    return ((h ^ h >> 16) & 0xffff) / 65535.f;
}
static float sky_noise(float u, float v, int cells, int octaves, unsigned seed) {
    float sum = 0, weight = .5f, total = 0;
    for (int o = 0; o < octaves; ++o, cells *= 2, weight *= .5f) {
        float x = u * cells, y = v * cells, fx = x - floorf(x), fy = y - floorf(y);
        int x0 = (int)floorf(x) % cells, y0 = (int)floorf(y) % cells, x1 = (x0 + 1) % cells, y1 = (y0 + 1) % cells;
        fx *= fx * (3 - 2 * fx); fy *= fy * (3 - 2 * fy);
        float a = sky_lattice(x0, y0, seed + o), b = sky_lattice(x1, y0, seed + o);
        float c = sky_lattice(x0, y1, seed + o), d = sky_lattice(x1, y1, seed + o);
        sum += weight * (a + (b - a) * fx + (c - a) * fy + (a - b - c + d) * fx * fy);
        total += weight;
    }
    return sum / total;
}
static float sky_ramp(float x, float lo, float hi) {
    x = fminf(1, fmaxf(0, (x - lo) / (hi - lo)));
    return x * x * (3 - 2 * x);
}
// The Moon's near side, north up: latitude, east longitude and radius of its seas in degrees (diameter in km / 60.6;
// the ocean, the northern sea and the irregular ones are chains of circles).
static const float moon_seas[][3] = {
    {34.7f, -14.9f, 19}, {27.3f, 18.4f, 11.5f}, {8.4f, 30.8f, 14.5f}, {16.2f, 59.1f, 8}, {-3, 51, 11}, {-13, 53, 8}, {-15.2f, 34.6f, 6},
    {13.2f, 4.1f, 5}, {1.6f, 1, 5}, {-20.6f, -15, 12}, {-24.5f, -38.6f, 7}, {-10.5f, -23, 8}, {7.8f, -30.6f, 10},
    {22, -55, 17}, {4, -49, 16}, {42, -56, 10}, {-9, -42, 11},
    {57, -30, 5}, {59, -18, 5}, {58, -5, 5}, {56, 8, 5}, {55, 22, 5}, {53, 34, 5}};
static float moon_sea(float x, float y, float rough) {
    float z2 = 1 - x * x - y * y, z = z2 > 0 ? sqrtf(z2) : 0, bright = 1;
    for (unsigned i = 0; i < sizeof moon_seas / sizeof *moon_seas; ++i) {
        float lat = moon_seas[i][0] * .01745329f, lon = moon_seas[i][1] * .01745329f;
        float d = x * cosf(lat) * sinf(lon) + y * sinf(lat) + z * cosf(lat) * cosf(lon);
        float away = acosf(fminf(1, fmaxf(-1, d))) * 57.29578f / moon_seas[i][2] + (rough - .5f) * 2.4f;
        bright *= sky_ramp(away, .55f, 1.3f);   // neighbours run into each other
    }
    return 1 - bright;
}
static void own_sky_pixels(unsigned char *out) {
    for (int y = 0; y < OWN_SKY; ++y) for (int x = 0; x < OWN_SKY; ++x, out += 4) {
        float u = (x + .5f) / OWN_SKY, v = (y + .5f) / OWN_SKY;
        float cloud = sky_ramp(sky_noise(u, v, 4, 6, 1), .28f, .72f);
        float shade = sky_noise(u, v, 6, 5, 21);
        float px = 2 * u - 1, py = 1 - 2 * v, mx = .93f * px + .367f * py, my = .93f * py - .367f * px;   // tilted 21.5 degrees
        float rough = sky_noise(u, v, 12, 5, 47), ground = sky_noise(u, v, 24, 4, 71);
        float seas = mx * mx + my * my < 1 ? moon_sea(mx, my, rough) * (.45f + .7f * ground) + .12f * (1 - ground) : 0;
        out[0] = (unsigned char)(255 * (.2f + .65f * shade));
        out[1] = (unsigned char)(255 * (1 - .09f * seas) + .5f);
        out[2] = 0;
        out[3] = (unsigned char)(255 * .95f * cloud);
    }
}

char *daynight_sky_shader(const uint32_t *tokens, uint32_t n, const SmResult *refl) {
    if (!enabled) return NULL;
#ifdef DN_SKY_PIXELS
    if (!daynight_sky_texture(DN_SKY_HASH)) return NULL;
#endif
    uint64_t hash = 1469598103934665603ull;
    for (size_t i = 0; i < 4 * (size_t)n; ++i) hash = (hash ^ ((const uint8_t *)tokens)[i]) * 1099511628211ull;
    // The base pass's complete vs_1_1 program (it pairs only with pass 1).
    if (refl->shader_type == SM_VERTEX) return hash == 0x43afa2430c786f3dull ? daynight_sky_patch_vertex(refl->msl) : NULL;
    return refl->shader_type == SM_PIXEL ? daynight_sky_patch(refl->msl, sky_pass(hash)) : NULL;
}

int render_target_is_cube(void); // render.m
int postfx_look_variant(const char *variant);
int daynight_sky_bind(id<MTLRenderCommandEncoder> encoder, id<MTLDevice> device, uint64_t hash, const char *source, uint64_t frame, id<MTLTexture> fallback, DaynightSkySampler fallback_sampler) {
    static uint64_t last;
    static unsigned sky_draws, night_draws;
    if (diag_on) {
        if (frame != last) {
            if (sky_draws && (last % 30 == 0 || diag_frame_wanted(last, "BOOT_DIAG_SHOTS"))) {
                diag_event("daynight_sky: frame=%llu n=%.6f sun_draws=%u sun_polys=%u sky_draws=%u night_draws=%u", (unsigned long long)last, sky_night(), sun_draws, sun_polys, sky_draws, night_draws);
                unsigned draws = 0, polys = 0;
                for (int i = 0; i < 32; ++i) {
                    draws += moon_flare_draws[i]; polys += moon_flare_polys[i];
                    if (moon_flare_polys[i]) diag_event("moon_flare: frame=%llu type=%d draws=%u polys=%u", (unsigned long long)last, i, moon_flare_draws[i], moon_flare_polys[i]);
                }
                diag_event("moon_flare: frame=%llu all_draws=%u all_polys=%u", (unsigned long long)last, draws, polys);
            }
            last = frame; sky_draws = night_draws = sun_draws = sun_polys = 0;
            memset(moon_flare_draws, 0, sizeof moon_flare_draws);
            memset(moon_flare_polys, 0, sizeof moon_flare_polys);
        }
        if (sun_context) ++sun_draws;
        if (moon_flare_context) ++moon_flare_draws[moon_flare_context - 1];
        if (sky_pass(hash)) ++sky_draws;
    }
    if (!enabled || !sky_pass(hash)) return 0;
#ifdef DN_SKY_PIXELS
    if (!daynight_sky_texture(DN_SKY_HASH)) return 0;
#endif
    // A replacement compile failure falls back to the translation. Count and
    // bind only when the selected, successfully compiled source has our inputs.
    if (!source || !strstr(source, "dn_tex [[texture(14)]]")) return 0;
    static id<MTLTexture> own, authored;
    static id<MTLSamplerState> sampler;
    static int attempted;
    if (!attempted) {
        attempted = 1;
        unsigned char *pixels = malloc(OWN_SKY * OWN_SKY * 4);
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:OWN_SKY height:OWN_SKY mipmapped:NO];
        if (pixels) own = [device newTextureWithDescriptor:desc];
        if (own) {
            own_sky_pixels(pixels);
            [own replaceRegion:MTLRegionMake2D(0, 0, OWN_SKY, OWN_SKY) mipmapLevel:0 withBytes:pixels bytesPerRow:OWN_SKY * 4];
        }
        free(pixels);
#ifdef DN_SKY_PIXELS
        desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:DN_SKY_WIDTH height:DN_SKY_HEIGHT mipmapped:NO];
        authored = [device newTextureWithDescriptor:desc];
        if (authored) [authored replaceRegion:MTLRegionMake2D(0, 0, DN_SKY_WIDTH, DN_SKY_HEIGHT) mipmapLevel:0 withBytes:dn_sky_pixels bytesPerRow:DN_SKY_WIDTH * 4];
#endif
        MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
        sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
        sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeRepeat;
        sampler = [device newSamplerStateWithDescriptor:sd];
    }
    // `ownsky`: what a player's build shows, held against this one.
    id<MTLTexture> texture = authored && !(diag_on && postfx_look_variant("ownsky")) ? authored : own;
    // The decoded dome colour is 0.5 x (0.02, 0.04, 0.07) at the horizon; the
    // night sky colour takes its place. Cloud emission stays at half level in
    // the shader; amplify the low-contrast face independently, with a shoulder
    // above 0.7 that approaches 0.95 without clipping the scene target.
    DaynightRecord night;
    daynight_night_record(&night);
    float k[12] = {texture && sampler ? sky_night() : 0, night.sky[0], night.sky[1], night.sky[2], -50000, 60000, 30000, 3.2f * night.sky[1] / 0.04f};
    uint32_t tod = M32(0x009B392Cu);
    if (k[0] > 0 && tod) {
        float light[3] = {MF32(tod + 0x180), MF32(tod + 0x184), MF32(tod + 0x188)};
        daynight_sky_moon(MF32(tod + 8), light, MF32(tod + 0xc), k + 4);
    }
    int neutral = dusk_zenith == 2 || (dusk_zenith == 1 && render_target_is_cube());
    if (diag_on && postfx_look_variant("zenithold")) neutral = 0;
    if (diag_on && postfx_look_variant("zenithsky")) neutral = 1;
    memcpy(k + 8, dusk_overhead[neutral], sizeof dusk_overhead[0]);
    [encoder setFragmentBytes:k length:sizeof k atIndex:6];
    [encoder setFragmentTexture:texture ?: fallback atIndex:14];
    [encoder setFragmentSamplerState:sampler ?: fallback_sampler(0, 0) atIndex:14];
    if (diag_on && k[0] > 0 && sky_pass(hash) == 1) ++night_draws;
    return 1;
}
#endif

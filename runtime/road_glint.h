#pragma once
// The sun glint of the road (worldreflect) and of the world normal-map surfaces (worldnormalmap), SpecularColour in c1.
// NFS_ROAD_GLINT: default steady; original draws the game's own glint.
//
// Eye: the game's vertex shader normalizes the eye vector at each vertex. The road has a vertex row about every 9 m, so
// next to the camera the interpolated direction is wrong by an amount that changes as each row passes, and the glint
// behind the car flashes about six times a second at speed. The road's vertex shader now hands over the vector itself,
// which interpolates exactly; the pixel shader normalizes it already.
//
// Shade: the composite of the ray-traced sun (rt_sun.m) darkens only the diffuse share of a pixel, so it cannot take out
// a glint the forward draw has added; the original shadow map scales both. The forward draw therefore reads the last
// frame's sun mask: static casters where this surface was on screen then, vehicle casters at the same pixel, because a
// car's shadow travels with the camera. Where last frame shows no such surface the glint stays.
//
// MatConsts: k[1..4] this frame's clip space to last frame's, k[5] = width, height, mask stride, shadow strength (0: no
// mask). Fragment texture 13 is the mask.
static int road_glint_steady(void) {
    static int steady = -1;
    if (steady < 0) { const char *e = getenv("NFS_ROAD_GLINT"); steady = !(e && !strcmp(e, "original")); }
    return steady;
}

static const char road_glint_msl[] =
"// sun glint (road_glint.h): x = static casters, y = vehicle casters, z = weight\n"
"static float3 glint_tap(texture2d<float> mask, float2 px, float w, float stride) {\n"
"    float2 at = (px - (floor(stride * 0.5f) + 0.5f)) / stride, f = fract(at);\n"
"    int2 cell = int2(floor(at)), limit = int2(mask.get_width(), mask.get_height()) - 1;\n"
"    float3 sum = float3(0.0f);\n"
"    for (int y = 0; y < 2; ++y) for (int x = 0; x < 2; ++x) {\n"
"        float4 m = mask.read(uint2(clamp(cell + int2(x, y), int2(0), limit)));\n"
"        float z = abs(m.z);\n"
"        float b = (x ? f.x : 1.0f - f.x) * (y ? f.y : 1.0f - f.y) * (z > 0.0f ? saturate(1.0f - abs(w - z) / (0.18f + 0.05f * w)) : 0.0f);\n"
"        sum += float3(m.x, m.w >= 0.0f ? 1.0f : 0.0f, 1.0f) * b;\n"
"    }\n"
"    return sum;\n"
"}\n"
"static float glint_scale(float4 pos, constant MatConsts &m, texture2d<float> mask) {\n"
"    float2 size = m.k[5].xy;\n"
"    if (!(size.x > 0.0f)) return 1.0f;\n"
"    float w = 1.0f / pos.w, light = 1.0f;\n"
"    float4 old = float4x4(m.k[1], m.k[2], m.k[3], m.k[4]) * float4(pos.x / size.x * 2.0f - 1.0f, 1.0f - pos.y / size.y * 2.0f, pos.z, 1.0f);\n"
"    if (!(old.w > 0.0f)) return 1.0f;\n"
"    float2 px = (old.xy / old.w * float2(0.5f, -0.5f) + 0.5f) * size;\n"
"    if (m.k[5].w > 0.0f) {\n"
"        float3 here = glint_tap(mask, pos.xy, w, m.k[5].z), last = float3(0.0f);\n"
"        if (all(px >= 0.0f) && all(px < size)) last = glint_tap(mask, px, old.w * w, m.k[5].z);\n"
"        float still = last.z > 1e-3f ? last.x / last.z : here.z > 1e-3f ? here.x / here.z : 1.0f;\n"
"        float cars = here.z > 1e-3f ? here.y / here.z : 1.0f;\n"
"        light = 1.0f - m.k[5].w * (1.0f - still * cars);\n"
"    }\n"
"    return light;\n"
"}\n";

// msl: a patched worldnormalmap / worldreflect PS (malloc'd). Returns it with the glint terms, or unchanged when the
// shader does not read as expected.
static char *road_glint_patch(char *msl) {
    if (!msl || !road_glint_steady()) return msl;
    char *s = strdup(msl);
    int ok = count(s, " = c[1];") == 1 && count(s, "[[buffer(4)]]") == 1;
    ok = ok && edit(&s, NULL, "struct MatConsts { float4 k[4]; };\n", "struct MatConsts { float4 k[16]; };\n", 0);
    ok = ok && edit(&s, NULL, "static void sm_body(", road_glint_msl, 1);
    ok = ok && edit(&s, NULL, " = c[1];", " = float4(c[1].xyz * si.glint, c[1].w);", 0);
    ok = ok && edit(&s, "struct SmPSIn", "};", "    float glint;\n", 1);
    ok = ok && edit(&s, "fragment SmPSStageOut sm_main(", "[[buffer(4)]]", "[[buffer(4)]], texture2d<float> sun_mask [[texture(13)]]", 0);
    ok = ok && edit(&s, "fragment SmPSStageOut sm_main(", "    SmPSOut so;\n",
                    "    si.glint = glint_scale(pi.pos, mk, sun_mask);\n", 1);
    if (!ok) { free(s); return msl; }
    free(msl);
    return s;
}

// msl: a worldreflect or worldnormalmap VS (malloc'd). Its eye vector leaves unnormalized (the PS normalizes it).
static char *road_eye_patch(char *msl) {
    if (!msl || !road_glint_steady()) return msl;
    const char *from = strstr(msl, ".xyz, -v0, c"), *to = strstr(msl, "// dp3 oT3.x, v4, r2"), *to4 = strstr(msl, "// dp3 oT4.x, v4, r3");
    int eye = from ? atoi(from + 12) : 0, out = to4 ? 4 : to ? 3 : 0;
    char old[64], rep[160];
    snprintf(old, sizeof old, "    r.texcoord%d = so.tex[%d];\n", out, out);
    snprintf(rep, sizeof rep, "    r.texcoord%d = float4(so.tex[%d].xyz * length(c[%d].xyz - si.v[0].xyz), so.tex[%d].w);\n", out, out, eye, out);
    char *s = strdup(msl);
    if (!eye || !out || !edit(&s, NULL, old, rep, 0)) { free(s); return msl; }
    free(msl);
    return s;
}

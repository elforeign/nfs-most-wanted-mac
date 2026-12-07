#include "render_internal.h"
#include "clearcoat.h"
#include "rt_paint.h"
#include "rt_scene.h"
#include "rt_shadow.h"
#include "rt_world.h"
#include <math.h>
#include <simd/simd.h>

enum { PAINT_FACES = 6, PAINT_QUEUE_SIZE = 4096 };
typedef struct {
    simd_float4x4 projection, inverse;
    simd_float4 eye;
} PaintFace;
typedef struct {
    simd_float4x4 inverse;
    simd_float4 raster;
    PaintFace faces[PAINT_FACES];
    simd_uint4 control;  // diagnostics, world mask
} PaintParams;

_Static_assert(sizeof(PaintFace) == 144 && sizeof(PaintParams) == 960, "Metal paint arguments");

int rt_paint_on, rt_paint_player_draw;
static uint32_t capture_cube;
static uint64_t captured[PAINT_FACES];
static PaintParams paint;
static uint32_t owner[PAINT_QUEUE_SIZE], queue_generation = 1;
static int gpu_failed;
int postfx_look_variant(const char *variant);
uint64_t diag_current_frame(void);

void rt_paint_init(void) {
    rt_paint_on = rt_paint_requested() && rt_world_enabled() &&
                  rt_scene_supported(mtl) && mtl.supportsRaytracingFromRender;
    capture_cube = 0;
    memset(captured, 0, sizeof captured);
}

void rt_paint_forget_cube(uint32_t cube) {
    if (capture_cube == cube) capture_cube = 0;
}

void rt_paint_capture_face(unsigned face, uint32_t cube) {
    if (M32(0x00925E90u) != 6 || M32(0x008EF998u) != 1) return;
    if (capture_cube != cube) {
        capture_cube = cube;
        memset(captured, 0, sizeof captured);
    }
    if (captured[face] == frame_serial) return;
    uint32_t platform = M32(0x00919DC0u + face * 0x70u);
    if (!platform) return;
    PaintFace next;
    memcpy(&next.projection, G + platform + 0x80, sizeof next.projection);
    float determinant = simd_determinant(next.projection);
    if (!isfinite(determinant) || fabsf(determinant) < 1e-9f) return;
    next.inverse = simd_inverse(next.projection);
    simd_float4 eye = next.inverse.columns[2];
    if (!isfinite(eye.w) || fabsf(eye.w) < 1e-8f) return;
    next.eye = eye / eye.w;
    paint.faces[face] = next;
    captured[face] = frame_serial;
}

int rt_paint_car(const Cpu *c) {
    if (M32(0x00925E90u) != 6 || M32(0x008EF998u) != 1 || M32(0x0092D884u) != 1 ||
        M32(c->esp + 4) != 0x00919650u || M32(c->esp + 36)) return 0;
    // Both OnRender calls pass CarRenderConn + 0x130 as the first wheel matrix.
    uint32_t call = M32(c->esp), wheel = M32(c->esp + 16);
    if ((call != 0x007511BAu && call != 0x0075114Du) || wheel < 0x130) return 0;
    uint32_t connection = wheel - 0x130;
    if (M32(connection + 0x44) != c->ecx) return 0;
    uint32_t handle = M32(connection + 0x30), list = M32(0x0092D87Cu);
    uint32_t player = list ? M32(list) : 0;
    uint32_t sim = player ? M32(player - 8) : 0;  // LocalPlayer's GetSimable
    uint32_t vtable = sim ? M32(sim) : 0;
    // The connection carries a WorldConn ID. ISimable slot 0x70 uses
    // PhysicsObject::GetWorldID, which returns the ID stored at +0x60.
    return handle && vtable && M32(vtable + 0x70) == 0x00686AF0u && M32(sim + 0x60) == handle;
}

void rt_paint_queue_append(unsigned index, int player) {
    if (index < PAINT_QUEUE_SIZE) owner[index] = player ? queue_generation : 0;
}

int rt_paint_queue_owner(uint32_t record) {
    if (record < 0x0093E878u || M32(0x00982A20u) != M32(0x009196B0u) ||
        (record - 0x0093E878u) % 0x44) return 0;
    unsigned index = (record - 0x0093E878u) / 0x44;
    if (index >= PAINT_QUEUE_SIZE || index >= M32(0x00982CDCu) || owner[index] != queue_generation || M32(record + 4)) return 0;
    uint32_t effect = M32(record + 16);
    if (!effect || M32(effect + 4) != 4) return 0;
    // Both draw paths skip the material setter when the record has no material.
    // Read the record so a preceding painted draw cannot admit this one.
    uint32_t material = M32(record + 24), diffuse = M32(record + 36);
    if (!material || !clearcoat_is_paint((const char *)G + material + 0x14, 28)) return 0;
    // The stock carbon-fibre wing is in the body solid and has its own diffuse.
    return !diffuse || M32(diffuse + 0x24) != 0x721AFF7Cu; // CARBONFIBRE
}

void rt_paint_queue_reset(void) {
    if (++queue_generation == 0) {
        memset(owner, 0, sizeof owner);
        queue_generation = 1;
    }
}

int rt_paint_ready(void) {
    if (!capture_cube || dev.tex[1] != capture_cube || capture_cube != M32(0x00982A30u) ||
        M32(0x008EF998u) != 1 || q_active || !rt_world_tlas() ||
        __atomic_load_n(&gpu_failed, __ATOMIC_RELAXED) ||
        dev.viewport[4] || dev.viewport[5] != 0x3f800000u || !dev.viewport[2] || !dev.viewport[3]) return 0;
    // Six faces normally cycle over six frames. After a reload or an interrupted
    // capture keep using the raster sample until all six transforms are current.
    for (unsigned i = 0; i < PAINT_FACES; ++i)
        if (!captured[i] || frame_serial - captured[i] > 12) return 0;
    RTSceneView view;
    if (!rt_scene_primary_view(&view) || (diag_on && postfx_look_variant("rtpaintoff"))) return 0;
    return 1;
}

int rt_paint_shader_hash(uint64_t hash) {
    switch (hash) {
    case 0x393123DA8B3EC17FULL: case 0x2CD941122737DDF5ULL:
    case 0xE3C84E78B9847542ULL: case 0x6F1A7154236357C9ULL:
    case 0xA8F9086D6BE6DB85ULL: return 1;
    default: return 0;
    }
}

static const char paint_msl[] =
"#include <metal_raytracing>\n"
"using namespace metal::raytracing;\n"
"struct PaintFace { float4x4 projection, inverse; float4 eye; };\n"
"struct PaintParams { float4x4 inverse; float4 raster; PaintFace faces[6]; uint4 control; };\n"
"static uint paint_face(float3 d, thread float2 &q) {\n"
"    float3 a = abs(d);\n"
"    if (a.x >= max(a.y, a.z)) { q = float2(d.x > 0 ? -d.z : d.z, d.y) / a.x; return d.x > 0 ? 0u : 1u; }\n"
"    if (a.y >= a.z) { q = float2(d.x, d.y > 0 ? -d.z : d.z) / a.y; return d.y > 0 ? 2u : 3u; }\n"
"    q = float2(d.z > 0 ? d.x : -d.x, d.y) / a.z; return d.z > 0 ? 4u : 5u;\n"
"}\n"
"static float3 paint_cube_dir(uint face, float2 q) {\n"
"    switch (face) {\n"
"    case 0: return float3(1,q.y,-q.x); case 1: return float3(-1,q.y,q.x);\n"
"    case 2: return float3(q.x,1,-q.y); case 3: return float3(q.x,-1,q.y);\n"
"    case 4: return float3(q.x,q.y,1); default: return float3(-q.x,q.y,-1);\n"
"    }\n"
"}\n"
"static float3 paint_reflect(float3 base, float3 cube_dir, float4 pixel, texturecube<float> cube, sampler s,\n"
"    instance_acceleration_structure world, constant PaintParams &k) {\n"
"    float3 unit_dir = cube_dir * rsqrt(max(dot(cube_dir, cube_dir), 1e-12f));\n"
"    gradientcube grad(dfdx(unit_dir), dfdy(unit_dir));\n"
"    if (!(dot(cube_dir,cube_dir)>1e-12f)) return base;\n"
"    float2 native_uv; uint face = paint_face(cube_dir, native_uv);\n"
"    float edge = max(abs(native_uv.x), abs(native_uv.y));\n"
"    if (edge >= .98f) return base;\n"
"    constant PaintFace &f = k.faces[face];\n"
"    float4 near = f.inverse * float4(native_uv,0,1);\n"
"    float3 direction = normalize(near.xyz / near.w - f.eye.xyz);\n"
"    float4 receiver = k.inverse * float4(pixel.xy*k.raster.xy+k.raster.zw,pixel.z,1);\n"
"    float3 position = receiver.xyz / receiver.w;\n"
"    ray r; r.origin = position; r.direction = direction; r.min_distance = .04f; r.max_distance = 100.f;\n"
"    intersector<instancing> q; q.assume_geometry_type(geometry_type::triangle); q.force_opacity(forced_opacity::opaque);\n"
"    auto hit = q.intersect(r,world,k.control.y);\n"
"    if (hit.type == intersection_type::none) return base;\n"
"    float3 point = position + direction * hit.distance;\n"
"    float4 clip = f.projection * float4(point,1);\n"
"    if (clip.w <= 0) return base;\n"
"    float2 uv = clip.xy / clip.w;\n"
"    edge = max(edge,max(abs(uv.x),abs(uv.y)));\n"
"    float shift = length(uv - native_uv);\n"
"    if (edge >= .98f || shift >= .18f || shift < .001f) return base;\n"
"    float3 offset = point - f.eye.xyz; float distance = length(offset);\n"
"    if (!(distance > .15f)) return base;\n"
"    r.origin = f.eye.xyz; r.direction = offset / distance; r.min_distance = .1f; r.max_distance = distance + .15f;\n"
"    auto visible = q.intersect(r,world,k.control.y);\n"
"    if (visible.type == intersection_type::none || visible.instance_id != hit.instance_id ||\n"
"        abs(visible.distance - distance) >= .15f) return base;\n"
"    float weight = (1.f-smoothstep(.90f,.98f,edge)) * (1.f-smoothstep(.10f,.18f,shift));\n"
"    float3 revised = cube.sample(s,normalize(paint_cube_dir(face,uv)),grad).rgb;\n"
"    float3 correction = weight * clamp(revised-base,-.125f,.125f);\n"
"    if (k.control.x && any(abs(correction) > .5f/255.f)) return mix(base,float3(1,0,1),weight);\n"
"    return base + correction;\n"
"}\n";

char *rt_paint_shader(const char *source) {
    const char *entry = "fragment Out sm_main(In pi [[stage_in]],";
    const char *native = "env = tex1.sample(smp1, pi.texcoord0.xyz);\n";
    const char *mapped = "tex1.sample(smp1, Rt).rgb";
    if (!source || !strstr(source, entry) || !strstr(source, native) || !strstr(source, mapped)) return NULL;
    NSMutableString *shader = [NSMutableString stringWithUTF8String:source];
    [shader replaceOccurrencesOfString:@(native) withString:@"env = tex1.sample(smp1, pi.texcoord0.xyz);\n"
        "    if (m.k[3].w <= 0.5f) env.rgb = paint_reflect(env.rgb,pi.texcoord0.xyz,pi.pos,tex1,smp1,paint_world,paint_k);\n"
        options:NSLiteralSearch range:NSMakeRange(0,shader.length)];
    [shader replaceOccurrencesOfString:@(mapped) withString:
        @"paint_reflect(tex1.sample(smp1,Rt).rgb,Rt,pi.pos,tex1,smp1,paint_world,paint_k)"
        options:NSLiteralSearch range:NSMakeRange(0,shader.length)];
    NSRange signature = [shader rangeOfString:@(entry)];
    [shader insertString:@" instance_acceleration_structure paint_world [[buffer(25)]], constant PaintParams &paint_k [[buffer(26)]],"
        atIndex:NSMaxRange(signature)];
    [shader insertString:@(paint_msl) atIndex:signature.location];
    return strdup(shader.UTF8String);
}

void rt_paint_bind(id<MTLRenderCommandEncoder> encoder, const float fixup[2]) {
    static uint64_t camera_frame;
    float sx = 2.f/dev.viewport[2], sy = -2.f/dev.viewport[3];
    simd_float4 viewport = {sx, sy, -1.f-sx*dev.viewport[0]-fixup[0], 1.f-sy*dev.viewport[1]-fixup[1]};
    if (camera_frame != frame_serial) {
        RTSceneView view;
        simd_float4x4 vp;
        if (!rt_scene_primary_view(&view)) return;
        memcpy(&vp, view.vp, sizeof vp);
        paint.inverse = simd_inverse(vp);
        paint.control = (simd_uint4){diag_on && postfx_look_variant("rtpaintmask"), RT_WORLD_DIRECTIONAL_MASK};
        camera_frame = frame_serial;
        if (diag_on && (frame_serial % 120 == 0 || paint.control.x || diag_shot_due(diag_current_frame()+1)))
            diag_event("ray paint: frame=%llu player=1 mask=%u", (unsigned long long)frame_serial, paint.control.x);
    }
    paint.raster = viewport;
    static __weak id<MTLCommandBuffer> registered;
    if (registered != cmd) {
        NSArray *children = rt_world_blas();
        registered = cmd;
        [cmd addCompletedHandler:^(id<MTLCommandBuffer> done) {
            (void)children.count;
            if (done.status == MTLCommandBufferStatusError && !__atomic_exchange_n(&gpu_failed, 1, __ATOMIC_RELAXED))
                fprintf(stderr,"ray paint: disabled after GPU error: %s\n", done.error.localizedDescription.UTF8String);
        }];
    }
    rt_shadow_world_resources(encoder);
    [encoder setFragmentAccelerationStructure:rt_world_tlas() atBufferIndex:25];
    [encoder setFragmentBytes:&paint length:sizeof paint atIndex:26];
}

#include "game_select.h"
#include "render_gbuffer.h"
#include "rt_path.h"
#include "render_internal.h"
#include "materials.h"
#include "rt_bounce.h"
#include "rt_shadow.h"
#include "rt_sun.h"
#include <math.h>
#include <simd/simd.h>

// With the diagnostic armed, the wide record's unused diffuse bytes carry
// the material index and an independent survey of clip W in 1/64 units.
static float roadmask_seconds;
static NSString *const roadmask_pack_msl =
@"inline uint3 gb_roadmask(uint material, float reciprocal_w) {\n"
 " float w=64.f/reciprocal_w;\n"
 " if(!(w>=1.f && w<16383.5f))return uint3(0);\n"
 " uint packed=material|(uint(rint(w))<<10);\n"
 " return uint3(packed&255u,(packed>>8)&255u,packed>>16); }\n";

static NSString *const surface_msl =
@"struct GBVertex { float4x4 previous; float4 raster; };\n"
 "struct GBPixel { float4 motion, geometry; uint roughness, allow_motion, material; };\n"
 "#if GB_COMPACT\n"
 "constant int gb_motion_invalid=-64;\n"
 "constant float gb_motion_scale=.25f;\n"
 "#else\n"
 "constant int gb_motion_invalid=-1024;\n"
 "constant float gb_motion_scale=1.f;\n"
 "#endif\n"
 "inline GBRecord gb_pack(float3 previous,float4 pixel,float3 base,constant GBPixel &k) {\n"
 // Raster W is the reciprocal clip W interpolated within the current
 // triangle. A perspective plane makes it affine in screen x/y. Its two
 // slopes and the camera ray origin give the plane equation directly.
 " float q=pixel.w; float2 dq=float2(dfdx(q),dfdy(q));\n"
 " if(!(q>0.f) || k.geometry.x==0.f || !all(isfinite(dq)))return GBRecord(0);\n"
 " float3 n=-float3(dq*k.geometry.xy,q-dot(dq,pixel.xy-k.geometry.zw));\n"
 " n/=abs(n.x)+abs(n.y)+abs(n.z);\n"
 " float2 oct=n.z<0.f?(1.f-abs(n.yx))*select(float2(1.f),float2(-1.f),n.xy<0.f):n.xy;\n"
 " uint2 enc=uint2(rint(saturate(oct*.5f+.5f)*255.f));\n"
 " int2 motion=int2(gb_motion_invalid);\n"
 " if(k.allow_motion && previous.z>0.f) {\n"
 "   float2 last=fma(previous.xy/previous.z,k.motion.xy,k.motion.zw);\n"
 "   float2 delta=last-pixel.xy*4.f;\n"
 "   delta*=gb_motion_scale;\n"
 "   if(all(abs(delta)<=float(-gb_motion_invalid-1)))motion=int2(rint(delta));\n"
 " }\n"
 "#if GB_COMPACT\n"
 " return enc.x | enc.y<<8 | k.roughness<<16 | (uint(motion.x)&127u)<<18 | (uint(motion.y)&127u)<<25;\n"
 "#else\n"
 " #if GB_ROADMASK\n"
 " uint3 rgb=gb_roadmask(k.material,q);\n"
 " #else\n"
 " #if GB_PATH\n"
 " bool missing=base.r<0.f;\n"
 " uint3 rgb=uint3(rint(saturate(missing?float3(1.f):base)*255.f));\n"
 " if(k.material&8u) {\n"
 "   uint material=k.material&7u;\n"
 "   if(missing && material!=GB_PATH_GLASS)material=GB_PATH_RASTER;\n"
 "   rgb.g=(rgb.g&248u)|material;\n"
 // Blended glass keeps the underlying hardware depth. Pack its own pixel
 // depth in place of motion so the trace starts on the visible pane.
 "   if(material==GB_PATH_GLASS)return uint2(enc.x|enc.y<<8|rgb.r<<16|rgb.g<<24,\n"
 "      rgb.b|k.roughness<<8|uint(rint(saturate(pixel.z)*4194303.f))<<10);\n"
 " }\n"
 " #else\n"
 " uint3 rgb=uint3(rint(saturate(base)*255.f));\n"
 " #endif\n"
 " #endif\n"
 " return uint2(enc.x | enc.y<<8 | rgb.r<<16 | rgb.g<<24,\n"
 "   rgb.b | k.roughness<<8 | (uint(motion.x)&2047u)<<10 | (uint(motion.y)&2047u)<<21);\n"
 "#endif\n"
 "}\n";

static NSRegularExpression *gb_regex(NSString *pattern) {
    return [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:NULL];
}
static NSTextCheckingResult *gb_match(NSString *source, NSString *pattern) {
    return [gb_regex(pattern) firstMatchInString:source options:0 range:NSMakeRange(0, source.length)];
}
static NSString *gb_group(NSString *source, NSTextCheckingResult *match, NSUInteger i) {
    return [source substringWithRange:[match rangeAtIndex:i]];
}
static BOOL gb_fields(NSMutableString *source, NSString *type, NSString *fields) {
    NSTextCheckingResult *found = gb_match(source, [NSString stringWithFormat:@"\\bstruct\\s+%@\\s*\\{[^}]*\\}", type]);
    if (!found) return NO;
    [source insertString:fields atIndex:NSMaxRange(found.range)-1];
    return YES;
}

static NSString *const gb_varyings =
@"\n float3 gb_previous [[user(gb_previous)]];\n";

static NSString *gb_stage_position(NSString *source, NSString *type) {
    NSTextCheckingResult *pos = gb_match(source, [NSString stringWithFormat:
        @"\\bstruct\\s+%@\\s*\\{[^}]*?\\bfloat4\\s+(\\w+)\\s*\\[\\[position\\]\\]",type]);
    return pos ? gb_group(source, pos, 1) : nil;
}

static NSString *gb_diffuse(NSString *head, NSString *body, NSString *input, const SmResult *ps) {
    // Retail world and car effects bind the diffuse map at s0. Read its
    // coordinates from the actual shader. In particular, MW car PS2 uses t1.
    NSTextCheckingResult *texture = gb_match(head, @"texture2d\\s*<[^>]+>\\s*(\\w+)\\s*\\[\\[texture\\(0\\)\\]\\]");
    NSTextCheckingResult *sampler = gb_match(head, @"\\bsampler\\s+(\\w+)\\s*\\[\\[sampler\\(0\\)\\]\\]");
    if (!texture || !sampler) return nil;
    NSString *tex = gb_group(head, texture, 1), *smp = gb_group(head, sampler, 1);
    NSTextCheckingResult *uv = gb_match(body, [NSString stringWithFormat:
        @"\\b%@\\.sample\\(\\s*%@\\s*,\\s*(%@\\.\\w+)\\.xy", tex, smp, input]);
    NSString *coord = uv ? gb_group(body, uv, 1) : nil;
    if (!coord) {
        NSTextCheckingResult *sample = gb_match(head,
            @"\\btex0\\.sample\\(\\s*smp0\\s*,\\s*\\(?(si\\.tex\\[\\d\\]|\\w+)\\)?\\.xy");
        NSString *arg = sample ? gb_group(head, sample, 1) : nil;
        if (arg && ![arg hasPrefix:@"si."]) {
            NSTextCheckingResult *rhs = gb_match(head, [NSString stringWithFormat:
                @"\\b%@\\s*=\\s*(si\\.tex\\[\\d\\])",arg]);
            arg = rhs ? gb_group(head, rhs, 1) : nil;
        }
        if (arg) {
            unsigned slot = [arg characterAtIndex:7] - '0';
            if (slot < 8 && (ps->varyings_read & (1u << (SM_VARY_TEXCOORD0 + slot))))
                coord = [NSString stringWithFormat:@"%@.texcoord%u", input, slot];
        }
    }
    if (!coord && gb_match(head, @"\\btexcoord0\\s*\\[\\[user\\(texcoord0\\)"))
        coord = [input stringByAppendingString:@".texcoord0"];
    if (!coord) return nil;
    NSString *bias = [head containsString:@"bias(aux.lodbias[0])"] ? @",bias(aux.lodbias[0])" : @"";
    return [NSString stringWithFormat:@"float3(%@.sample(%@,%@.xy%@).rgb)", tex, smp, coord, bias];
}

static NSString *render_gbuffer_source(NSString *source, const SmResult *reflection, int mode) {
    BOOL vertex = reflection->shader_type == SM_VERTEX;
    NSTextCheckingResult *entry = gb_match(source, vertex ? @"\\bvertex\\s+(\\w+)\\s+sm_main\\s*\\("
                                                        : @"\\bfragment\\s+(\\w+)\\s+sm_main\\s*\\(");
    if (!entry) return nil;
    NSString *type = gb_group(source, entry, 1);
    NSUInteger args = NSMaxRange(entry.range);
    NSRange brace = [source rangeOfString:@"{" options:0 range:NSMakeRange(args, source.length - args)];
    if (brace.location == NSNotFound) return nil;
    NSRange close = [source rangeOfString:@")" options:NSBackwardsSearch range:NSMakeRange(args, brace.location - args)];
    if (close.location == NSNotFound) return nil;
    NSUInteger end = NSMaxRange(brace), depth = 1;
    for (; end < source.length && depth; ++end) {
        unichar ch = [source characterAtIndex:end];
        if (ch == '{') ++depth;
        if (ch == '}') --depth;
    }
    if (depth) return nil;
    NSMutableString *head = [[source substringToIndex:entry.range.location] mutableCopy];
    NSString *early_tests = @"[[early_fragment_tests]] ";
    BOOL early = !vertex && [head hasSuffix:early_tests];
    if (early) [head deleteCharactersInRange:NSMakeRange(head.length - early_tests.length, early_tests.length)];
    NSString *signature = [source substringWithRange:NSMakeRange(args, close.location - args)];
    NSString *body = [source substringWithRange:NSMakeRange(NSMaxRange(brace), end - NSMaxRange(brace) - 1)];
    int path = 0;
#ifndef GBUFFER_TEST
    path = rt_path_materials();
    if (path) [head appendFormat:@"\n#define GB_PATH_GLASS %du\n#define GB_PATH_RASTER %du\n",
        RT_PATH_GLASS, RT_PATH_RASTER];
#endif
    [head appendFormat:@"\n#define GB_COMPACT %d\n#define GB_ROADMASK %d\n#define GB_PATH %d\ntypedef %@ GBRecord;\n",
        render_gbuffer_compact, roadmask_seconds > 0, path, render_gbuffer_compact ? @"uint" : @"uint2"];
    NSString *pixel = nil;
    if (vertex || mode == GBUFFER_SURFACE) {
        NSString *input = nil;
        if (!vertex) {
            NSTextCheckingResult *stage = gb_match(signature, @"(\\w+)\\s+(\\w+)\\s*\\[\\[stage_in\\]\\]");
            if (!stage) return nil;
            NSString *stage_type = gb_group(signature, stage, 1);
            NSString *position = gb_stage_position(head, stage_type);
            if (!position || !gb_fields(head, stage_type, gb_varyings)) return nil;
            input = gb_group(signature, stage, 2);
            NSString *diffuse = render_gbuffer_compact || roadmask_seconds > 0 ? @"float3(0)" :
                gb_diffuse([head stringByAppendingString:signature], body, input, reflection);
            if (!diffuse) diffuse = path ? @"float3(-1.f)" : @"float3(1.f)";
            pixel = [NSString stringWithFormat:@"gb_pack(%@.gb_previous,%@.%@,%@,gb_pixel)",
                input, input, position, diffuse];
        } else if (!gb_fields(head, type, gb_varyings)) return nil;
        signature = [signature stringByAppendingString:vertex ?
            @", constant GBVertex &gb_vertex [[buffer(24)]]" :
            @", constant GBPixel &gb_pixel [[buffer(22)]]"];
        if (roadmask_seconds > 0) [head appendString:roadmask_pack_msl];
        [head appendString:surface_msl];
    }
    BOOL scalar = !vertex && ([type isEqualToString:@"float4"] || [type isEqualToString:@"half4"]);
    NSString *out_type = type;
    if (scalar) {
        out_type = @"GBOut";
        [head appendFormat:@"\nstruct GBOut { %@ color [[color(0)]]; GBRecord gb [[color(4)]]; };\n", type];
    } else if (!vertex) {
        // Translated output structs precede the added source at the end of the header.
        NSString *field = render_gbuffer_compact ? @"\n uint gb [[color(4)]];\n" : @"\n uint2 gb [[color(4)]];\n";
        if (!gb_fields(head, type, field)) return nil;
    }
    NSRegularExpression *returns = gb_regex(@"\\breturn\\s+([^;]+);");
    NSArray<NSTextCheckingResult *> *hits = [returns matchesInString:body options:0 range:NSMakeRange(0, body.length)];
    if (!hits.count) return nil;
    NSMutableString *patched = [body mutableCopy];
    for (NSTextCheckingResult *hit in [hits reverseObjectEnumerator]) {
        NSString *value = gb_group(body, hit, 1);
        NSString *replace;
        if (vertex) {
            if (!gb_match(value, @"^\\w+$")) return nil;
            // Use the vertex's own clip point before the D3D half-pixel shift.
            // Geometry derivatives stay on that primitive even at a depth edge.
            NSString *pos = gb_stage_position(head, type);
            if (!pos) return nil;
            replace = [NSString stringWithFormat:
                @"{ float4 clip=%@.%@; clip.xy-=gb_vertex.raster.xy*clip.w;"
                 " %@.gb_previous=(gb_vertex.previous*clip).xyw; return %@; }",
                 value, pos, value, value];
        } else if (scalar) {
            replace = [NSString stringWithFormat:@"return GBOut{%@,%@};", value, pixel ?: @"GBRecord(0)"];
        } else {
            replace = [NSString stringWithFormat:@"{ %@ gb_out=(%@); gb_out.gb=%@; return gb_out; }",
                type, value, pixel ?: @"GBRecord(0)"];
        }
        [patched replaceCharactersInRange:hit.range withString:replace];
    }
    [head appendFormat:@"%@%@ %@ sm_main(%@){%@}%@", early ? early_tests : @"", vertex ? @"vertex" : @"fragment", out_type, signature, patched,
        [source substringFromIndex:end]];
    return head;
}

// Each entry keeps the native depth alongside the packed per-sample output.
typedef struct {
    id<MTLTexture> color, depth, surface;
    uint64_t used, cleared, incomplete;
} GBufferTarget;
static GBufferTarget targets[2];
int render_gbuffer_on;
int render_gbuffer_compact;
#if NFS_GAME == NFS_GAME_MW
static int detach_after_post;
static uint64_t post_done_frame = UINT64_MAX;

void render_gbuffer_post_done(void) {
#ifndef GBUFFER_TEST
    if (roadmask_seconds > 0) render_gbuffer_capture_roadmask();
#endif
    if (detach_after_post) post_done_frame = frame_serial;
}
#endif

id<MTLTexture> render_gbuffer_for_scene(id<MTLTexture> color, id<MTLTexture> depth) {
    if (!render_gbuffer_on || !color || !depth) return nil;
    // The display and FP16 world phases can both clear a sidecar with the
    // same depth attachment. Only the scene colour identifies its writer.
    for (unsigned i = 0; i < 2; ++i)
        if (targets[i].color == color && targets[i].depth == depth &&
            targets[i].cleared == frame_serial && targets[i].incomplete != frame_serial)
            return targets[i].surface;
    return nil;
}

static NSString *gb_roadmask_reader(BOOL ms) {
    return [NSString stringWithFormat:
        @"#include <metal_stdlib>\nusing namespace metal;\n"
         "inline uint packed(uint2 gb) { return (gb.x>>16)|((gb.y&255u)<<16); }\n"
         "vertex float4 roadmask_vs(uint v [[vertex_id]]) {"
         " float2 p=float2((v<<1)&2,v&2);return float4(p*float2(2,-2)+float2(-1,1),0,1); }\n"
         "fragment void read_roadmask(float4 pos [[position]],%@ g [[texture(0)]],%@ z [[texture(1)]],"
         "device uint4 *out [[buffer(0)]]) {\n"
         " uint2 p=uint2(pos.xy);\n"
         " uint record=packed(%@); float raw=%@; uint material=record&1023u;\n"
         " %@"
         " out[p.y*g.get_width()+p.x]=uint4(material,as_type<uint>(raw),record>>10,0); }\n",
        ms ? @"texture2d_ms<uint,access::read>" : @"texture2d<uint,access::read>",
        ms ? @"depth2d_ms<float,access::read>" : @"depth2d<float,access::read>",
        ms ? @"g.read(p,0).xy" : @"g.read(p).xy", ms ? @"z.read(p,0)" : @"z.read(p)",
        // Resolved RGB mixes the samples. Omit pixels with mixed material
        // coverage, even when the closest sample happens to be road.
        ms ? @"for (uint s=1;s<g.get_num_samples();++s) {"
              " uint other=packed(g.read(p,s).xy); if((other&1023u)!=material)material=0;"
              " float d=z.read(p,s); if(d<raw){raw=d;record=other;}}\n" : @""];
}

static id<MTLRenderPipelineState> gb_roadmask_pipeline(id<MTLDevice> device, id<MTLLibrary> library, NSError **error) {
    if (!library) return nil;
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = [library newFunctionWithName:@"roadmask_vs"];
    p.fragmentFunction = [library newFunctionWithName:@"read_roadmask"];
    p.colorAttachments[0].pixelFormat = MTLPixelFormatR8Unorm;
    p.colorAttachments[0].writeMask = MTLColorWriteMaskNone;
    return [device newRenderPipelineStateWithDescriptor:p error:error];
}

static void gb_roadmask_read(id<MTLCommandBuffer> cb, id<MTLRenderPipelineState> reader, id<MTLTexture> tile,
                            id<MTLTexture> surface, id<MTLTexture> depth, id<MTLBuffer> out) {
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = tile;
    p.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    p.colorAttachments[0].storeAction = MTLStoreActionDontCare;
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:reader];
    [e setFragmentTexture:surface atIndex:0];
    [e setFragmentTexture:depth atIndex:1];
    [e setFragmentBuffer:out offset:0 atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}

#ifndef GBUFFER_TEST
static GBufferTarget *target_for_texture(id<MTLTexture> texture) {
    if (!texture) return NULL;
    for (unsigned i = 0; i < 2; ++i)
        if (targets[i].surface == texture) return &targets[i];
    return NULL;
}

void render_gbuffer_init(void) {
    const char *value = getenv("NFS_GBUFFER");
    render_gbuffer_on = value ? (!strcmp(value, "1") || !strcmp(value, "on")) : rt_shadow_requested();
#if NFS_GAME == NFS_GAME_MW
    extern int car_lamp_reflections_on;
    render_gbuffer_on |= car_lamp_reflections_on;
    value = getenv("NFS_GBUFFER_COMPACT");
    render_gbuffer_compact = !value || !*value || !strcmp(value, "1") || !strcmp(value, "on");
    if (rt_path_requested()) {
        render_gbuffer_on = 1;
        render_gbuffer_compact = 0;
    }
    value = getenv("NFS_GBUFFER_DETACH_AFTER_POST");
    detach_after_post = !value || !*value || !strcmp(value, "1") || !strcmp(value, "on");
    if (render_gbuffer_on) temporal_state_request(1);
#else
    render_gbuffer_on |= rt_sun_requested() && mtl.supportsRaytracingFromRender;
    render_gbuffer_on |= rt_path_requested();
#endif
    value = diag_on ? getenv("BOOT_DIAG_ROADMASK") : NULL;
    if (value) {
        char *end;
        float seconds = strtof(value, &end);
        if (end != value && !*end && isfinite(seconds) && seconds > 0) {
            roadmask_seconds = seconds;
            render_gbuffer_on = 1;
            render_gbuffer_compact = 0;
        }
    }
}

static uint32_t scene_view(void) {
#if NFS_GAME == NFS_GAME_PRIVATE
    if (M32(0x00A99BBCu) != 6) return 0;
    Obj *color = obj(dev.rt[0]), *depth = obj(dev.ds);
    if (!color || !depth) return 0;
    if ((color->parent ?: dev.rt[0]) != M32(0x00AB04F4u) ||
        (depth->parent ?: dev.ds) != M32(0x00AB04F8u)) return 0;
    extern uint32_t carbon_splitworld_effect_view(void);
    return carbon_splitworld_effect_view() ?: 0x00B4AF90u;
#else
    if (M32(0x00925E90u) != 6 || dev.rt[0] != dev.backbuffer || dev.ds != dev.autodepth) return 0;
    uint32_t desc = M32(0x00982A20u);
    if (!desc || M32(desc) || (M32(desc+4) != 1 && M32(desc+4) != 2)) return 0;
    uint32_t view = 0x009195E0u + M32(desc+4)*0x70u;
    return M32(view+0x60) == desc ? view : 0;
#endif
}
id<MTLTexture> render_gbuffer_prepare(id<MTLTexture> color, id<MTLTexture> depth) {
#if NFS_GAME == NFS_GAME_MW
    if (post_done_frame == frame_serial) return nil;
#endif
    if (!color || !depth || !scene_view() || color.sampleCount != depth.sampleCount ||
        color.width != depth.width || color.height != depth.height) return nil;
    GBufferTarget *target = targets[0].used < targets[1].used ? &targets[0] : &targets[1];
    for (unsigned i = 0; i < 2; ++i)
        if (targets[i].color == color && targets[i].depth == depth) { target = &targets[i]; break; }
    if (!target->surface || target->color != color || target->depth != depth) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:render_gbuffer_format()
            width:color.width height:color.height mipmapped:NO];
        d.storageMode = MTLStorageModePrivate;
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        if (color.sampleCount > 1) {
            d.textureType = MTLTextureType2DMultisample;
            d.sampleCount = color.sampleCount;
        }
        id<MTLTexture> surface = [mtl newTextureWithDescriptor:d];
        if (!surface) return nil;
        surface.label = @"Scene surface data";
        *target = (GBufferTarget){.color=color, .depth=depth, .surface=surface};
    }
    target->used = frame_serial;
    return target->surface;
}
void render_gbuffer_attach(MTLRenderPassDescriptor *pass, id<MTLTexture> surface, int clear) {
    GBufferTarget *target = target_for_texture(surface);
    if (!surface || !target) return;
    MTLRenderPassColorAttachmentDescriptor *attachment = pass.colorAttachments[GBUFFER_ATTACHMENT];
    attachment.texture = surface;
    attachment.loadAction = clear || target->cleared != frame_serial ? MTLLoadActionClear : MTLLoadActionLoad;
    attachment.clearColor = MTLClearColorMake(0,0,0,0);
    attachment.storeAction = MTLStoreActionStore;
    target->cleared = frame_serial;
}
void render_gbuffer_incomplete(id<MTLTexture> buffer) {
    GBufferTarget *target = target_for_texture(buffer);
    if (target) target->incomplete = frame_serial;
}
enum { GB_NEUTRAL = 1, GB_CAR = 2 };
static const struct {
    const char *effect;
    unsigned roughness;
    BOOL car, deformed;
} gb_families[] = {
    {"IDI_WORLD_FX/", GB_NEUTRAL, NO},
    {"IDI_WORLDMIN_FX/", GB_NEUTRAL, NO},
    {"IDI_WORLDNOFOG_FX/", GB_NEUTRAL, NO},
    {"IDI_WORLDNORMALMAP_FX/", GB_NEUTRAL, NO},
    {"IDI_WORLDNORMALMAPNOFOG_FX/", GB_NEUTRAL, NO},
    {"IDI_WORLDREFLECT_FX/", GB_NEUTRAL, NO},
    {"IDI_WORLDPRELIT_FX/", GB_NEUTRAL, NO},
    {"IDI_WORLDBONE_FX/", GB_NEUTRAL, NO, YES},
    {"IDI_TREE_FX/", GB_NEUTRAL, NO, YES},
    {"IDI_GLOSSYWINDOW_FX/", GB_NEUTRAL, NO},
    {"IDI_WATERSHADER_FX/", GB_NEUTRAL, NO},
    {"IDI_CAR_FX/", GB_NEUTRAL, YES},
    {"IDI_CARNORMALMAP_FX/", GB_NEUTRAL, YES},
};
static unsigned family;
static unsigned gb_path_class(const char *effect, BOOL car) {
#if NFS_GAME == NFS_GAME_MW
    if (car) return mat_path_car_class();
#else
    // Carbon's vehicle diffuse map leaves body colour to the forward shader.
    if (car) return RT_PATH_RASTER;
#endif
    if (!strcmp(effect,"IDI_GLOSSYWINDOW_FX/")) return RT_PATH_GLASS;
    if (!strcmp(effect,"IDI_WORLDREFLECT_FX/")) return RT_PATH_ROAD;
    if (!strcmp(effect,"IDI_WORLDPRELIT_FX/")) return RT_PATH_PRELIT;
    return RT_PATH_MATTE;
}
int render_gbuffer_draw_mode(const uint32_t *rs, unsigned primitive) {
    if (!rs[7]) return GBUFFER_PRESERVE;
    BOOL depth_surface = rs[14] || rs[23] == 3;
    BOOL opaque = !rs[27] && depth_surface;
#if NFS_GAME == NFS_GAME_MW
    BOOL path_glass = !opaque && rt_path_scaled() && rt_path_materials() && roadmask_seconds <= 0;
#else
    BOOL path_glass = NO;
#endif
    if ((opaque || path_glass) && (rs[168]&7) && primitive >= 4) {
        extern char diag_fx_pass[];
        for (family = 0; family < sizeof gb_families/sizeof *gb_families; ++family) {
            const char *prefix = gb_families[family].effect;
            if (strncmp(diag_fx_pass, prefix, strlen(prefix))) continue;
            if (opaque) return GBUFFER_SURFACE;
#if NFS_GAME == NFS_GAME_MW
            if (gb_path_class(prefix,gb_families[family].car) == RT_PATH_GLASS) return GBUFFER_SURFACE;
#endif
            break;
        }
    }
    return rs[14] ? GBUFFER_INVALIDATE : GBUFFER_PRESERVE;
}
static dispatch_queue_t gb_compile_queue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("nfs.surface-shaders",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));
    });
    return queue;
}
unsigned render_gbuffer_compile(GBufferStage *stage, const SmResult *reflection, NSString *source,
                                int mode, BOOL wait) {
    // The draw path enqueues once. A loading worker thread may complete the same
    // stage inline or wait for its compiler without blocking the draw thread.
    unsigned status = GBUFFER_STAGE_NEW;
    BOOL first = __atomic_compare_exchange_n(&stage->status,&status,GBUFFER_STAGE_PENDING,
                                             false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE);
    if (!first && (!wait || status != GBUFFER_STAGE_PENDING)) return status;
    SmResult r = {.shader_type=reflection->shader_type,.varyings_read=reflection->varyings_read};
    void (^compile)(void) = ^{
        dispatch_once(&stage->once, ^{
            @autoreleasepool {
                NSError *error = nil;
                NSString *transformed = source ? render_gbuffer_source(source,&r,mode) : nil;
                id<MTLLibrary> lib = transformed ? pipeline_library_source(transformed,"gbuffer",&error) : nil;
                stage->function = [lib newFunctionWithName:@"sm_main"];
                __atomic_store_n(&stage->status,stage->function ? GBUFFER_STAGE_READY : GBUFFER_STAGE_FAILED,__ATOMIC_RELEASE);
                if (!stage->function && diag_on)
                    diag_event("gbuffer: export unavailable stage=%d mode=%d error=%s",r.shader_type,mode,
                        error.localizedDescription.UTF8String ?: "unsupported stage signature");
            }
        });
    };
    if (!wait) {
        dispatch_async(gb_compile_queue(),compile);
        return GBUFFER_STAGE_PENDING;
    }
    compile();
    return __atomic_load_n(&stage->status,__ATOMIC_ACQUIRE);
}

typedef struct { simd_float4x4 previous; simd_float4 raster; } GBVertex;
typedef struct { simd_float4 motion, geometry; uint32_t roughness, allow_motion, material; } GBPixel;
_Static_assert(sizeof(GBVertex) == 80 && sizeof(GBPixel) == 48, "G-buffer shader argument alignment");

static simd_float4x4 gb_matrix(const float *p) {
    simd_float4x4 matrix;
    memcpy(&matrix, p, sizeof matrix);
    return matrix;
}
static BOOL gb_finite(simd_float4x4 m) {
    for (unsigned i = 0; i < 4; ++i)
        for (unsigned j = 0; j < 4; ++j)
            if (!isfinite(m.columns[i][j])) return NO;
    return YES;
}

typedef struct {
    char magic[4];
    uint32_t width, height, samples;
    uint64_t frame;
    uint32_t viewport[4];
    float sim, raster[2], view[16], projection[16];
    uint32_t materials;
} RoadMaskHeader;
_Static_assert(sizeof(RoadMaskHeader) == 184, "GBF3 header layout");

enum { ROADMASK_MATERIALS = 1023 };
typedef struct {
    uint32_t shader, texture;
    char effect[64];
} RoadMaskMaterial;

static RoadMaskHeader roadmask_header;
static RoadMaskMaterial roadmask_materials[ROADMASK_MATERIALS];
static id<MTLTexture> roadmask_surface;
static BOOL roadmask_captured;
#if NFS_GAME == NFS_GAME_MW
static float roadmask_race_start = -1;
#endif

static float roadmask_sim(void) {
#if NFS_GAME == NFS_GAME_MW
    return M32(0x00925E90u) == 6 && roadmask_race_start >= 0 ?
        MF32(0x009885D8u) - roadmask_race_start : -1;
#else
    return M32(0x00A99BBCu) == 6 ? MF32(0x00B4CFD8u) : -1;
#endif
}

static unsigned roadmask_material(id<MTLTexture> buffer, uint32_t platform, const SmVSAux *raster) {
    float sim = roadmask_sim();
    if (roadmask_captured || !(sim >= roadmask_seconds)) return 0;
    if (roadmask_header.frame != frame_serial) {
        roadmask_surface = buffer;
        roadmask_header = (RoadMaskHeader){
            .magic={'G','B','F','3'}, .width=(uint32_t)buffer.width, .height=(uint32_t)buffer.height,
            .samples=(uint32_t)buffer.sampleCount, .frame=frame_serial, .sim=sim,
            .raster={raster->pos_fixup[0],raster->pos_fixup[1]}
        };
        memcpy(roadmask_header.viewport,dev.viewport,sizeof roadmask_header.viewport);
        memcpy(roadmask_header.view,G+platform,sizeof roadmask_header.view);
        memcpy(roadmask_header.projection,G+platform+0x40,sizeof roadmask_header.projection);
    }
    if (roadmask_surface != buffer || memcmp(roadmask_header.viewport,dev.viewport,sizeof roadmask_header.viewport) ||
        memcmp(roadmask_header.view,G+platform,sizeof roadmask_header.view) ||
        memcmp(roadmask_header.projection,G+platform+0x40,sizeof roadmask_header.projection)) return 0;
    extern char diag_fx_pass[];
    for (unsigned i=0;i<roadmask_header.materials;++i) {
        const RoadMaskMaterial *entry = &roadmask_materials[i];
        if (entry->shader == dev.ps && entry->texture == dev.tex[0] &&
            !strncmp(entry->effect,diag_fx_pass,sizeof entry->effect-1)) return i+1;
    }
    if (roadmask_header.materials == ROADMASK_MATERIALS) return 0;
    RoadMaskMaterial *entry = &roadmask_materials[roadmask_header.materials++];
    *entry = (RoadMaskMaterial){.shader=dev.ps,.texture=dev.tex[0]};
    snprintf(entry->effect,sizeof entry->effect,"%s",diag_fx_pass);
    return roadmask_header.materials;
}

void render_gbuffer_capture_roadmask(void) {
    if (roadmask_seconds <= 0 || roadmask_captured || roadmask_header.frame != frame_serial) return;
    GBufferTarget *target = target_for_texture(roadmask_surface);
    if (!target || !render_gbuffer_for_scene(target->color,target->depth)) return;
    RoadMaskHeader header = roadmask_header;
    NSError *error = nil;
    id<MTLLibrary> library = pipeline_library_source(gb_roadmask_reader(header.samples>1),"road mask",&error);
    id<MTLRenderPipelineState> reader = gb_roadmask_pipeline(mtl,library,&error);
    if (!reader) {
        diag_event("road mask shader: %s",error.localizedDescription.UTF8String);
        return;
    }
    size_t size = (size_t)header.width*header.height*16;
    id<MTLBuffer> out = [mtl newBufferWithLength:size options:MTLResourceStorageModeShared];
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
        width:header.width height:header.height mipmapped:NO];
    d.storageMode = MTLStorageModeMemoryless;
    d.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> tile = [mtl newTextureWithDescriptor:d];
    if (!out || !tile) return;
    end_pass();
    ensure_cmd();
    gb_roadmask_read(cmd,reader,tile,target->surface,target->depth,out);
    uint64_t frame = dev.frames+1;
    diag_shot_request(frame);
    diag_event("road mask: frame=%llu serial=%llu sim=%.6f size=%ux%u samples=%u materials=%u",
        (unsigned long long)frame,(unsigned long long)header.frame,header.sim,
        header.width,header.height,header.samples,header.materials);
    header.frame = frame;
    roadmask_captured = YES;
    roadmask_surface = nil;
    NSData *materials = [NSData dataWithBytes:roadmask_materials length:header.materials*sizeof *roadmask_materials];
    NSString *path = [NSString stringWithFormat:@"%s/roadmask_%05llu.gbf",diag_dir,(unsigned long long)frame];
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> cb) {
        if (cb.status != MTLCommandBufferStatusCompleted) return;
        FILE *f = fopen(path.fileSystemRepresentation,"wb");
        if (!f) return;
        fwrite(&header,sizeof header,1,f);
        fwrite(materials.bytes,materials.length,1,f);
        fwrite(out.contents,size,1,f);
        fclose(f);
    }];
}

#if NFS_GAME == NFS_GAME_PRIVATE
// Carbon stores the same three matrices at +0, +40 and +80. The pose provider
// is entered around the queued rigid mesh draw, when the car identity is known.
// 007DE460 appends one car's meshes to the native sorted queue. The
// submission order disambiguates instances of the same mesh, such as wheels.
// 0071ECB0 carries the actual record through the later D3D draw.
enum { CARBON_QUEUE_SLOTS = 4096 };
static const uint32_t carbon_queue = 0x00AB2780u, carbon_queue_stride = 0x68u;
typedef struct {
    uint32_t car, model, mesh, instance;
} CarbonPart;
typedef struct {
    CarbonPart part;
    uint64_t frame;
    uint32_t transform;
} CarbonSubmission;
static CarbonSubmission carbon_submissions[CARBON_QUEUE_SLOTS];
static uint32_t carbon_draw_record;

void carbon_gbuffer_submit(Cpu *c, void (*original)(Cpu *)) {
    if (!render_gbuffer_on || M32(0x00A99BBCu) != 6) { original(c); return; }
    uint32_t begin = M32(0x00AB0BF0u), car = c->ecx;
    original(c);
    uint32_t end = M32(0x00AB0BF0u);
    for (uint32_t i = begin; i < end && i < CARBON_QUEUE_SLOTS; ++i) {
        uint32_t record = carbon_queue + carbon_queue_stride*i;
        uint32_t mesh = M32(record+0x1c), model = M32(record+0x24), transform = M32(record+0x38);
        CarbonSubmission *item = &carbon_submissions[i];
        *item = (CarbonSubmission){0};
        if (!mesh || !model || !transform || M32(record+0x20) || M32(record+0x3c)) continue;
        uint32_t instance = 0;
        for (uint32_t j = begin; j < i; ++j) {
            CarbonSubmission *other = &carbon_submissions[j];
            if (other->part.model == model && other->part.mesh == mesh) ++instance;
        }
        *item = (CarbonSubmission){.part={car,model,mesh,instance}, .frame=frame_serial, .transform=transform};
    }
}
void carbon_facade_draw(Cpu *c, void (*original)(Cpu *));
void carbon_gbuffer_draw(Cpu *c, void (*original)(Cpu *)) {
    if (!render_gbuffer_on) { carbon_facade_draw(c,original); return; }
    uint32_t saved = carbon_draw_record;
    carbon_draw_record = arg(c,3);
    carbon_facade_draw(c,original);
    carbon_draw_record = saved;
}
static const CarbonSubmission *gb_carbon_part(void) {
    uint32_t record = carbon_draw_record;
    if (record < carbon_queue || (record-carbon_queue)%carbon_queue_stride) return NULL;
    uint32_t slot = (record-carbon_queue)/carbon_queue_stride;
    if (slot >= CARBON_QUEUE_SLOTS) return NULL;
    const CarbonSubmission *item = &carbon_submissions[slot];
    if (item->frame != frame_serial || item->transform != M32(record+0x38) ||
        item->part.mesh != M32(record+0x1c) || item->part.model != M32(record+0x24) || M32(record+0x3c)) return NULL;
    return item;
}

typedef struct {
    simd_float4x4 vp, last;
    uint64_t frame;
    id<MTLTexture> target;
    uint32_t camera, rect[4];
    BOOL valid;
} GBufferCamera;
static GBufferCamera cameras[2];
static GBufferCamera *gb_carbon_camera(uint32_t view, id<MTLTexture> target, uint32_t platform) {
    GBufferCamera *c = &cameras[view == 0x00B4B010u];
    if (c->frame != frame_serial) {
        simd_float4x4 vp = gb_matrix((const float *)(G+platform+0x80));
        uint32_t camera = M32(view+0x40);
        c->valid = c->frame+1 == frame_serial && c->target == target && c->camera == camera &&
            !memcmp(c->rect, dev.viewport, sizeof c->rect) && gb_finite(c->vp);
        c->last = c->vp;
        c->vp = vp;
        c->camera = camera;
        c->frame = frame_serial;
        c->target = target;
        memcpy(c->rect, dev.viewport, sizeof c->rect);
    }
    return c;
}
#endif

typedef struct {
    uint64_t epoch, program;
    uint32_t car, view, model, mesh, part, instance;
} GBufferPartKey;
typedef struct {
    GBufferPartKey key;
    simd_float4x4 current, previous;
    uint64_t frame;
    BOOL inherited;
} GBufferPartHistory;
enum { GB_PART_SLOTS = 4096 };
static GBufferPartHistory gb_parts[GB_PART_SLOTS];

static BOOL gb_previous_clip(GBufferPartKey key, const SmResult *shader, BOOL accept, simd_float4x4 *map) {
    int reg = -1;
    for (int i = 0; i < shader->n_constants; ++i) {
        const SmConstant *c = &shader->constants[i];
        if (c->set == 2 && c->count == 4 && c->reg+4 <= 256 && !strcmp(c->name,"WorldViewProj")) {
            reg = c->reg;
            break;
        }
    }
    if (reg < 0) return NO;
    key.program = shader->program_key;
    // Each shader constant holds one output component's dot-product row.
    // Use the actual draw matrix, including any per-draw projection adjustment.
    simd_float4x4 current = simd_transpose(gb_matrix(dev.vsc[reg]));
    if (!gb_finite(current)) return NO;
    uint32_t hash = (key.car>>3)*0x9e3779b9u ^ (key.model>>3)*0x85ebca6bu ^ (key.mesh>>3)*0xc2b2ae35u ^
        key.part*0x194423cbu ^ key.instance*0x27d4eb2du ^ (uint32_t)key.program ^ key.view;
    GBufferPartHistory *part = NULL;
    for (unsigned probe = 0; probe < 16; ++probe) {
        GBufferPartHistory *candidate = &gb_parts[(hash+probe)&(GB_PART_SLOTS-1)];
        if (!memcmp(&candidate->key,&key,sizeof key)) { part=candidate; break; }
        if (!part && candidate->frame+1 < frame_serial) part=candidate;
    }
    if (!part) return NO;
    if (part->frame != frame_serial) {
        BOOL consecutive = part->frame+1 == frame_serial && !memcmp(&part->key,&key,sizeof key);
        *part = (GBufferPartHistory){.key=key, .current=current, .previous=part->current,
            .frame=frame_serial, .inherited=consecutive};
    }
    if (!accept || !part->inherited || memcmp(&part->current,&current,sizeof current)) return NO;
    *map = simd_mul(part->previous,simd_inverse(current));
    return gb_finite(*map);
}

typedef struct {
    simd_float4x4 static_motion;
    simd_float4 perspective;
    uint64_t frame;
    id<MTLTexture> target;
    uint32_t rect[4];
    BOOL valid;
} GBufferView;
static GBufferView gb_views[3];

static GBufferView *gb_view(id<MTLTexture> target, uint32_t view, uint32_t platform) {
#if NFS_GAME == NFS_GAME_PRIVATE
    unsigned index = view == 0x00B4B010u;
#else
    TemporalViewId id = temporal_guest_view_id(view);
    unsigned index = id < TEMPORAL_MIRROR ? (unsigned)id : 0;
#endif
    GBufferView *cached = &gb_views[index];
    if (cached->frame == frame_serial && cached->target == target &&
        !memcmp(cached->rect, dev.viewport, sizeof cached->rect)) return cached;

    GBufferView next = {.frame=frame_serial,.target=target};
    memcpy(next.rect,dev.viewport,sizeof next.rect);
    const float *p = (const float *)(G+platform+0x40);
    if (p[1]==0 && p[3]==0 && p[4]==0 && p[7]==0 && p[11]>0 && p[15]==0 &&
        isfinite(p[0]) && isfinite(p[5]) && isfinite(p[8]) && isfinite(p[9]))
        next.perspective = (simd_float4){p[0],p[5],p[8],p[9]}/p[11];
    simd_float4x4 current, previous;
#if NFS_GAME == NFS_GAME_PRIVATE
    GBufferCamera *camera = gb_carbon_camera(view, target, platform);
    if (camera->valid) {
        current = camera->vp; previous = camera->last;
        next.valid = YES;
    }
#else
    GBufferTarget *pair = target_for_texture(target);
    TemporalViewKey key = {.source=(uint64_t)(__bridge void *)pair->color, .depth=(uint64_t)(__bridge void *)pair->depth,
        .width=(uint32_t)target.width, .height=(uint32_t)target.height, .samples=(uint32_t)target.sampleCount,
        .format=(uint32_t)pair->color.pixelFormat, .domain=pair->color.pixelFormat==MTLPixelFormatRGBA16Float};
    memcpy(key.rect, dev.viewport, sizeof key.rect);
    const TemporalViewState *state = temporal_view_accept_target(id, &key);
    if (state && state->history_valid) {
        current = gb_matrix(state->current.matrices.vp);
        previous = gb_matrix(state->previous.matrices.vp);
        next.valid = YES;
    }
#endif
    if (next.valid) {
        next.static_motion = simd_mul(previous,simd_inverse(current));
        next.valid = gb_finite(next.static_motion);
    }
    *cached = next;
    return cached;
}

static void gb_note(unsigned car, unsigned motion) {
    static uint64_t serial;
    static unsigned draws[2], history[2];
    if (serial != frame_serial) {
        if (serial % 120 == 0 && draws[0]+draws[1])
            diag_event("gbuffer scene: frame=%llu world=%u car=%u world_motion=%u car_motion=%u",
                (unsigned long long)serial,draws[0],draws[1],history[0],history[1]);
        serial=frame_serial;
        memset(draws,0,sizeof draws);memset(history,0,sizeof history);
    }
    ++draws[car]; history[car] += motion != 0;
}
void render_gbuffer_bind(id<MTLRenderCommandEncoder> e, id<MTLTexture> buffer, const SmVSAux *raster, const SmResult *shader, int mode) {
    if (mode != GBUFFER_SURFACE) return;
    uint32_t view = scene_view(), platform = view ? M32(view) : 0;
    GBVertex vertex = {0};
    GBPixel pixel = {.roughness=gb_families[family].roughness};
    vertex.raster = (simd_float4){raster->pos_fixup[0],raster->pos_fixup[1],0,0};
    simd_float2 half_view = {.5f*dev.viewport[2],.5f*dev.viewport[3]};
    simd_float2 origin = {(float)dev.viewport[0],(float)dev.viewport[1]};
#if NFS_GAME == NFS_GAME_MW
    if (rt_path_scaled()) {
        half_view *= .5f;
        origin *= .5f;
    }
    BOOL path = rt_path_scaled();
#else
    BOOL path = rt_path_requested();
#endif
    if (path && rt_path_materials() && roadmask_seconds <= 0) {
        BOOL car = gb_families[family].car;
        pixel.material = 8u | gb_path_class(gb_families[family].effect,car);
        if (car) pixel.roughness = GB_CAR;
    }
    simd_float2 signed_scale = half_view*(simd_float2){1,-1};
    simd_float2 center = origin + half_view + vertex.raster.xy*signed_scale;
    pixel.motion.xy = 4.f*signed_scale;
    pixel.motion.zw = 4.f*center;
    unsigned car = gb_families[family].car;
#if NFS_GAME == NFS_GAME_MW
    extern int car_lamp_reflections_on;
    if (car_lamp_reflections_on && car) pixel.roughness = GB_CAR;
#else
    if (car && rt_sun_requested()) pixel.roughness = GB_CAR;
#endif
    if (platform) {
        if (roadmask_seconds > 0) pixel.material = roadmask_material(buffer,platform,raster);
        GBufferView *camera = gb_view(buffer,view,platform);
        simd_float4 p = camera->perspective;
        pixel.geometry.xy = p.xy*signed_scale;
        pixel.geometry.zw = center + p.zw*signed_scale;
        BOOL pose_known = NO;
#if NFS_GAME == NFS_GAME_PRIVATE
        const CarbonSubmission *part = car ? gb_carbon_part() : NULL;
        if (part) {
            pose_known = YES;
            GBufferPartKey key = {.car=part->part.car,.view=view,.model=part->part.model,
                .mesh=part->part.mesh,.instance=part->part.instance};
            pixel.allow_motion = gb_previous_clip(key,shader,camera->valid,&vertex.previous);
        }
#else
        TemporalViewId id = temporal_guest_view_id(view);
        const TemporalPartPose *pose = temporal_pose_draw(id);
        if (pose) {
            pose_known = YES;
            GBufferPartKey key = {.epoch=pose->key.car.epoch,.car=pose->key.car.address,.view=id,
                .part=pose->key.part,.instance=pose->key.instance,.model=pose->key.model,.mesh=pose->key.mesh};
            pixel.allow_motion = gb_previous_clip(key,shader,camera->valid && pose->history_valid,&vertex.previous);
        }
#endif
        if (camera->valid && !pose_known && !car && !gb_families[family].deformed) {
            vertex.previous = camera->static_motion;
            pixel.allow_motion = 1;
        }
    }
    if (diag_on) gb_note(car,pixel.allow_motion);
    [e setVertexBytes:&vertex length:sizeof vertex atIndex:24];
    [e setFragmentBytes:&pixel length:sizeof pixel atIndex:22];
}
void render_gbuffer_present(void) {
#if NFS_GAME == NFS_GAME_MW
    if (roadmask_seconds > 0 && roadmask_race_start < 0 && M32(0x00925E90u) == 6)
        roadmask_race_start = MF32(0x009885D8u);
    for (TemporalViewId i = TEMPORAL_SP; i < TEMPORAL_MIRROR; ++i) {
        const TemporalViewState *state = temporal_view_state(i);
        if (state) temporal_pose_commit(i, state->current.serial);
    }
#endif
}
void render_gbuffer_capture_scene(id<MTLTexture> surface, id<MTLTexture> depth, id<MTLTexture> samples,
                                  const uint32_t rect[4], const float projection[4], id<MTLTexture> scene) {
    static uint64_t captured;
    if (captured == frame_serial) return;
    captured = frame_serial;
    static id<MTLRenderPipelineState> pipeline[4];
    unsigned ms = surface.sampleCount > 1, variant = ms + 2*(scene!=nil);
    if (!pipeline[variant]) {
        NSString *source = [NSString stringWithFormat:
            @"#define GB_COMPACT %d\n#include <metal_stdlib>\nusing namespace metal;\n%s%s"
             "vertex float4 gb_capture_vs(uint v [[vertex_id]]){"
             "float2 p=float2((v<<1)&2,v&2);return float4(p*float2(2,-2)+float2(-1,1),0,1);}\n"
             "fragment void gb_capture_ps(float4 pos [[position]], depth2d<float,access::read> z [[texture(1)]],"
             "%@ g [[texture(0)]],%@%@device uint4 *out [[buffer(0)]],constant uint4 &r [[buffer(1)]]){"
             " uint2 local=uint2(pos.xy),p=local+r.xy;float d=z.read(p);"
             "out[local.y*r.z+local.x]=uint4(gb_capture_record(%@),as_type<uint>(d),%@);}\n",
            render_gbuffer_compact, GBUFFER_READ_MSL, GBUFFER_SAMPLE_MSL,
            ms ? @"texture2d_ms<uint,access::read>" : @"texture2d<uint,access::read>",
            ms ? @"depth2d_ms<float,access::read> zs [[texture(2)]]," : @"",
            scene ? @"texture2d<float,access::read> scene [[texture(3)]]," : @"",
            ms ? @"gb_depth_sample(g,zs,p,d)" : @"g.read(p).xy",
            scene ? @"as_type<uint>(dot(scene.read(p).rgb,float3(.2126f,.7152f,.0722f)))" : @"0"];
        NSError *error = nil;
        id<MTLLibrary> library = pipeline_library_source(source,"gbuffer proof",&error);
        MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
        p.vertexFunction = [library newFunctionWithName:@"gb_capture_vs"];
        p.fragmentFunction = [library newFunctionWithName:@"gb_capture_ps"];
        p.colorAttachments[0].pixelFormat = MTLPixelFormatR8Unorm;
        p.colorAttachments[0].writeMask = MTLColorWriteMaskNone;
        if (library) pipeline[variant] = pipeline_build(p,"gbuffer proof",&error);
        if (!pipeline[variant]) {
            diag_event("gbuffer proof: %s",error.localizedDescription.UTF8String);
            return;
        }
    }
    NSUInteger width = rect[2], height = rect[3], size = width*height*16;
    id<MTLBuffer> out = [mtl newBufferWithLength:size options:MTLResourceStorageModeShared];
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
        width:width height:height mipmapped:NO];
    d.storageMode = MTLStorageModeMemoryless; d.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> tile = [mtl newTextureWithDescriptor:d];
    if (!out || !tile) return;
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = tile;
    rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction = MTLStoreActionDontCare;
    id<MTLRenderCommandEncoder> e = [cmd renderCommandEncoderWithDescriptor:rp];
    [e setRenderPipelineState:pipeline[variant]];
    [e setFragmentTexture:surface atIndex:0];
    [e setFragmentTexture:depth atIndex:1];
    if (ms) [e setFragmentTexture:samples atIndex:2];
    if (scene) [e setFragmentTexture:scene atIndex:3];
    [e setFragmentBuffer:out offset:0 atIndex:0];
    [e setFragmentBytes:rect length:16 atIndex:1];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];

    struct { char magic[4]; uint32_t w,h; float projection[4]; } header = {{'G','B','F','1'},rect[2],rect[3],{0}};
    memcpy(header.projection,projection,16);
    if (scene) {
        header.magic[3]='2';
        diag_event("rt-bounce proof frame=%llu size=%ux%u format=%lu",
            (unsigned long long)frame_serial,rect[2],rect[3],(unsigned long)scene.pixelFormat);
        rt_bounce_proof_captured();
    }
    NSString *path = [NSString stringWithFormat:@"%s/%s_%llu.gbf",diag_dir,
        scene ? "rt_bounce" : "gbuffer",(unsigned long long)frame_serial];
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> cb) {
        if (cb.status != MTLCommandBufferStatusCompleted) return;
        FILE *f = fopen(path.fileSystemRepresentation,"wb");
        if (!f) return;
        fwrite(&header,sizeof header,1,f);
        fwrite(out.contents,size,1,f);
        fclose(f);
    }];
}
void render_gbuffer_capture(id<MTLTexture> surface, id<MTLTexture> depth, id<MTLTexture> samples,
                            const uint32_t rect[4], const float projection[4]) {
    render_gbuffer_capture_scene(surface,depth,samples,rect,projection,nil);
}
#endif

// Packed surface data from the primary forward pass. All fields belong to one
// depth-tested sample. Zero roughness means no surface. Motion is previous
// minus current in native pixels; (-1024,-1024) marks unavailable history.
#pragma once
#import <Metal/Metal.h>
#include "../host/shaders/sm_translate.h"

enum {
    GBUFFER_ATTACHMENT = 4,
    GBUFFER_PRESERVE = 1,
    GBUFFER_INVALIDATE = 2,
    GBUFFER_SURFACE = 3
};
#define GBUFFER_FORMAT MTLPixelFormatRG32Uint
#define GBUFFER_COMPACT_FORMAT MTLPixelFormatR32Uint

// The bit layout is shared by the producer and the consumers:
// X [normal oct X:8 | normal oct Y:8 | red:8 | green:8]
// Y [blue:8 | roughness class:2 | motion X:11 | motion Y:11].
// Class 2 tags car receivers when MW's lamp reflections are enabled.
#define GBUFFER_READ_MSL \
"#if GB_COMPACT\n" \
"inline uint gb_class(uint2 v) { return (v.x >> 16) & 3u; }\n" \
"inline bool gb_has_motion(uint2 v) { return gb_class(v)!=0u && (v.x>>18)!=0x2040u; }\n" \
"inline float2 gb_motion(uint2 v) { return float2(int(v.x<<7)>>25,int(v.x)>>25); }\n" \
"inline uint2 gb_capture_record(uint2 v) {\n" \
" uint material=gb_class(v); if(!material)return uint2(0);\n" \
" int2 motion=gb_has_motion(v)?int2(gb_motion(v))*4:int2(-1024);\n" \
" return uint2(v.x|0xffff0000u,255u|material<<8|(uint(motion.x)&2047u)<<10|(uint(motion.y)&2047u)<<21); }\n" \
"#else\n" \
"inline uint gb_class(uint2 v) { return (v.y >> 8) & 3u; }\n" \
"inline bool gb_has_motion(uint2 v) {return gb_class(v)!=0u && (v.y>>10)!=0x200400u;}\n" \
"inline float2 gb_motion(uint2 v) {\n" \
" return float2(int(v.y<<11)>>21,int(v.y)>>21)*.25f; }\n" \
"inline uint2 gb_capture_record(uint2 v) { return v; }\n" \
"#endif\n" \
"inline bool gb_is_car(uint2 v) { return gb_class(v) == 2u; }\n" \
"inline float3 gb_normal(uint2 v) {\n" \
" float2 e=float2(v.x&255u,(v.x>>8)&255u)*(2.f/255.f)-1.f;\n" \
" float3 n=float3(e,1.f-abs(e.x)-abs(e.y));\n" \
" if(n.z<0.f)n.xy=(1.f-abs(n.yx))*select(float2(1.f),float2(-1.f),n.xy<0.f);\n" \
" return normalize(n); }\n"

#define GBUFFER_SAMPLE_MSL \
"inline uint2 gb_depth_sample(texture2d_ms<uint,access::read> g,depth2d_ms<float,access::read> z,uint2 p,float raw) {\n" \
" uint2 nearest=0; float distance=0.000003f;\n" \
" for(uint s=0;s<g.get_num_samples();++s) {float d=abs(z.read(p,s)-raw);\n" \
"   if(d<=distance) {uint2 v=g.read(p,s).xy;uint material=gb_class(v);\n" \
"     if(d==0.f && material)return v;\n" \
"     if(d<distance||material) {distance=d;nearest=v;}}}\n" \
" return nearest; }\n"

extern int render_gbuffer_on;
extern int render_gbuffer_compact;
void render_gbuffer_init(void);
void render_gbuffer_present(void);
void render_gbuffer_post_done(void);
id<MTLTexture> render_gbuffer_prepare(id<MTLTexture> color, id<MTLTexture> depth);
void render_gbuffer_attach(MTLRenderPassDescriptor *pass, id<MTLTexture> buffer, int clear);
int render_gbuffer_draw_mode(const uint32_t *rs, unsigned primitive);
static inline MTLPixelFormat render_gbuffer_format(void) {
    return render_gbuffer_compact ? GBUFFER_COMPACT_FORMAT : GBUFFER_FORMAT;
}
static inline void render_gbuffer_formats(MTLRenderPipelineDescriptor *pipeline, int mode) {
    if (!mode) return;
    pipeline.colorAttachments[GBUFFER_ATTACHMENT].pixelFormat = render_gbuffer_format();
    pipeline.colorAttachments[GBUFFER_ATTACHMENT].writeMask =
        mode == GBUFFER_PRESERVE ? MTLColorWriteMaskNone : MTLColorWriteMaskAll;
}
enum { GBUFFER_STAGE_NEW, GBUFFER_STAGE_PENDING, GBUFFER_STAGE_READY, GBUFFER_STAGE_FAILED };
typedef struct { unsigned status; dispatch_once_t once; id<MTLFunction> function; } GBufferStage;
unsigned render_gbuffer_compile(GBufferStage *stage, const SmResult *reflection, NSString *source, int mode, BOOL wait);
void render_gbuffer_incomplete(id<MTLTexture> buffer);
void render_gbuffer_bind(id<MTLRenderCommandEncoder> encoder, id<MTLTexture> buffer,
                         const SmVSAux *raster, const SmResult *shader, int mode);
id<MTLTexture> render_gbuffer_for_scene(id<MTLTexture> color, id<MTLTexture> depth);
void render_gbuffer_capture(id<MTLTexture> surface, id<MTLTexture> depth, id<MTLTexture> samples,
                            const uint32_t rect[4], const float projection[4]);
void render_gbuffer_capture_scene(id<MTLTexture> surface, id<MTLTexture> depth, id<MTLTexture> samples,
                                  const uint32_t rect[4], const float projection[4], id<MTLTexture> scene);
void render_gbuffer_capture_roadmask(void);

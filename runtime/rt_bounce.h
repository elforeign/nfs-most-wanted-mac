// One-bounce irradiance from the primary race view's static ray scene.
#pragma once
#include <stdint.h>

int rt_bounce_enabled(void);

typedef struct {
    float position[4];  // xyz and outer radius; zero radius is directional
    float rgb[4];       // irradiance RGB and inner radius (negative in tunnels)
    float shape[4];     // MW gain and soft term; Carbon falloff flag and reserved
} RTBounceEmitter;

#if defined(__OBJC__) && !defined(RT_BOUNCE_CORE_ONLY)
#import <Metal/Metal.h>

typedef struct {
    float basis[3][4];
    uint32_t geometry, pad[3];
} RTBounceInstance;
typedef struct { uint32_t normal, albedo; } RTBounceGeometry;

uint32_t rt_bounce_texture_average(uint32_t format, unsigned width, unsigned height,
                                  const void *data, size_t size);
uint32_t rt_bounce_pack_rgb(const float v[3]);
NSArray *rt_world_bounce_payload(void);
void rt_bounce_warm(void);
void rt_bounce_present(id<MTLCommandBuffer> command);
void rt_bounce_reset(void);
#endif

enum {
    RT_BOUNCE_WORLD=1, RT_BOUNCE_CAR=2, RT_BOUNCE_ROAD=3, RT_BOUNCE_VARIANT_SHIFT=20,
    RT_BOUNCE_VARIANTS=15u<<RT_BOUNCE_VARIANT_SHIFT
};
unsigned rt_bounce_stage_kind(uint64_t hash, unsigned stage, const char *source);
char *rt_bounce_shader(const char *source, uint64_t hash, unsigned stage, unsigned kind);
#if defined(__OBJC__) && !defined(RT_BOUNCE_CORE_ONLY)
int rt_bounce_receiver_ready(void);
void rt_bounce_note_draw(unsigned kind);
void rt_bounce_proof_captured(void);
void rt_bounce_bind(id<MTLRenderCommandEncoder> encoder, const float raster_fixup[2]);
#endif

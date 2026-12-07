#pragma once
#include "game_select.h"
#include <stdint.h>

#if NFS_GAME == NFS_GAME_MW
int rt_shadow_requested(void);
#ifdef __OBJC__
#import <Metal/Metal.h>
#include "headlights.h"
int rt_shadow_supported(void);
int rt_shadow_link(MTLRenderPipelineDescriptor *pipeline);
int rt_shadow_prepare(void);
void rt_shadow_world_resources(id<MTLRenderCommandEncoder> encoder);
uint32_t rt_shadow_layers(void);
int rt_shadow_bind(id<MTLRenderCommandEncoder> encoder, id<MTLRenderPipelineState> pipeline);
void rt_shadow_beam_prewarm(void);
int rt_shadow_beams(const HLGpuLamp lamps[2]);
id<MTLTexture> rt_shadow_beam_map(unsigned light);
#endif
#else
static inline int rt_shadow_requested(void) { return 0; }
#endif

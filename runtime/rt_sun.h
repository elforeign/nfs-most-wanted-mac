#pragma once
#include <stdint.h>

int rt_sun_requested(void);
int rt_sun_active(void);
int rt_sun_applied(void);
int rt_sun_ground_ready(void);

#ifdef __OBJC__
struct RenderTex;
void rt_sun_warm(void);
void rt_sun_reset(void);
int rt_sun_mw_retire(void);
id<MTLTexture> rt_sun_vehicle_mask(void);
id<MTLTexture> rt_sun_last_mask(float size_stride_strength[4]);
void rt_sun_mw_post(uint32_t scene, uint32_t platform);
int rt_sun_carbon_post(struct RenderTex *scene, struct RenderTex *depth, uint32_t platform);
#endif

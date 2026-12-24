#pragma once
#include "rt_scene.h"
#import <Metal/Metal.h>
#include <simd/simd.h>

enum { CAR_SHADOW_LAMPS = 4 };
// center is on the model floor. w is zero when absent, one for the
// ordinary floor projection, or one plus model height for a tilted car.
typedef struct { simd_float4 center, x, y; } CarGround;
typedef struct {
    simd_float4x4 inverse;
    simd_float4 viewport, control, player;
    simd_float4 lamps[CAR_SHADOW_LAMPS], beams[2][4];
    CarGround tilted;
} CarShadowParams;

extern int car_shadow_enabled;
void car_shadow_init(void);
int car_shadow_mode(void);
CarGround car_shadow_player(void);
enum { CAR_SKY_LIMIT = 32 };
unsigned car_shadow_nearby(const CarGround **cars);
int car_shadow_direct(void);
void car_shadow_prepare_sun(void);
int car_shadow_params(CarShadowParams *params, int mode, const RTSceneDraw *draw);
id<MTLFunction> car_shadow_fragment(uint64_t key, const char *source, int material, unsigned variant);
void car_shadow_bind(id<MTLRenderCommandEncoder> encoder, const CarShadowParams *params);

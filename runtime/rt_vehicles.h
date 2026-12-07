#pragma once
#import <Metal/Metal.h>
#include <stdint.h>

// Most Wanted instance mask bit carried by vehicle glass only (moving scenery keeps 0x80).
enum { RT_VEHICLES_GLASS_MASK = 0x40 };

int rt_vehicles_enabled(void);
void rt_vehicles_warm(void);
void rt_vehicles_reset(void);
void rt_vehicles_flush(id<MTLCommandBuffer> command, int racing);
id<MTLAccelerationStructure> rt_vehicles_tlas(void);
id<MTLBuffer> rt_vehicles_opacity_atlas(void);
NSArray<id<MTLAccelerationStructure>> *rt_vehicles_blas(void);
id<MTLBuffer> rt_vehicles_raycost_instances(void);
NSArray *rt_vehicles_path_materials(void);
int rt_vehicles_has_cutouts(void);
int rt_vehicles_has_moving_props(void);
int rt_vehicles_shadows_ready(void);
int rt_vehicles_prepare_shadows(id<MTLCommandBuffer> command);
uint32_t rt_vehicles_instance_owner(uint32_t instance);

// Opt-in ray-traced wet-road reflection (NFS_RT_ROAD_REFLECTIONS, Off by default). See rt_road.m.
#pragma once
#include <stdint.h>

int rt_road_requested(void);
// Main view's scenery stuffing (StuffScenery 00723FA0): traces this frame's reflection image.
void rt_road_prepare(uint32_t view, uint32_t flags);
#ifdef __OBJC__
#import <Metal/Metal.h>
// The texture a wet-road draw samples in place of the planar target, or nil.
id<MTLTexture> rt_road_substitute(uint32_t guest);
#endif

// Static world acceleration structures, built from mounted retail assets.
#pragma once
#include <stdint.h>

// Panorama terrain and gameplay proxies remain available to full-scene queries.
enum { RT_WORLD_PROXY_MASK = 0x80, RT_WORLD_DIRECTIONAL_MASK = 0x7f };

int rt_world_enabled(void);
int rt_world_path_kind(const char *guest); // successful read-only track opens
void rt_world_mount(const char *guest, const char *host,
                    int (*resolve_asset)(const char *, char *, unsigned long));
void rt_world_scenery_loaded(uint32_t chunk, uint32_t header);
void rt_world_scenery_unloaded(uint32_t chunk, uint32_t header);

#ifdef __OBJC__
#import <Metal/Metal.h>
void rt_world_flush(id<MTLCommandBuffer> command, int racing);
void rt_world_reset(void);
id<MTLAccelerationStructure> rt_world_tlas(void); // nil until the first usable generation completes
id<MTLBuffer> rt_world_opacity_atlas(void);
NSArray<id<MTLAccelerationStructure>> *rt_world_blas(void);
// Indirect BLAS residency for ray passes on Metal versions with residency sets.
id rt_world_make_residency(id<MTLDevice> device, NSArray<id<MTLAccelerationStructure>> *children);
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_PRIVATE
id rt_world_sun_residency(void); // prepared by the loader for Carbon quality mode
#endif
int rt_world_has_cutouts(void);
#if defined(NFS_GAME) && NFS_GAME == NFS_GAME_MW
// Resolve a model-derived bulb's scenery placement to a one-based Metal instance ID.
uint32_t rt_world_lamp_instance(uint32_t fixture);
typedef struct { uint32_t section, placement; } RTWorldCasterKey;
// Pairs of one-based instance ID and geometry ID in the current generation.
NSData *rt_world_caster_indices(const RTWorldCasterKey *keys, unsigned count);
#endif
NSArray *rt_world_path_materials(void);
typedef void (^RTWorldHitLogger)(uint64_t frame, unsigned x, unsigned y, float distance,
                                 unsigned instance, unsigned geometry);
RTWorldHitLogger rt_world_hit_logger(void);
#endif

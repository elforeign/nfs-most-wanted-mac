// Prewarm observed Metal descriptors and replay a per-user history of demand builds.
#pragma once
#import <Metal/Metal.h>
#include <stdint.h>

int pipeline_prewarm_enabled(void);
void pipeline_gbuffer_register(id<MTLFunction> (^stage)(uint64_t key, unsigned mode));
id<MTLRenderPipelineState> pipeline_cached_gbuffer(MTLRenderPipelineDescriptor *descriptor,
    uint64_t vertex, uint64_t fragment, unsigned mode, const char *pass, NSError **error);
// Most Wanted's ray-contact fragment uses the base shader's vertex interface.
void pipeline_car_contact_register(id<MTLFunction> (^stage)(uint64_t key), BOOL float_scene);
id<MTLFunction> pipeline_car_contact_fragment(uint64_t key);
id<MTLRenderPipelineState> pipeline_cached_car_contact(MTLRenderPipelineDescriptor *descriptor,
    uint64_t vertex, uint64_t fragment, unsigned mode, NSError **error);
void pipeline_register_shader(uint64_t key, id<MTLFunction> function);
// USERDATA directory of the demand-build history; call before pipeline_prewarm. Never called: no history.
void pipeline_history_open(const char *dir);
// Queue prewarm during device creation after shader publication. MW waits for
                                                                                  
void pipeline_prewarm(dispatch_queue_t __strong queues[4], NSUInteger scene_samples);
void pipeline_wait_for_aa(NSUInteger samples);
int pipeline_catalogue_ready(void);  // MW race-load boundary
void pipeline_frame_stats(unsigned long long *count, unsigned long long *ns);
void pipeline_loading_done(void);
void pipeline_diag_tick(void);
// The presentation queue also performs frame-critical object creation.
void pipeline_frame_scope(int active);
id<MTLLibrary> pipeline_library_source(NSString *source, const char *pass, NSError **error);
id<MTLRenderPipelineState> pipeline_cached(MTLRenderPipelineDescriptor *descriptor,
    uint64_t vertex, uint64_t fragment, const char *pass, NSError **error);
// Embedded libraries have no translated shader keys. Retain their identity for this load.
id<MTLRenderPipelineState> pipeline_cached_library(MTLRenderPipelineDescriptor *descriptor,
    id<MTLLibrary> library, const char *pass, NSError **error);
id<MTLRenderPipelineState> pipeline_build(MTLRenderPipelineDescriptor *descriptor, const char *pass, NSError **error);
id<MTLRenderPipelineState> pipeline_build_device(id<MTLDevice> device,
    MTLRenderPipelineDescriptor *descriptor, const char *pass, NSError **error);

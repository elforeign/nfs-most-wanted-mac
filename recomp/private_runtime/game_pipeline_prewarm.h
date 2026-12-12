// The catalogue (game_pipeline_recipes.h) is built on the four shader build queues after shader publication,
// as in Most Wanted's pipeline_prewarm; frames never join these jobs, and a miss still builds on demand.
void pipeline_prewarm(dispatch_queue_t __strong queues[4], NSUInteger scene_samples) {
    scene_sample_count=scene_samples;
    if(enabled()) {
        NSMutableSet<NSData *> *scheduled=[NSMutableSet new];
        prewarm_gbuffer(queues,scheduled);
        size_t base_count = sizeof recipes / sizeof *recipes;
        size_t race_count = sizeof race_recipes / sizeof *race_recipes;
        size_t circuit_count = sizeof street_circuit_recipes / sizeof *street_circuit_recipes;
        size_t opening_count = sizeof race_opening_recipes / sizeof *race_opening_recipes;
        size_t circuit_start = base_count + race_count;
        size_t opening_start = circuit_start + circuit_count;
        size_t omit_start = base_count, omitted = 0;
        if (diag_on) {
            const char *omit = getenv("NFS_TEST_CARBON_RACE_PSO_OMIT");
            if (omit && !strcmp(omit, "first")) omitted = 1;
            else if (omit && !strcmp(omit, "all")) omitted = race_count + circuit_count + opening_count;
            else if (omit && !strcmp(omit, "circuit")) {
                omit_start = circuit_start;
                omitted = circuit_count;
            } else if (omit && !strcmp(omit, "opening")) {
                omit_start = opening_start;
                omitted = opening_count;
            }
            if (omitted) diag_event("pipeline_prewarm: race_recipes_omitted=%zu", omitted);
        }
        for (size_t i=0; i<opening_start+opening_count; ++i) {
            if (i>=omit_start && i<omit_start+omitted) continue;
            const PipelineRecipe *recipe;
            if (i < base_count) recipe = &recipes[i];
            else if (i < circuit_start) recipe = &race_recipes[i-base_count];
            else if (i < opening_start) recipe = &street_circuit_recipes[i-circuit_start];
            else recipe = &race_opening_recipes[i-opening_start];
            PipelineRecipe r = resolve_recipe(*recipe);
            extern uint64_t carbon_coat_recipe_key(uint64_t);
            r.vertex=carbon_coat_recipe_key(r.vertex);
            r.fragment=carbon_coat_recipe_key(r.fragment);
            NSData *key=[NSData dataWithBytes:&r length:sizeof r];
            if([scheduled containsObject:key])continue;
            [scheduled addObject:key];
            dispatch_async(queues[i%4], ^{ @autoreleasepool {
                MTLRenderPipelineDescriptor *d=descriptor(&r);
                if(!d) { if(diag_on)diag_event("pipeline_prewarm: missing_shader=%zu",i); return; }
                NSError *error=nil;
                if(!pipeline_cached(d,r.vertex,r.fragment,"prewarm",&error) && diag_on)
                    diag_event("pipeline_prewarm: failed=%zu %s",i,error.localizedDescription.UTF8String);
            }});
        }
        if (gbuffer_stage_function) history_replay(queues,scheduled);
    }
#include "game_hdr_prewarm.h"
}

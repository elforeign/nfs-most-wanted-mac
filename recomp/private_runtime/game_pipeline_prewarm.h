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
            prewarm_resolved_recipe(queues[i%4],scheduled,r,i,0);
            // Carbon may switch from 1x to 2x after device creation. Follow
            // both the scene and the concrete race passes, excluding AO.
            if (!recipe->samples || recipe->samples == 2) {
                extern uint64_t carbon_water_recipe_fragment(uint64_t, uint64_t);
                r.fragment=carbon_water_recipe_fragment(r.vertex,r.fragment);
                if (r.fragment) prewarm_resolved_recipe(queues[i%4],scheduled,r,i,0);
            }
        }
        if (omitted != race_count + circuit_count + opening_count) prewarm_race_states(queues,scheduled);
        if (gbuffer_stage_function) history_replay(queues,scheduled);
    }
#include "game_hdr_prewarm.h"
}

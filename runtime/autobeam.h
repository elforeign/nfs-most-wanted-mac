#pragma once
#include <stdint.h>
#include "headlight_profile.h"

enum { AUTOBEAM_LOW_RANGE = 120, AUTOBEAM_HIGH_RANGE = 250 };

typedef struct {
    float rise, lamp_hold, car_hold, tunnel_hold, cast_hold, clear_time;
    int armed;
} AutobeamState;

/* Positions passed to the rules are relative to the player, in world metres.
 * Headings are unit vectors in the horizontal plane. */
int autobeam_lamp_ahead(HLVec3 delta, HLVec3 forward);
double autobeam_car_ahead(HLVec3 delta, HLVec3 forward, HLVec3 heading,
                         uint32_t on, uint32_t broken);
float autobeam_step(AutobeamState *state, float dt, float speed,
                    int lamp, int tunnel, int car, int paused);

int autobeam_enabled(void);
void autobeam_reset(void);
float autobeam_frame(uint32_t player, uint64_t frame);
void autobeam_cast_failed(void);

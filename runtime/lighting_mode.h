// The native Video row shares persistence and clock rollback across images.
#pragma once
#include "daynight_clock.h"
#include <stdint.h>

enum {
    LIGHTING_CURRENT, LIGHTING_MW_DAY, LIGHTING_MW_NIGHT, LIGHTING_MW_CYCLE,
    LIGHTING_D65_DAY, LIGHTING_D65_NIGHT, LIGHTING_D65_CYCLE, LIGHTING_CARBON
};

void lighting_mode_register(void);
void lighting_mode_load(void);
void lighting_mode_begin(void);
int lighting_mode_choice(void);
int lighting_mode_next(int direction);
const char *lighting_mode_label(int choice);
int lighting_mode_needs_restart(void);
int lighting_mode_dirty(void);
void lighting_mode_clock(DaynightMode *mode, double *hour);
void lighting_mode_preview(int choice, DaynightClock *clock, uint32_t world, float *phase);
void lighting_mode_cancel(DaynightClock *clock, uint32_t world, float *phase);
void lighting_mode_accept(DaynightClock *clock, uint32_t world, float *phase);

#pragma once
#include "host.h"

extern int daynight_lamps_active;
void daynight_lamps_prewarm(void);
void daynight_lamps_wait(void);
void daynight_lamps_frame(uint64_t frame);
void daynight_lamps_render(Cpu *c, void (*render)(Cpu *));
uint32_t daynight_lamps_fixture(uint32_t pack, uint32_t flare);

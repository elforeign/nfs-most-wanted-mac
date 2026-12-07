#pragma once

#include "game_select.h"

#if NFS_GAME == NFS_GAME_MW
#include <stdint.h>

int rt_gi_requested(void);
void rt_gi_post(uint32_t scene_texture, uint32_t platform);
#endif

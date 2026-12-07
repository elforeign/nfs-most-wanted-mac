#pragma once
#include "game_select.h"

#if NFS_GAME == NFS_GAME_MW
#include <dispatch/dispatch.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { RAYCOST_OFF, RAYCOST_SCENE, RAYCOST_CARS };

static inline int rt_raycost_mode(void) {
    extern int diag_on;
    if (!diag_on) return RAYCOST_OFF;
    static int mode;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *value = getenv("BOOT_DIAG_RAYCOST");
        const char *gpu = getenv("BOOT_DIAG_GPUPASS");
        if (!value || !gpu || (*gpu != '1' && *gpu != '2')) return;
        if (!strcmp(value,"1")) mode = RAYCOST_SCENE;
        if (!strcmp(value,"cars")) mode = RAYCOST_CARS;
    });
    return mode;
}

void rt_raycost_post(uint32_t platform, int mode);
#endif

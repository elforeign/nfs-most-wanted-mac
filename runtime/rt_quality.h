#pragma once

#include <stdlib.h>
#include <string.h>

static inline int rt_quality_requested(void) {
    const char *option = getenv("NFS_RT_QUALITY");
    return option && (!strcmp(option, "1") || !strcmp(option, "on"));
}

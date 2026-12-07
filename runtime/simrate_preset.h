#ifndef SIMRATE_PRESET_H
#define SIMRATE_PRESET_H

#include <stdlib.h>
#include <string.h>

static inline int simrate_preset_120(void) {
    const char *value = getenv("NFS_SIMHZ_PRESET");
    return value && !strcmp(value, "120");
}

static inline const char *simrate_rate_setting(void) {
    const char *value = getenv("NFS_SIMHZ");
    return value ? value : simrate_preset_120() ? "120" : NULL;
}

static inline int simrate_replay_clock_enabled(void) {
    const char *value = getenv("NFS_SIMCLOCK");
    return value ? atoi(value) > 0 : simrate_preset_120();
}

#endif

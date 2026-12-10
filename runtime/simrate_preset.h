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

enum { SIMRATE_UNREAD = -2, SIMRATE_AUTO = -1 };

/* Automatic settings follow the effective rate, including display moves. */
static inline int simrate_enabled(int setting, int hz) {
    return setting == SIMRATE_AUTO ? hz > 0 && hz != 60 : setting;
}

static inline int simrate_preset_fix_setting(void) {
    return simrate_preset_120() ? 1 : SIMRATE_AUTO;
}

static inline int simrate_replay_clock_setting(void) {
    const char *value = getenv("NFS_SIMCLOCK");
    return value ? atoi(value) > 0 : simrate_preset_fix_setting();
}

#endif

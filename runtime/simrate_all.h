#ifndef SIMRATE_ALL_H
#define SIMRATE_ALL_H

#include "simrate_preset.h"

static inline int simrate_all_setting(void) {
    const char *value = getenv("NFS_SIMRATE_ALL");
    return value ? (!strcmp(value, "1") || !strcmp(value, "on")) : simrate_preset_fix_setting();
}

static inline int simrate_fix_setting(const char *name) {
    const char *value = getenv(name);
    return value ? (!strcmp(value, "1") || !strcmp(value, "on")) : simrate_all_setting();
}

static inline int simrate_launch_setting(void) {
    const char *value = getenv("NFS_SIMRATE_LAUNCH");
    return value ? (strcmp(value, "0") && strcmp(value, "off")) : simrate_all_setting();
}

static inline int simrate_steer_setting(void) {
    const char *value = getenv("NFS_SIMRATE_STEER");
    return value ? (!strcmp(value, "1") || !strcmp(value, "on")) : simrate_all_setting();
}

#endif

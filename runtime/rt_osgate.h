#pragma once

#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>

// The static-world ray-tracing build crashes inside the GPU driver of M4 Macs on macOS 15 and older, so the
// ray-traced shadows (and with them the world build) default On only on macOS 26 and later. An explicit
// setting still turns them On anywhere. BOOT_FAKE_MACOS_MAJOR overrides the version for tests.
static inline int rt_os_major(void) {
    const char *fake = getenv("BOOT_FAKE_MACOS_MAJOR");
    if (fake && *fake) return atoi(fake);
    char version[32];
    size_t size = sizeof version;
    // Unknown OS must not opt an older driver into the static-world build.
    if (sysctlbyname("kern.osproductversion", version, &size, NULL, 0)) return 0;
    return atoi(version);
}

static inline int rt_osgate_default(void) { return rt_os_major() >= 26; }

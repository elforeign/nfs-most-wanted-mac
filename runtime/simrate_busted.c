// AIPursuit::OnTask (00443BA0) keeps the busted meter at this+0x11C. The pursuit
// think task (this+0x4C, a quarter of the step rate, 15 Hz) caches the increment
// dt * 0.25 (fill) or dt * -0.5 (drain) at this+0x120; the rate-1 task (this+0x50)
// adds that cached value once per simulation step. The cache holds one
// 1/60-second share of the per-second rate, so every step must add its own dt
// share: at 120 Hz the meter would fill and drain twice as fast. With
// NFS_SIMRATE_BUSTED the rate-1 add is scaled by step dt / (1/60); at 60 Hz the
// scale is 1 and nothing changes.
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "host.h"

static int busted_enabled(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *value = getenv("NFS_SIMRATE_BUSTED");
        enabled = value && (!strcmp(value, "1") || !strcmp(value, "on"));
    }
    return enabled;
}

// Called by the OnTask hook in place of the stock call.
void simrate_busted_tick(Cpu *c, void (*orig)(Cpu *)) {
    uint32_t self = c->ecx;
    float scale = argf(c, 1) * 60.0f;
    if (!busted_enabled() || arg(c, 0) != M32(self + 0x50) || !(scale > 0) || fabsf(scale - 1.0f) < 1e-3f) {
        orig(c);
        return;
    }
    float cached = MF32(self + 0x120);
    MF32(self + 0x120) = cached * scale;
    orig(c);
    MF32(self + 0x120) = cached;
}

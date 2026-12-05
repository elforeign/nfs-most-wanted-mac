// SFXCTL_Engine::UpdateRPM (004BC870) and UpdateTorque (004B4080) smooth the
// engine-sound inputs with a fixed 95 / 5 blend at +0x120 (RPM) and +0x128 (torque)
// on every sound update, ignoring the elapsed time they are given. The sound
// update runs once per main-loop pass, so at 120 passes a second the time
// constant halves. With NFS_SIMRATE_ENGINEAUDIO the blend keeps stock 60-pass
// timing: weight 0.95 ^ (dt * 60) on the old value. Passes within 2 % of 1/60 s
// keep the stock blend.
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "host.h"

static int engineaudio_enabled(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *value = getenv("NFS_SIMRATE_ENGINEAUDIO");
        enabled = value && (!strcmp(value, "1") || !strcmp(value, "on"));
    }
    return enabled;
}

// Old-value weight for this pass, or 0 for the stock blend.
static float keep_weight(Cpu *c) {
    float scale = argf(c, 0) * 60.0f;
    if (!engineaudio_enabled() || !(scale > 0) || fabsf(scale - 1.0f) < 0.02f) return 0;
    return powf(0.95f, scale);
}

// target at +target_at, blend at +blend_at
static void reblend(Cpu *c, void (*orig)(Cpu *), uint32_t target_at, uint32_t blend_at) {
    uint32_t self = c->ecx;
    float keep = keep_weight(c), old = MF32(self + blend_at);
    orig(c);
    if (keep > 0) {
        float target = MF32(self + target_at);
        MF32(self + blend_at) = target * (1.0f - keep) + old * keep;
    }
}

void f_004BC870_orig(Cpu *c);
void f_004BC870(Cpu *c) { reblend(c, f_004BC870_orig, 0x118, 0x120); }

void f_004B4080_orig(Cpu *c);
void f_004B4080(Cpu *c) { reblend(c, f_004B4080_orig, 0x124, 0x128); }

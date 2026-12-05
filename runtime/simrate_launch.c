// SuspensionRacer::Burnout::Update (0069EAC0) starts a first-gear burnout on
// the first tick the largest wheel slip passes 0.5 m/s and keeps
// k = BurnoutFrictionTable(slip) * 0.71428573 at +8 until the 1-2 shift
// (0069EB75..0069EBE3). k scales one rear wheel's grip and the rear torque
// split (DoDriveForces 0068F0D0). At 60 Hz slip rises in small steps and that
// first sample lands just past the threshold; at higher rates the wheel spin
// steps past it in one tick, so k comes out about 5 % lower and the launch is
// slower. At rates other than 60 Hz, take k at the threshold itself. The
// burnout count keeps the stock sample.
#include <stdlib.h>
#include <string.h>
#include "host.h"

int pacing_sim_hz(void);

// tGraph<float>::GetValue (0046F7C0) and tGraph<float>::Blend (00653740).
static float graph_value(uint32_t graph, float x) {
    uint32_t points = M32(graph), count = M32(graph + 4);
    if (!points || !count) return 1.0f;
    if (count < 2 || x <= MF32(points)) return MF32(points + 4);
    if (MF32(points + (count - 1) * 8) <= x) return MF32(points + (count - 1) * 8 + 4);
    for (uint32_t i = 0; i + 1 < count; ++i) {
        float x0 = MF32(points + i * 8), x1 = MF32(points + i * 8 + 8);
        if (x0 <= x && x < x1) {
            float t = (x - x0) / (x1 - x0);
            return t * MF32(points + i * 8 + 12) + (1.0f - t) * MF32(points + i * 8 + 4);
        }
    }
    return 1.0f;
}

static int launch_enabled(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *value = getenv("NFS_SIMRATE_LAUNCH");
        enabled = value && strcmp(value, "0") && strcmp(value, "off");
    }
    return enabled;
}

void f_0069EAC0_orig(Cpu *c);
void f_0069EAC0(Cpu *c) {
    uint32_t burnout = c->ecx;
    int hz = launch_enabled() ? pacing_sim_hz() : 0;
    int idle = hz > 0 && hz != 60 && M32(burnout) == 0;
    f_0069EAC0_orig(c);
    // BurnoutFrictionTable 008F8FA8, threshold 008933D4, factor 008AB698.
    if (idle && M32(burnout) != 0)
        MF32(burnout + 8) = graph_value(0x008F8FA8u, MF32(0x008933D4u)) * MF32(0x008AB698u);
}

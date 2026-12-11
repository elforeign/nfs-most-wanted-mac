// SuspensionRacer::Burnout::Update (0069EAC0) starts a first-gear burnout on
// the first tick the largest wheel slip passes 0.5 m/s and keeps
// k = BurnoutFrictionTable(slip) * 0.71428573 at +8 until the 1-2 shift
// (0069EB75..0069EBE3). k scales one rear wheel's grip and the rear torque
// split (DoDriveForces 0068F0D0). At 60 Hz slip rises in small steps and that
// first sample lands just past the threshold; at higher rates the wheel spin
// steps past it in one tick, so k comes out about 5 % lower and the launch is
// slower. At rates other than 60 Hz, take k at the threshold itself. The
// burnout count keeps the stock sample.
//
// That holds only when slip crosses the threshold while the burnout may run.
// A burnout that becomes possible with the wheels already spinning (throttle
// reaching full, the shift into first) samples the same slip at every rate, so
// its stock k stays. TuneWheelParams (006A9B40) either clears the four Burnout
// fields or calls Update, every tick, and nothing reads +0xC while the count is
// zero: an idle call with slip at or below the threshold leaves a mark there,
// and the tick after it is a crossing only while the mark is still set.
//
// A count with bits 0-1 set makes DoDriveForces cut one rear wheel's grip to k
// (the first-gear fishtail). Added cars come from a source whose drive code
// never cuts grip there and whose launches draw count 4, so with their own grip
// selected the fishtail stays inactive for them.
#include "host.h"
#include "simrate_all.h"

int pacing_sim_hz(void);
int car_grip_owns_burnout(uint32_t burnout);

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

void f_0069EAC0_orig(Cpu *c);
void f_0069EAC0(Cpu *c) {
    static int setting = SIMRATE_UNREAD;
    if (setting == SIMRATE_UNREAD) setting = simrate_launch_setting();
    uint32_t burnout = c->ecx;
    int hz = pacing_sim_hz();
    int idle = hz > 0 && hz != 60 && simrate_enabled(setting, hz) && M32(burnout) == 0;
    // BurnoutFrictionTable 008F8FA8, threshold 008933D4, factor 008AB698.
    int crossing = idle && M32(burnout + 0xC) != 0;
    int below = idle && !(MF32(0x008933D4u) < MF32(c->esp + 12));
    f_0069EAC0_orig(c);
    if (crossing && M32(burnout) != 0)
        MF32(burnout + 8) = graph_value(0x008F8FA8u, MF32(0x008933D4u)) * MF32(0x008AB698u);
    else if (idle && M32(burnout) == 0)
        M32(burnout + 0xC) = (uint32_t)below;
    if ((M32(burnout) & 3) && car_grip_owns_burnout(burnout))
        M32(burnout) = 4;
}

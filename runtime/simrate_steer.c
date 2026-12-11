// SuspensionRacer::Steering (constructor 0069D900) assumes 60 steps a second in three places:
// 1. The 0.55 s input mean (+0x18, value at SuspensionRacer+0x140) has 33 slots. It scales the lock limit
//    (CalculateMaxSteering 0068E9E0, table 008F8F58: 1.0 at 0 to 1.35 at 1) and the slew speed (table 008F8F94:
//    1.0 to 1.4). At 120 steps a second the ring overwrites itself after 275 ms, so both swing twice as fast.
// 2. The 0.15 s slew-speed mean (+0x50, value at +0x178) has 9 slots: 75 ms at 120.
// 3. CalculateSteeringSpeed (0068EC70) records table 008F8F80 of |input - last input| / step time into that
//    mean. A digital flip is one step long at any rate, so its share of a correctly sized window halves, and a
//    held analog input (last input is the remapped value, input is the raw one) reads twice the rate.
// Outside 60 Hz by default (the 0 switch or NFS_SIMRATE_ALL=0 restores stock), the stock constructor sizes both rings for the effective rate and the input
// rate is taken over 1/60 s. At 60 Hz, or disabled, every stock argument and field is untouched.
#include "host.h"
#include "simrate_all.h"

void f_0065C5A0_orig(Cpu *c);
void f_0068EC70_orig(Cpu *c);
int pacing_sim_hz(void);

static int steer_hz(void) {
    int hz = pacing_sim_hz();
    return hz > 0 && simrate_enabled(simrate_steer_setting(), hz) && hz != 60 ? hz : 0;
}

void f_0065C5A0(Cpu *c) {
    uint32_t caller = M32(c->esp);
    if (caller == 0x0069D92Fu || caller == 0x0069D949u) { // The long and the short window.
        int hz = steer_hz();
        if (hz) MF32(c->esp + 8) = (float)hz;
    }
    f_0065C5A0_orig(c);
}

// Last inputs of the human-steered cars, newest last. The caller rewrites +0x130 after this call returns.
enum { STEER_CARS = 4, STEER_SPAN = 4 };
static struct { uint32_t car; int span; float last[STEER_SPAN - 1]; } steer_history[STEER_CARS];

void f_0068EC70(Cpu *c) {
    int hz = steer_hz(), span = (hz + 30) / 60;
    if (span > STEER_SPAN) span = STEER_SPAN;
    if (span > 1) {
        uint32_t car = c->ecx, state = M32(c->esp + 4);
        int slot = 0;
        while (slot < STEER_CARS - 1 && steer_history[slot].car != car) ++slot;
        float last = MF32(car + 0x130), raw = MF32(state + 0x8Cu), *old = steer_history[slot].last;
        if (steer_history[slot].car != car || steer_history[slot].span != span) {
            steer_history[slot].car = car;
            steer_history[slot].span = span;
            for (int i = 0; i < span - 1; ++i) old[i] = last;
        }
        float before = old[0];
        for (int i = 0; i < span - 2; ++i) old[i] = old[i + 1];
        old[span - 2] = last;
        MF32(car + 0x130) = raw - (raw - before) * 60.0f / (float)hz;
    }
    f_0068EC70_orig(c);
}

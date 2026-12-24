/* C2 reaches k <= .05 in 11 frames (.183 s) at 60 Hz, within 18 frames.
 * The ignored-signal control is still at k = 1 after all 30 frames.
 * C3 peaks at k = 0 along 200 m of 35 m-spaced lamp posts. The same
 * control reaches k = 1. Tunnel replay: 17 reversals before the hold, 0 after. */
#include "autobeam.h"
#include <math.h>
#include <stdio.h>

static const HLVec3 forward = {1, 0, 0}, opposing = {-1, 0, 0};
static const float tick = 1.f/60;
static unsigned failures;
#define CHECK(cond) do { if (!(cond)) { ++failures; fprintf(stderr, "line %d: %s\n", __LINE__, #cond); } } while (0)

static float step(AutobeamState *s, int lamp, int car) {
#ifdef AUTOBEAM_IGNORE_SIGNALS
    lamp = car = 0;
#endif
    return autobeam_step(s, tick, 20, lamp, 0, car, 0);
}

static void dip(void) {
    AutobeamState s = {0};
    float k = 0;
    for (int i=0; i<60; ++i) k = step(&s, 0, 0);
    CHECK(k == 1);
    int frames_to_dip = 0;
    for (int i=1; i<=30; ++i) {
        double range = autobeam_car_ahead((HLVec3){250-.5*i,0,0}, forward, opposing, 2, 1);
        k = step(&s, 0, range > 0);
        if (k <= .05f && !frames_to_dip) frames_to_dip = i;
    }
    printf("C2: k <= .05 after %d of 30 frames (limit 18, zero means never), final k %.4f\n", frames_to_dip, k);
    CHECK(frames_to_dip > 0 && frames_to_dip <= 18);
}

static void lamp_road(void) {
    AutobeamState s = {0};
    float peak = 0;
    for (int i=0; i<600; ++i) {
        // The car travels 20 m/s in a lane 6 m from the posts.
        double next = 35 - fmod(i*20./60, 35);
        int lamp = autobeam_lamp_ahead((HLVec3){next,6,9}, forward);
        peak = fmaxf(peak, step(&s, lamp, 0));
    }
    printf("C3: peak k %.4f along 200 m of posts (limit 0)\n", peak);
    CHECK(peak == 0);
}

static void tunnel_replay(void) {
    // Night race 15.1.1, tunnel on/off frames. Start at full beam.
    static const int pulses[][2] = {
        {10408,10416}, {10422,10428}, {10429,10435}, {10436,10442},
        {10450,10458}, {10464,10470}, {10471,10485}, {10487,10500}, {10507,10513}
    };
    AutobeamState s = {.rise = 1};
    float previous = 1;
    int direction = 0, reversals = 0;
    for (int frame=10408; frame<=10537; ++frame) {
        int tunnel = 0;
        for (size_t i=0; i<sizeof pulses/sizeof pulses[0]; ++i)
            tunnel |= frame >= pulses[i][0] && frame < pulses[i][1];
        float k = autobeam_step(&s, tick, 83, 0, tunnel, 0, 0);
        if (k == previous) continue;
        int next = k > previous ? 1 : -1;
        if (direction == -next) ++reversals;
        direction = next;
        previous = k;
    }
    printf("Tunnel replay: %d reversals (limit 1)\n", reversals);
    CHECK(reversals <= 1);
}

static void rules(void) {
    CHECK(autobeam_lamp_ahead((HLVec3){-5,25,20}, forward));
    CHECK(!autobeam_lamp_ahead((HLVec3){-5.01,0,0}, forward));
    CHECK(!autobeam_lamp_ahead((HLVec3){60.01,0,0}, forward));
    CHECK(!autobeam_lamp_ahead((HLVec3){0,25.01,0}, forward));
    CHECK(!autobeam_lamp_ahead((HLVec3){0,0,20.01}, forward));
    CHECK(autobeam_car_ahead((HLVec3){250,0,0}, forward, opposing, 1, 0) == 250);
    CHECK(!autobeam_car_ahead((HLVec3){250.01,0,0}, forward, opposing, 1, 0));
    CHECK(!autobeam_car_ahead((HLVec3){100,27,0}, forward, opposing, 1, 0));
    CHECK(autobeam_car_ahead((HLVec3){100,26,0}, forward, opposing, 1, 0) > 0);
    CHECK(autobeam_car_ahead((HLVec3){10,8,0}, forward, opposing, 1, 0) > 0);
    CHECK(!autobeam_car_ahead((HLVec3){10,8.01,0}, forward, opposing, 1, 0));
    CHECK(!autobeam_car_ahead((HLVec3){20,0,7}, forward, opposing, 1, 0));
    CHECK(!autobeam_car_ahead((HLVec3){-20,0,0}, forward, opposing, 1, 0));
    CHECK(!autobeam_car_ahead((HLVec3){100,0,0}, forward, opposing, 1, 1));
    CHECK(!autobeam_car_ahead((HLVec3){100,0,0}, forward, opposing, 0, 0));
    CHECK(autobeam_car_ahead((HLVec3){100,0,0}, forward, forward, 0, 8) == 100);
    CHECK(!autobeam_car_ahead((HLVec3){100,0,0}, forward, forward, 3, 0x18));

    AutobeamState s = {0};
    CHECK(autobeam_step(&s, .1f, 11, 0, 0, 0, 0) == 0);
    for (int i=0; i<5; ++i) CHECK(autobeam_step(&s, .1f, 11.1f, 0, 0, 0, 0) == 0);
    CHECK(autobeam_step(&s, 1, 11.1f, 0, 0, 0, 0) == .15625f); // dt clamps to .1
    CHECK(autobeam_step(&s, .1f, 8, 0, 0, 0, 0) == .5f);
    CHECK(autobeam_step(&s, .1f, 0, 1, 1, 1, 1) == .5f && !s.lamp_hold && !s.car_hold);
    CHECK(autobeam_step(&s, .1f, 8, 0, 1, 0, 0) == 0);
    CHECK(autobeam_step(&s, .1f, 8, 0, 0, 0, 0) == 0);
    CHECK(autobeam_step(&s, .1f, 6.6f, 0, 0, 0, 0) == 0 && !s.armed);
    for (int signal=0; signal<3; ++signal) {
        s = (AutobeamState){0};
        autobeam_step(&s, tick, 20, signal == 0, signal == 1, signal == 2, 0);
        float k = 0;
        for (int i=0; i<119; ++i) k = autobeam_step(&s, tick, 20, 0, 0, 0, 0);
        CHECK(k == 0);
        for (int i=0; i<26; ++i) k = autobeam_step(&s, tick, 20, 0, 0, 0, 0);
        CHECK(k == 1);
    }
}

int main(void) {
    rules();
    if (failures) return 2;
    dip();
    lamp_road();
    tunnel_replay();
#ifdef AUTOBEAM_IGNORE_SIGNALS
    return failures == 2 ? 1 : 2;
#else
    return failures ? 1 : 0;
#endif
}

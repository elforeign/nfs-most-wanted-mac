// Offline BLAS scheduling with a persistent scene, plus the immediate-build paths.
// Paced builds peak at 12 per frame; one car finishes in 8 frames and six in 45.
// -DCAR_PACE_TEST_UNPACED builds 90 and 540 on entry respectively and exits 1.
// First-scene pacing builds 180 parts across 15 frames, at most 12 per frame.
// The original first-scene policy built all 180 in one frame.
#include "car_shadow_pace.h"
#include <stdio.h>
#include <string.h>

enum { CARS = 6, PARTS = 90, CAP = 12, SERIALS = 1 + CARS * PARTS };

typedef struct { unsigned car, serial; } Part;

typedef struct {
    Part parts[SERIALS];
    size_t count;
    bool known[CARS + 1], scheduled[SERIALS], has_scene, pace_first;
    bool chosen[SERIALS];
    unsigned builds[SERIALS], build_count;
} Scene;

static void add_car(Scene *s, unsigned car, unsigned first, unsigned count) {
    for (unsigned i = 0; i < count; ++i)
        s->parts[s->count++] = (Part){car, first + i};
}

static CarShadowPacePart classify(void *context, size_t i) {
    const Scene *s = context;
    Part p = s->parts[i];
    if (s->scheduled[p.serial] || s->chosen[p.serial]) return CAR_SHADOW_PACE_SKIP;
    return s->known[p.car] ? CAR_SHADOW_PACE_KNOWN : CAR_SHADOW_PACE_NEW;
}

static void choose(void *context, size_t i) {
    Scene *s = context;
    unsigned serial = s->parts[i].serial;
    s->chosen[serial] = true;
    s->builds[s->build_count++] = serial;
}

static void choose_all(Scene *s) {
    for (size_t i = 0; i < s->count; ++i)
        if (classify(s, i) != CAR_SHADOW_PACE_SKIP) choose(s, i);
}

static void frame(Scene *s) {
    s->build_count = 0;
    memset(s->chosen, 0, sizeof s->chosen);
    choose_all(s);
    if (s->pace_first && car_shadow_pace_first_batch(s->build_count, s->has_scene)) {
        s->build_count = CAP;
        for (unsigned i = 0; i < CAP; ++i) s->scheduled[s->builds[i]] = true;
        return;
    }
    bool pace = car_shadow_pace_needed(s->build_count, s->has_scene);
#ifdef CAR_PACE_TEST_UNPACED
    pace = false;
#endif
    if (pace) {
        s->build_count = 0;
        memset(s->chosen, 0, sizeof s->chosen);
        car_shadow_pace_select(s->count, s, classify, choose);
    }

    bool held[CARS + 1] = {0};
    bool visible = false;
    for (size_t i = 0; i < s->count; ++i)
        if (classify(s, i) != CAR_SHADOW_PACE_SKIP) held[s->parts[i].car] = true;
    for (size_t i = 0; i < s->count; ++i)
        if (!held[s->parts[i].car]) visible = true;
    if (pace && !visible) {
        choose_all(s);
        memset(held, 0, sizeof held);
    }
    memset(s->known, 0, sizeof s->known);
    for (size_t i = 0; i < s->count; ++i) {
        Part p = s->parts[i];
        s->scheduled[p.serial] |= s->chosen[p.serial];
        s->known[p.car] = !held[p.car];
    }
    s->has_scene = s->count != 0;
}

static Scene active_scene(void) {
    // One resident entity keeps the scene populated while newcomers build.
    Scene s = {.has_scene = true, .scheduled = {true}, .known = {true}};
    add_car(&s, 0, 0, 1);
    return s;
}

static bool capped(const char *name, Scene *s, unsigned cars, unsigned parts_per_car,
                   unsigned cached, unsigned deadline) {
    unsigned missing = cars * parts_per_car - cached;
    unsigned peak = 0, ready = 0, finished = 0, total = 0;
    bool order = true, completion = true;
    for (unsigned f = 1; f <= deadline; ++f) {
        frame(s);
        if (s->build_count > peak) peak = s->build_count;
        for (unsigned i = 0; i < s->build_count; ++i)
            if (s->builds[i] != 1 + cached + total + i) order = false;
        total += s->build_count;
        ready = 0;
        for (unsigned car = 1; car <= cars; ++car) {
            ready += s->known[car];
            completion &= s->known[car] == (cached + f * CAP >= car * parts_per_car);
        }
        if (!finished && ready == cars) finished = f;
    }
    bool pass = peak <= CAP && finished && ready == cars && total == missing && order && completion;
    printf("%s: peak=%u/%u, builds=%u/%u, ready=%u/%u in %u/%u frames, order=%s %s\n",
           name, peak, CAP, total, missing, ready, cars, finished, deadline,
           order ? "ok" : "wrong", pass ? "PASS" : "FAIL");
    return pass;
}

static bool immediate(const char *name, Scene *s, unsigned cars, unsigned expected) {
    frame(s);
    bool pass = s->build_count == expected;
    for (unsigned car = 1; car <= cars; ++car) pass &= s->known[car];
    for (unsigned i = 0; i < s->build_count; ++i) pass &= s->builds[i] == i + 1;
    printf("%s: entry builds=%u/%u %s\n", name, s->build_count, expected, pass ? "PASS" : "FAIL");
    return pass;
}

static bool known_first(void) {
    Scene s = active_scene();
    add_car(&s, 1, 13, 1);             // shares its first BLAS with known car 0
    add_car(&s, 1, 1, 12);
    add_car(&s, 0, 13, 13);
    frame(&s);
    bool pass = s.build_count == 25 && s.known[0] && s.known[1];
    for (unsigned i = 0; i < 13; ++i) pass &= s.builds[i] == i + 13;
    for (unsigned i = 0; i < 12; ++i) pass &= s.builds[i + 13] == i + 1;
    printf("known first with shared BLAS: builds=%u/25, order=%s\n", s.build_count, pass ? "PASS" : "FAIL");
    return pass;
}

static bool first_scene(void) {
    Scene s = {.pace_first = true};
    add_car(&s, 1, 1, PARTS);
    add_car(&s, 2, 1 + PARTS, PARTS);
    unsigned peak = 0, first = 0, total = 0;
    const unsigned expected = (2 * PARTS + CAP - 1) / CAP;
    for (unsigned f = 1; f <= expected; ++f) {
        frame(&s);
        if (s.build_count > peak) peak = s.build_count;
        total += s.build_count;
        if (!first && s.has_scene) first = f;
    }
    bool pass = peak == CAP && first == expected && total == 2 * PARTS && s.known[1] && s.known[2];
    printf("paced first scene: peak=%u/%u, ready at %u/%u, builds=%u/%u %s\n", peak, CAP, first,
           expected, total, 2 * PARTS, pass ? "PASS" : "FAIL");
    return pass;
}

int main(void) {
    Scene single = active_scene(), race = active_scene(), cold = {0};
    add_car(&single, 1, 1, PARTS);
    for (unsigned car = 1; car <= CARS; ++car) {
        add_car(&race, car, 1 + (car - 1) * PARTS, PARTS);
        add_car(&cold, car, 1 + (car - 1) * PARTS, PARTS);
    }
    bool pass = capped("one entering", &single, 1, PARTS, 0, 8);
    pass &= capped("six entering at race start", &race, CARS, PARTS, 0, 45);
    pass &= immediate("six in first scene", &cold, CARS, CARS * PARTS);

    Scene reentry = active_scene();
    add_car(&reentry, 1, 1, PARTS);
    frame(&reentry);
    pass &= reentry.build_count == CAP && !reentry.known[1];
    reentry.count = 1;                 // leave range while still waiting for BLAS
    frame(&reentry);
    pass &= !reentry.build_count && !reentry.known[1];
    add_car(&reentry, 1, 1, PARTS);
    pass &= capped("re-entry with cached BLAS", &reentry, 1, PARTS, CAP, 7);

    Scene at_cap = active_scene(), above_cap = active_scene(), empty = {.has_scene = true};
    add_car(&at_cap, 1, 1, CAP);
    add_car(&above_cap, 1, 1, CAP + 1);
    add_car(&empty, 1, 1, CAP + 1);    // previous scene's entity has left
    pass &= capped("at cap", &at_cap, 1, CAP, 0, 1);
    pass &= capped("one above cap", &above_cap, 1, CAP + 1, 0, 2);
    pass &= immediate("would leave scene empty", &empty, 1, CAP + 1);
    pass &= known_first();
    pass &= first_scene();
    return pass ? 0 : 1;
}

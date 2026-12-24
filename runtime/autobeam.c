#include "autobeam.h"
#include <math.h>

static double dot_xy(HLVec3 a, HLVec3 b) {
    return a.x*b.x + a.y*b.y;
}

static double side(HLVec3 delta, HLVec3 forward) {
    return fabs(delta.y*forward.x - delta.x*forward.y);
}

int autobeam_lamp_ahead(HLVec3 delta, HLVec3 forward) {
    double ahead = dot_xy(delta, forward);
    return ahead >= -5 && ahead <= 60 && side(delta, forward) <= 25 && fabs(delta.z) <= 20;
}

double autobeam_car_ahead(HLVec3 delta, HLVec3 forward, HLVec3 heading,
                         uint32_t on, uint32_t broken) {
    const double traffic_range = 250; // Keep dipping at this distance even with a shorter projection.
    int lit = dot_xy(forward, heading) < 0 ? (on & ~broken & 3) != 0 : (broken & 0x18) != 0x18;
    double ahead = dot_xy(delta, forward);
    if (!lit || !(ahead > 0 && ahead <= traffic_range)) return 0;
    double horizontal = hypot(delta.x, delta.y);
    double range = hypot(horizontal, delta.z);
    if (!(range <= traffic_range && fabs(delta.z) <= .2*range + 2)) return 0;
    return (ahead >= .966*horizontal || (ahead <= 40 && side(delta, forward) <= 8)) ? range : 0;
}

static float smooth(float x) {
    return x*x*(3-2*x);
}

float autobeam_step(AutobeamState *s, float dt, float speed,
                    int lamp, int tunnel, int car, int paused) {
    if (paused || !(dt > 0)) return smooth(s->rise);
    dt = fminf(dt, .1f);
    if (speed >= 11.1f) s->armed = 1;
    if (speed < 6.7f) s->armed = 0;
    s->lamp_hold = lamp ? 1.5f : fmaxf(0, s->lamp_hold - dt);
    s->car_hold = car ? 1.5f : fmaxf(0, s->car_hold - dt);
    s->tunnel_hold = tunnel ? 1.5f : fmaxf(0, s->tunnel_hold - dt);
    s->cast_hold = fmaxf(0, s->cast_hold - dt);
    int clear = s->armed && !s->tunnel_hold && !s->lamp_hold && !s->car_hold && !s->cast_hold;
    int high = clear && s->clear_time >= .5f;
    s->clear_time = clear ? fminf(.5f, s->clear_time + dt) : 0;
    s->rise = high ? fminf(1, s->rise + dt/.4f) : fmaxf(0, s->rise - dt/.2f);
    return smooth(s->rise);
}

#ifndef AUTOBEAM_CORE_ONLY
#include "host.h"
#include "daynight.h"
#include "daynight_lamps.h"
#include "night_lamps.h"
#include <stdlib.h>
#include <strings.h>

static AutobeamState state;
static unsigned cast_failures;

int autobeam_enabled(void) {
    static int on = -1;
    if (on < 0) {
        const char *value = getenv("NFS_AUTO_BEAM");
        on = !value || (strcasecmp(value, "off") && strcmp(value, "0"));
    }
    return on;
}

void autobeam_reset(void) {
    state = (AutobeamState){0};
}

void autobeam_cast_failed(void) {
    state.rise = 0;
    state.cast_hold = 2;
    ++cast_failures;
}

static HLVec3 vector(uint32_t address) {
    return (HLVec3){MF32(address), MF32(address+4), MF32(address+8)};
}

static HLVec3 relative(HLVec3 point, HLVec3 origin) {
    return (HLVec3){point.x-origin.x, point.y-origin.y, point.z-origin.z};
}

static HLVec3 heading(HLVec3 v) {
    double horizontal = hypot(v.x, v.y);
    return isfinite(horizontal) && horizontal > 1e-6
        ? (HLVec3){v.x/horizontal, v.y/horizontal, 0} : (HLVec3){0};
}

/* WorldConn::Reference at +0x30 owns links to the body matrix and velocity.
 * VehicleRenderConn::GetRenderMatrix copies that same matrix before shifting
 * the render pivot. Use the unshifted body position for both cars. */
static HLVec3 motion(uint32_t conn, uint32_t matrix, double *speed) {
    uint32_t ref = M32(conn+0x38);
    HLVec3 v = ref ? vector(ref) : (HLVec3){0};
    *speed = hypot(hypot(v.x, v.y), v.z);
    return heading(*speed > 1 && isfinite(*speed) ? v : vector(matrix));
}

static int lit_post_ahead(HLVec3 position, HLVec3 forward) {
    if (!daynight_lamps_active || !(daynight_lamp_level() > 0)) return 0;
    unsigned n;
    const NightLamp *lamps = night_lamps_current(&n);
    for (unsigned i=0; i<n; ++i) {
        const float *p = lamps[i].position;
        if (autobeam_lamp_ahead(relative((HLVec3){p[0],p[1],p[2]}, position), forward)) return 1;
    }
    return 0;
}

typedef struct {
    double nearest, farthest;
    int oncoming;
} CarSignal;

static CarSignal lit_car_ahead(uint32_t player, HLVec3 position, HLVec3 forward) {
    CarSignal signal = {0};
    uint32_t list = M32(0x009B37CCu), count = M32(0x009B37D4u);
    if (!list || count > 256) return signal;
    uint32_t vtable = M32(player), force = M32(0x009B092Cu) ? 3 : 0;
    for (unsigned i=0; i<count; ++i) {
        uint32_t conn = M32(list+4*i);
        if (!conn || conn == player || M32(conn) != vtable || M32(conn+0x28) != 3 || M8(conn+0x60)) continue;
        uint32_t matrix = M32(conn+0x34), info = M32(conn+0x44);
        if (!matrix || !info) continue;
        HLVec3 delta = relative(vector(matrix+0x30), position);
        double speed;
        HLVec3 direction = motion(conn, matrix, &speed);
        double range = autobeam_car_ahead(delta, forward, direction, M32(info+0x1620)|force, M32(info+0x1624));
        if (range > 0 && (signal.nearest == 0 || range < signal.nearest)) {
            signal.nearest = range;
            signal.oncoming = dot_xy(direction, forward) < 0;
        }
        if (diag_on) signal.farthest = fmax(signal.farthest, hypot(hypot(delta.x, delta.y), delta.z));
    }
    return signal;
}

float autobeam_frame(uint32_t player, uint64_t frame) {
    uint32_t matrix = M32(player+0x34);
    if (!matrix) { autobeam_reset(); return 0; }
    double speed;
    HLVec3 forward = motion(player, matrix, &speed), position = vector(matrix+0x30);
    if (!(forward.x || forward.y) || !isfinite(speed) ||
        !isfinite(position.x) || !isfinite(position.y) || !isfinite(position.z)) {
        autobeam_reset();
        return 0;
    }
    uint32_t sim = M32(0x009885E0u);
    int tunnel = M32(0x00982BA4u) || MF32(0x00982BA8u) != 0;
    int lamp = lit_post_ahead(position, forward);
    CarSignal car = lit_car_ahead(player, position, forward);
    float k = autobeam_step(&state, MF32(0x009259BCu), (float)speed,
                            lamp, tunnel, car.nearest > 0, sim && M32(sim+0x2c) == 4);
    if (diag_on) {
        int postfx_look_variant(const char *);
        static int force = -1, last_reason = -1, last_phase = -1;
        static uint64_t last;
        static double range_seen;
        if (force < 0) {
            const char *mode = getenv("NFS_TEST_AUTO_BEAM");
            force = mode && !strcmp(mode, "low") ? 1 : mode && !strcmp(mode, "high") ? 2 : 0;
        }
        const char *look = force == 2 ? "force-high" : force == 1 ? "force-low" : "auto";
        if (force == 2 && !state.cast_hold) k = 1;
        if (postfx_look_variant("beamsignals") && state.armed && !state.cast_hold) {
            k = 1;
            look = "beamsignals";
        }
        if (force == 1 || postfx_look_variant("beamlow")) {
            k = 0;
            if (force != 1) look = "beamlow";
        }
        const char *reasons[] = {"clear","speed","tunnel","lamp","car","cast"};
        int reason = state.cast_hold ? 5 : !state.armed ? 1 : state.tunnel_hold ? 2 :
                     state.lamp_hold ? 3 : state.car_hold ? 4 : 0;
        int phase = k <= 0 ? 0 : k <= .05f ? 1 : k < 1 ? 2 : 3;
        range_seen = fmax(range_seen, car.farthest);
        if (reason != last_reason || phase != last_phase || frame-last >= 120 || diag_shot_due(frame)) {
            last = frame; last_reason = reason; last_phase = phase;
            diag_event("autobeam: frame=%llu k=%.4f speed=%.2f lamp=%d tunnel=%d car=%.2f oncoming=%d reason=%s heading=%.3f farthest=%.2f fallbacks=%u look=%s",
                       (unsigned long long)frame, k, speed, lamp, tunnel, car.nearest, car.oncoming,
                       reasons[reason], dot_xy(heading(vector(matrix)), forward), range_seen, cast_failures, look);
        }
    }
    return k;
}
#endif

/* Explicit fixed-step override. Without the override every hook delegates unchanged. */
#include "host.h"
#include "simrate_preset.h"
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <string.h>

int user32_display_hz(void);
uint32_t call_guest(Cpu *, uint32_t, int, const uint32_t *);
static int carbon_rate_initialized, carbon_rate_enabled, carbon_rate_hz = 60;

int carbon_sim_hz(void) {
    if (!carbon_rate_initialized) {
        const char *e = simrate_rate_setting();
        carbon_rate_enabled = e != NULL;
        int hz = e ? atoi(e) : 60;
        if (hz < 30 || hz > 480) hz = user32_display_hz();
        if (hz < 30) hz = 60;
        if (hz > 480) hz = 480;
        carbon_rate_hz = hz;
        carbon_rate_initialized = 1;
        if (simrate_preset_120()) {
            int cadence = hz > 60 && hz % 60 == 0;
            fprintf(stderr, "boot: Carbon 120 Hz preset: hz=%d fixed_step=1 real_time_carry=1 drift=%d busted=%d "
                            "vehicle_cadence=%d rival_cadence=%d handover=%d tire_launch_scaling=%d\n",
                    hz, hz > 60, hz != 60, cadence, cadence, cadence, hz != 60 && !cadence);
        }
    }
    return carbon_rate_hz;
}

int carbon_simrate_enabled(void) {
    (void)carbon_sim_hz();
    return carbon_rate_enabled;
}

static float carbon_simrate_step(void) {
    float step = 1.0f / (float)carbon_sim_hz();
    MF32(0x009EBB6Cu) = step;
    return step;
}

void carbon_simrate_construct(Cpu *c, void (*original)(Cpu *)) {
    if (!carbon_simrate_enabled()) { original(c); return; }
    uint32_t self = c->ecx;
    float step = carbon_simrate_step();
    original(c);
    MF32(self + 0x14u) = step;
}

/* Rate and delay are constructor arguments, before its native min(rate,1)
 * and negated delay accumulator. Sub-rate delays must not be scaled twice. */
void carbon_simrate_task(Cpu *c, void (*original)(Cpu *)) {
    if (carbon_simrate_enabled() && carbon_sim_hz() != 60) {
        float k = 60.0f / (float)carbon_sim_hz();
        float rate = MF32(c->esp + 8), delay = MF32(c->esp + 16);
        if (rate > 0.0f && rate < 1.0f) MF32(c->esp + 8) = rate * k;
        else if (delay > 0.0f) MF32(c->esp + 16) = delay / k;
    }
    original(c);
}

/* 00769A20 waits until +41C exceeds 30 in state 3. Native code increments
 * an integer, so carry the fractional 60/hz count without skipping its task
 * callbacks. A new activity or native counter reset discards the remainder. */
void carbon_simrate_intro(Cpu *c, void (*original)(Cpu *)) {
    if (!carbon_simrate_enabled() || carbon_sim_hz() == 60) { original(c); return; }
    static uint32_t owner, written, remainder;
    uint32_t self = c->ecx, state = M32(self + 0x31Cu), count = M32(self + 0x41Cu);
    original(c);
    if (state != 3 || M32(self + 0x41Cu) != count + 1) return;
    if (self != owner || count != written) { owner = self; remainder = 0; }
    remainder += 60;
    uint32_t whole = remainder / (uint32_t)carbon_sim_hz();
    remainder -= whole * (uint32_t)carbon_sim_hz();
    M32(self + 0x41Cu) = written = count + whole;
}

/* NFS_LOCKSTEP=1 (test only): a deterministic race clock. While the game flow
 * (00A99BBC) is racing and the simulation (00B4CFE0 +0x24) runs (3; 4 is
 * paused, e.g. behind a message), every pass posts exactly one step whatever
 * its real time, so a run's ticks, and the scripted inputs keyed to them, repeat. */
static uint64_t carbon_lock_ticks;
static int carbon_lock_running;

static int carbon_lockstep_on(void) {
    static int on = -1;
    if (on < 0) { const char *e = getenv("NFS_LOCKSTEP"); on = e && atoi(e) > 0; }
    return on;
}

/* Steps posted under the lockstep so far, and whether the last pass posted
 * one; returns the step rate, 0 without the lockstep. */
int carbon_lockstep_clock(uint64_t *ticks, int *running) {
    *ticks = carbon_lock_ticks;
    *running = carbon_lock_running;
    return carbon_lockstep_on() ? carbon_sim_hz() : 0;
}

/* Diagnostics: the player's rigid-body state before each lockstep tick (the
 * reads of 006D7EA0 -> 006C6FF0, as the skip-FE pose reader checks them). */
static void carbon_lockstep_sample(void) {
    uint32_t count = M32(0x00A9FF64u), list = M32(0x00A9FF5Cu);
    if (!count || count > 2 || !list) return;
    uint32_t player = M32(list), vt = player ? M32(player) : 0;
    if (player < 8 || !vt || M32(vt + 4) != 0x0076E810u) return;
    uint32_t sim = M32(player - 8), sv = sim ? M32(sim) : 0;
    if (!sv || M32(sv + 0x60) != 0x006D7EA0u) return;
    uint32_t body = M32(sim + 0x4C), bv = body ? M32(body) : 0;
    if (!bv || M32(bv + 0x20) != 0x006C6FF0u) return;
    uint32_t holder = M32(body + 0x30), state = holder ? M32(holder) : 0;
    if (!state) return;
    float p[3], v[3];
    memcpy(p, gptr(state + 0x10), sizeof p);
    memcpy(v, gptr(state + 0x20), sizeof v);
    diag_event("lockstep tick=%llu sim=%.6f pos=%.4f,%.4f,%.4f vel=%.5f,%.5f,%.5f speed=%.5f",
               (unsigned long long)carbon_lock_ticks, MF32(0x00B4CFD8u), p[0], p[1], p[2], v[0], v[1], v[2],
               sqrt((double)v[0] * v[0] + (double)v[1] * v[1] + (double)v[2] * v[2]));
}

/* Diagnostics: every racer's rigid-body state before each lockstep tick. The race (00A98284) holds
 * +0x6A08 racers of 0x384 bytes from +0x18; a racer's key finds its simable in the sorted object
 * table (00AA26B4, 8-byte key/simable pairs, count 00AA26BC), as 006121E0 resolves it. */
static void carbon_lockstep_racers(void) {
    uint32_t race = M32(0x00A98284u), objects = M32(0x00AA26B4u), count = M32(0x00AA26BCu);
    uint32_t n = race ? M32(race + 0x6A08u) : 0;
    if (!objects || count > 16384u || n > 30u) return;
    for (uint32_t r = 0; r < n; ++r) {
        uint32_t key = M32(race + 0x18u + 0x384u * r), lo = 0, hi = count;
        while (lo < hi) {
            uint32_t mid = lo + (hi - lo) / 2u;
            if (M32(objects + 8u * mid) < key) lo = mid + 1u; else hi = mid;
        }
        if (!key || lo >= count || M32(objects + 8u * lo) != key) continue;
        uint32_t sim = M32(objects + 8u * lo + 4u), sv = sim ? M32(sim) : 0;
        if (!sv || M32(sv + 0x60u) != 0x006D7EA0u) continue;
        uint32_t body = M32(sim + 0x4Cu), bv = body ? M32(body) : 0;
        if (!bv || M32(bv + 0x20u) != 0x006C6FF0u) continue;
        uint32_t holder = M32(body + 0x30u), state = holder ? M32(holder) : 0;
        if (!state) continue;
        float p[3], v[3];
        memcpy(p, gptr(state + 0x10u), sizeof p);
        memcpy(v, gptr(state + 0x20u), sizeof v);
        diag_event("lockstep racer=%u tick=%llu sim=%.6f pos=%.4f,%.4f,%.4f vel=%.5f,%.5f,%.5f", r,
                   (unsigned long long)carbon_lock_ticks, MF32(0x00B4CFD8u), p[0], p[1], p[2], v[0], v[1], v[2]);
    }
}

/* Native 006B4CB0 hands out a pass's real time as n = round(t x 3600) units of 1/3600 s (006B4D4D-006B4D5E,
 * kept at 00A996E4, x 009E31E0 into 00A99A5C) but takes m = round(n x 10/9) units of 1/4000 s off its carry
 * (006B4D64-006B4D92, 00A996EC). A pass of a steady length so gains or loses the rounding of n x 10/9 every
 * time: n = 30, one 120 Hz step, hands out 8.333 ms for 8.25 ms taken, and the frame slot that follows the
 * step then settles at 4000/33 = 121.2 passes a second. Under the explicit step the carry keeps what was
 * handed out instead, so step time follows real time. The recorded-input path (00A99660) has no carry. */
void carbon_simrate_real_time(void) {
    if (!carbon_simrate_enabled() || M32(0x00A99660u)) return;
    double n = (double)(int32_t)M32(0x00A996E4u), m = floor(n * MF32(0x009D6354u) + 0.5);
    MF32(0x00A996ECu) = (float)(MF32(0x00A996ECu) + m * MF32(0x009C2664u) - n * MF32(0x009E31E0u));
}

/* Native 00761150 counts elapsed fixed steps, carries the remainder and posts
 * one Sim::Message. Its reciprocal 009EC0A8 and cap 8 are fixed at 60 Hz;
 * keep that original path intact and use the selected reciprocal/cap here. */
void carbon_simrate_batch(Cpu *c, void (*original)(Cpu *)) {
    int carbon_look_holds_sim(void);
    if (diag_on && carbon_look_holds_sim()) {
        carbon_lock_running = 0;
        c->eax &= 0xFFFFFF00u;
        c->esp += 4;
        return;
    }
    uint32_t manager = M32(0x00B4CFE0u);
    int lock = carbon_lockstep_on() && M32(0x00A99BBCu) == 6 && manager && M32(manager + 0x24u) == 3;
    carbon_lock_running = lock;
    if (lock) {
        MF32(0x00B4D7ECu) = 0.0f;
        MF32(c->esp + 4) = 1.0f / (float)carbon_sim_hz();
        if (diag_on && carbon_lock_ticks < 64u * (uint64_t)carbon_sim_hz()) { carbon_lockstep_sample(); carbon_lockstep_racers(); }
        ++carbon_lock_ticks;
    } else if (!carbon_simrate_enabled()) { original(c); return; }
    float step = carbon_simrate_step();
    int posted = 0;
    if (M32(0x00B4CFE0u)) {
        double elapsed = (double)MF32(0x00B4D7ECu) + MF32(c->esp + 4);
        if (elapsed >= step) {
            /* Divide by the actual float step so an exact step is one tick. */
            double count = floor(elapsed / step);
            uint32_t cap = 8u * (uint32_t)carbon_sim_hz() / 60u;
            uint32_t n = count > cap ? cap : (uint32_t)count;
            MF32(0x00B4D7ECu) = count > cap ? 0.0f : (float)fmax(0, elapsed - n * (double)step);
            uint32_t id = M32(0x00B4D7E8u), alloc[] = {0x1c, 1};
            uint32_t message = call_guest(c, 0x00561590u, 2, alloc);
            if (message) {
                uint32_t args[] = {0, n, 0, 0, id};
                c->ecx = message;
                call_guest(c, 0x00672C70u, 5, args);
            }
            posted = 1;
        } else MF32(0x00B4D7ECu) = (float)elapsed;
    }
    c->eax = (c->eax & 0xFFFFFF00u) | (uint32_t)posted;
    c->esp += 4;
}

/* Same native callbacks, order and mode gate as 0076ACE0 (once per step: 0076ADBE,
 * one step per message pass, 00672EEB). The rate callback consumes unscaled step
 * seconds; its result scales dt for slow motion. */
static uint64_t carbon_step_count;
void carbon_simrate_advance(Cpu *c, void (*original)(Cpu *)) {
    if (!carbon_simrate_enabled()) { original(c); return; }
    ++carbon_step_count;
    float step = carbon_simrate_step();
    uint32_t self = c->ecx;
    call_guest(c, 0x0076AC90u, 0, NULL);
    uint32_t mode = M32(self + 0x28u);
    if (!mode) {
        MF32(self + 0x1Cu) = 1.0f;
        M32(self + 0x24u) = 0;
    } else {
        uint32_t key = 0x0075C250u;
        c->ecx = M32(mode + 4);
        uint32_t callback = call_guest(c, 0x0060CB50u, 1, &key);
        if (callback) {
            uint32_t args[2];
            memcpy(&args[0], &step, sizeof step);
            args[1] = M32(self + 0x1Cu);
            c->ecx = callback;
            call_guest(c, M32(M32(callback) + 4), 2, args);
            MF32(self + 0x1Cu) = (float)ST(0); x87_pop(c);
        }
        key = 0x0066B500u;
        c->ecx = M32(M32(self + 0x28u) + 4);
        callback = call_guest(c, 0x0060CB50u, 1, &key);
        if (callback) {
            uint32_t arg = M32(self + 0x24u);
            c->ecx = callback;
            M32(self + 0x24u) = call_guest(c, M32(M32(callback) + 4), 1, &arg);
            c->ecx = callback;
            arg = call_guest(c, M32(M32(callback) + 8), 0, NULL);
            c->ecx = self;
            call_guest(c, 0x00764BC0u, 1, &arg);
        }
    }
    double dt = x87_round(c, (double)MF32(self + 0x1Cu) * step);
    MF32(self + 0x14u) = (float)dt;
    x87_push(c, M32(self + 0x24u) == 3 && dt > MF32(0x009EBB68u) ? dt : (double)MF32(0x009C248Cu));
    c->esp += 4;
}

/* Rolling-start hand-over. While the race-start NIS plays, the race flow (00763300) advances it each step
 * (0045E690 from 007634D2: its tracks run on the previous step's dt +0x24, which is then added to the clock
 * +0x20) and then runs the car step (0045DA30: each car's path pose, clamped at the path's end, goes to the
 * mover 006E2530, which sets velocity from the pose change). The step the clock passes the end +0x28 ends
 * the scripted drive; two steps later the cars are reset to the start speed and move from that step on.
 * At 60 Hz the clock lands on the end (2.999998) one step after the path's last pose and passes it the
 * step after: the pose is held one step, the cars rest, and they move again three 1/60 s steps after the
 * last pose. At 120 Hz the clock passes the end (3.000012) one step after the last pose, so the cars coast
 * two 1/120 s steps and start 1/24 s early. At k x 60 Hz keep the 60 Hz time: from the step the clock
 * would reach the end (within half a step), 3k - 2 steps run the tracks on an even share of the time left,
 * so the clock stays under the end and the pose is held; then the native dt passes it and the cars move
 * again 3k steps after the last pose, as at 60 Hz (k = 1 is the native sequence). */
static uint32_t carbon_nis_self;
static int carbon_nis_held = -1;
void carbon_simrate_nis(Cpu *c, void (*original)(Cpu *)) {
    int hz = carbon_sim_hz(), k = hz / 60, hold = 3 * k - 2;
    uint32_t self = c->ecx;
    if (!carbon_simrate_enabled() || k < 2 || hz != 60 * k || M32(c->esp) != 0x007634D7u) {
        original(c);
        return;
    }
    float now = MF32(self + 0x20u), end = MF32(self + 0x28u);
    if (self != carbon_nis_self || carbon_nis_held < 0 || now >= end) {
        carbon_nis_held = -1;
        if ((double)now + MF32(self + 0x24u) < (double)end - 0.5 / hz || now >= end) { original(c); return; }
        carbon_nis_self = self;
        carbon_nis_held = 0;
        if (diag_on && simrate_preset_120()) diag_event("simrate rolling-start handover: hz=%d hold=%d steps", hz, hold);
    }
    if (carbon_nis_held < hold) {
        MF32(self + 0x24u) = (float)(((double)end - now) / (hold - carbon_nis_held + 1));
        ++carbon_nis_held;
    } else carbon_nis_held = -1;
    original(c);
}

/* 006BE570 adds ftol(k * dt * [arg2] * speed^4) drift points on each scoring
 * step (006BECF9-006BED4C) and drops the fraction, so shorter steps drop more.
 * Keep the native 1/60 s cadence: a step inside a 1/60 s slot passes 0 and
 * banks [arg2]; the slot's last step passes the banked sum, so one native
 * truncation covers the slot. [arg2] is read only by that product; the same
 * path adds dt to the combo clock (+0x70/+0x20), which marks a scoring step.
 * With diagnostics on, count awarded points against the untruncated value. */
void carbon_simrate_drift(Cpu *c, void (*original)(Cpu *)) {
    int hz = carbon_sim_hz();
    int carry = carbon_simrate_enabled() && hz > 60;
    uint32_t self = c->ecx, sp = c->esp, combo = M32(self + 0x70u);
    if ((!carry && !diag_on) || M8(self + 3u) || !combo) { original(c); return; }
    static uint32_t owner, phase;
    static float banked;
    float amount = MF32(M32(sp + 8u)), pass = amount, clock = MF32(combo + 0x20u);
    int last = 1;
    if (carry) {
        if (self != owner) { owner = self; phase = 0; banked = 0.0f; }
        phase += 60;
        last = phase >= (uint32_t)hz;
        if (last) phase -= (uint32_t)hz;
        pass = last ? banked + amount : 0.0f;
    }
    uint32_t tally = M32(combo + 0x2Cu), before = tally ? M32(tally + 8u) : 0;
    double exact = 0.0;
    if (diag_on) {
        uint32_t body = M32(sp + 12u);
        c->ecx = body;
        call_guest(c, M32(M32(body) + 0xA4u), 0, NULL);
        double speed = (float)ST(0); x87_pop(c);
        c->ecx = self;
        exact = (M32(M32(sp + 16u)) * 0.5 + 1.0) / 1000.0 * MF32(M32(sp + 4u)) * speed * speed * speed * speed;
    }
    if (carry) {
        /* Own frame: the passed value, then the five arguments and the return. */
        c->esp = sp - 4u; MF32(c->esp) = pass;
        uint32_t slot = c->esp;
        c->esp -= 24u;
        for (uint32_t i = 0; i < 24u; i += 4u) M32(c->esp + i) = i == 8u ? slot : M32(sp + i);
    }
    original(c);
    c->esp = sp + 24u;
    int scored = M32(self + 0x70u) == combo && MF32(combo + 0x20u) != clock;
    if (carry) banked = last ? 0.0f : scored ? banked + amount : banked;
    if (diag_on && scored && M32(combo + 0x2Cu) == tally && tally) {
        static uint32_t steps, zero, points, plain, unmatched;
        static double truth, scale = 1.0;
        uint32_t add = M32(tally + 8u) - before;
        if (pass > 0.0f) {
            if (add == (uint32_t)(exact * pass)) scale = 1.0;
            else if (add == (uint32_t)(exact * pass * 2.0)) scale = 2.0;
            else ++unmatched;
        }
        /* plain: what the native per-step truncation awards without the carry. */
        truth += exact * amount * scale; plain += (uint32_t)(exact * amount * scale);
        points += add; zero += !add;
        if (!(++steps & 63u))
            diag_event("simrate drift: hz=%d steps=%u zero=%u points=%u plain=%u exact=%.1f rate500=%d unmatched=%u",
                       hz, steps, zero, points, plain, truth, scale == 2.0, unmatched);
    }
}

/* 00449820 (pursuit OnTask, this = pursuit + 4): the quarter-rate task (+0x3C)
 * caches dt * 0.25 (fill, x4 variant) or dt * -0.5 (drain) at +0x138 from its
 * own accumulated time, one 1/60 s share of the per-second rate; the rate-1
 * task (+0x40) adds that share to the meter at +0x134 on every step
 * (00449849-00449855). Scale the add by 60/hz so the meter keeps its
 * per-second rate at any step rate; the cached value is restored afterwards. */
void carbon_simrate_busted(Cpu *c, void (*original)(Cpu *)) {
    uint32_t self = c->ecx;
    if (!carbon_simrate_enabled() || carbon_sim_hz() == 60 || M32(c->esp + 4u) != M32(self + 0x40u)) {
        original(c);
        return;
    }
    float cached = MF32(self + 0x138u);
    MF32(self + 0x138u) = cached * (60.0f / (float)carbon_sim_hz());
    original(c);
    MF32(self + 0x138u) = cached;
}

/* At a whole multiple of 60 Hz the vehicle's force model keeps the native 1/60 s cadence. Chassis
 * 00703A70 and rival AI Simple chassis 00704620 share a slot with engine 006FFE60 (drive train,
 * wheel torque 006E3840). Both step on the slot's first step with dt x n (n = hz / 60 steps per slot).
 * The body integrates on every step (006F64A0 -> 006E8B40: v += dt F / m, x += dt v), then clears force
 * and torque (state +0x50, +0x60) and, when awake (+0x5D == 0) with bit 1 of its flags clear (+0x1C,
 * sampled into +0x1E), puts in the next step's gravity: F.y = mass (+0x2C) x [[body + 0x38] + 0xE4]
 * (006F6515-006F6548). So on a slot's first step the chassis' net force and torque (added through
 * 006E8870) and that gravity are added n - 1 more times, and on the other steps the gravity is taken
 * out: the body has the 60 Hz step's velocity at once and moves at it in n equal parts, so the
 * suspension meets the positions it meets at 60 Hz (n part steps of one force end 1/4 short at n = 2).
 * Other rates keep the per-term scalings below: their slots would hold unequal step counts, and a
 * 144 Hz launch on such slots is 0.10-0.18 s slower than at 60 Hz. */
static int carbon_cadence_rate(void) {
    return carbon_simrate_enabled() && carbon_sim_hz() > 60 && carbon_sim_hz() % 60 == 0;
}
typedef struct {
    uint32_t car;
    uint64_t origin, step, chassis;
    uint32_t ai_input, ai_samples;
    float ai_sum[3];
} CarbonCadence;
static CarbonCadence carbon_cadence_cars[128];
/* Diagnostics: chassis run/skipped, engine run/skipped, engine steps of cars without this chassis,
 * chassis steps that found a force other than the body's gravity. */
static uint32_t carbon_cadence_stats[6];
static float carbon_cadence_gravity;
static void carbon_cadence_report(void) {
    static uint32_t calls;
    if (++calls & 2047u) return;
    diag_event("simrate cadence: hz=%d chassis=%u+%u engine=%u+%u plain=%u gravity=%.4f other=%u", carbon_sim_hz(),
               carbon_cadence_stats[0], carbon_cadence_stats[1], carbon_cadence_stats[2], carbon_cadence_stats[3],
               carbon_cadence_stats[4], carbon_cadence_gravity, carbon_cadence_stats[5]);
}
/* The steps this call stands for (n); 0 inside a slot (skip). A car's slots count from its own first step
 * (a car that did not step on the previous step starts a new slot at once): that step settles the
 * suspension after a spawn and must run whole. Both behaviours hold the car at +0x40 (006FFE91, 00703A95)
 * and the engine steps first, so the pair shares one slot count. An engine uses the native step until
 * its paired chassis joins the cadence.
 * Under the lockstep the count is the lockstep's own, which puts scripted input on slot starts. */
static uint32_t carbon_cadence_steps(uint32_t self, int chassis, CarbonCadence **slot) {
    uint32_t n = (uint32_t)carbon_sim_hz() / 60u, car = M32(self + 0x40u) ? M32(self + 0x40u) : self;
    uint64_t k = carbon_lock_running && carbon_lock_ticks ? carbon_lock_ticks - 1u : carbon_step_count;
    CarbonCadence *s = NULL, *spare = NULL;
    for (uint32_t tries = 0, i = (car >> 4) & 127u; tries < 128u && !s; ++tries, i = (i + 1u) & 127u) {
        CarbonCadence *e = &carbon_cadence_cars[i];
        if (e->car == car) s = e;
        else if (!spare && (!e->car || e->step + 1u < k || e->step > k)) spare = e;
    }
    if (!s) s = spare;
    *slot = s;
    if (!s) return 1;
    if (s->car != car || (s->step != k && s->step + 1u != k))
        *s = (CarbonCadence){ .car = car, .origin = k };
    s->step = k;
    if (chassis) s->chassis = k + 1u;   /* the step after this chassis step; 0: none yet */
    else if (!s->chassis || (s->chassis != k && s->chassis != k + 1u)) return 1;
    return (k - s->origin) % n ? 0 : n;
}

/* Simple can also be used by a local player under native AI control. The
 * registered local-player interface's Simable is at -8 (0076E810 -> 0076E740). */
static int carbon_cadence_local_player(uint32_t owner) {
    uint32_t list = M32(0x00A9FF5Cu), count = M32(0x00A9FF64u);
    if (!owner || !list || count > 2u) return 0;
    for (uint32_t i = 0; i < count; ++i) {
        uint32_t player = M32(list + 4u * i), vt = player ? M32(player) : 0;
        if (player >= 8u && vt && M32(vt + 4u) == 0x0076E810u && M32(player - 8u) == owner) return 1;
    }
    return 0;
}

/* AI input getters 0043BCE0/0043BD00/0043BCF0 read steer, gas and brake
 * at +BC/+C0/+C4. Simple suspension and the engine read the same interface
 * (+0x54 and +0x108 respectively). The controller runs ahead of both, so the
 * slot start can use its newest command plus the samples from skipped
 * steps. Restore the native values before returning to the controller. */
static void carbon_cadence_sample_ai(CarbonCadence *slot, uint32_t input) {
    if (!slot->ai_samples || slot->ai_input != input) {
        slot->ai_input = input;
        slot->ai_samples = 0;
        memset(slot->ai_sum, 0, sizeof slot->ai_sum);
    }
    for (uint32_t i = 0; i < 3; ++i) slot->ai_sum[i] += MF32(input + 0xBCu + 4u * i);
    ++slot->ai_samples;
}

static void carbon_cadence_update(Cpu *c, void (*original)(Cpu *), uint32_t input,
                                  const CarbonCadence *slot) {
    if (!slot || !slot->ai_samples || slot->ai_input != input) {
        original(c);
        return;
    }
    uint32_t commands = input + 0xBCu;
    uint32_t saved[3];
    memcpy(saved, gptr(commands), sizeof saved);
    for (uint32_t i = 0; i < 3; ++i) {
        float *value = &MF32(commands + 4u * i);
        *value = (*value + slot->ai_sum[i]) / (float)(slot->ai_samples + 1u);
    }
    original(c);
    memcpy(gptr(commands), saved, sizeof saved);
}
static void carbon_cadence_add(Cpu *c, uint32_t body, const float *force) {
    uint32_t sp = c->esp, ecx = c->ecx, eax = c->eax;
    c->esp = sp - 0x40u;
    for (uint32_t i = 0; i < 6u; ++i) MF32(c->esp + 0x20u + 4u * i) = force[i];
    uint32_t args[2] = { c->esp + 0x20u, c->esp + 0x2Cu };
    c->ecx = body;
    call_guest(c, 0x006E8870u, 2, args);
    c->ecx = ecx; c->eax = eax; c->esp = sp;
}
static void carbon_simrate_suspension(Cpu *c, void (*original)(Cpu *), int simple) {
    if (!carbon_cadence_rate()) { original(c); return; }
    uint32_t self = c->ecx, input = simple ? M32(self + 0x54u) : 0;
    if (simple) {
        uint32_t vt = input ? M32(input) : 0;
        if (!vt || M32(vt + 0x10u) != 0x0043BCE0u || carbon_cadence_local_player(M32(self + 0x2Cu))) {
            original(c);
            return;
        }
    }
    uint32_t body = M32(self + 0xCCu);
    uint32_t holder = body ? M32(body + 0x30u) : 0, state = holder ? M32(holder) : 0;
    uint32_t record = body ? M32(body + 0x38u) : 0;
    CarbonCadence *slot;
    uint32_t n = carbon_cadence_steps(self, 1, &slot);
    if (!M32(self + 0xD0u) || !state || !record || (simple && !M32(self + 0xD4u))) {
        if (slot) slot->ai_samples = 0;
        original(c);
        return;
    }
    float gravity = !M8(state + 0x5Du) && !(M8(state + 0x1Eu) & 2u) ? MF32(record + 0xE4u) * MF32(state + 0x2Cu) : 0.0f;
    float add[6] = { 0.0f, -gravity, 0.0f, 0.0f, 0.0f, 0.0f };
    if (!n) {
        if (input) carbon_cadence_sample_ai(slot, input);
        if (diag_on) ++carbon_cadence_stats[1];
        uint32_t sp = c->esp;
        /* 006E8870 wakes the body and ends its no-gravity state: only with gravity to take out. */
        if (gravity != 0.0f) carbon_cadence_add(c, body, add);
        c->esp = sp + 8u;
        return;
    }
    float before[6], extra = (float)(n - 1u);
    for (uint32_t i = 0; i < 6u; ++i) before[i] = MF32(state + (i < 3u ? 0x50u : 0x54u) + 4u * i);
    if (diag_on) {
        static int rival_reported;
        if (simple && !rival_reported && simrate_preset_120()) {
            rival_reported = 1;
            diag_event("simrate rival cadence: hz=%d chassis interval=%u steps", carbon_sim_hz(), n);
        }
        ++carbon_cadence_stats[0];
        carbon_cadence_stats[5] += before[0] != 0.0f || before[1] != gravity || before[2] != 0.0f;
        carbon_cadence_gravity = MF32(record + 0xE4u);
        carbon_cadence_report();
    }
    MF32(c->esp + 4u) = MF32(c->esp + 4u) * (float)n;
    carbon_cadence_update(c, original, input, slot);
    if (slot) slot->ai_samples = 0;
    int any = 0;
    for (uint32_t i = 0; i < 6u && n > 1u; ++i) {
        add[i] = (MF32(state + (i < 3u ? 0x50u : 0x54u) + 4u * i) - before[i] + (i == 1u ? gravity : 0.0f)) * extra;
        any |= add[i] != 0.0f;
    }
    if (any) carbon_cadence_add(c, body, add);
}
void carbon_simrate_chassis(Cpu *c, void (*original)(Cpu *)) {
    carbon_simrate_suspension(c, original, 0);
}
void carbon_simrate_simple(Cpu *c, void (*original)(Cpu *)) {
    carbon_simrate_suspension(c, original, 1);
}
void carbon_simrate_engine(Cpu *c, void (*original)(Cpu *)) {
    if (!carbon_cadence_rate()) { original(c); return; }
    CarbonCadence *slot;
    uint32_t n = carbon_cadence_steps(c->ecx, 0, &slot);
    if (diag_on) { ++carbon_cadence_stats[n > 1u ? 2 : n ? 4 : 3]; carbon_cadence_report(); }
    if (!n) { c->esp += 8u; return; }
    MF32(c->esp + 4u) = MF32(c->esp + 4u) * (float)n;
    carbon_cadence_update(c, original, n > 1u ? M32(c->ecx + 0x108u) : 0, slot);
}

/* 006EE920 (tire update, this = tire; arg 5 dt) averages the wheel torque by 0.5
 * per step (+0xF0, 006EF211-006EF237) and, while sliding (traction +0x10C < 1),
 * removes traction * (1 - traction) of the slip +0xEC per step (006EF257-006EF293)
 * before integrating the wheel speed +0xCC (006EF29B-006EF2AD). Scale both to the
 * 60 Hz retention over the same time; the rest of the update runs at the current
 * step. The correction lands just before 006DF6D0 checks the wheel's sign.
 * Only at rates off the cadence above (not a whole multiple of 60 Hz). */
typedef struct { uint32_t tire; float dt, torque; } CarbonTire;
static const CarbonTire *carbon_tire;
static int carbon_tire_rate(void) {
    return carbon_simrate_enabled() && carbon_sim_hz() != 60 && !carbon_cadence_rate();
}
void carbon_simrate_tire(Cpu *c, void (*original)(Cpu *)) {
    if (!carbon_tire_rate()) { original(c); return; }
    const CarbonTire *previous = carbon_tire;
    CarbonTire current = { c->ecx, MF32(c->esp + 0x14u), MF32(c->ecx + 0xF0u) };
    carbon_tire = &current;
    original(c);
    carbon_tire = previous;
}
void carbon_simrate_checksign(Cpu *c, void (*original)(Cpu *)) {
    const CarbonTire *t = carbon_tire;
    if (t && t->tire == c->ecx && M32(c->esp) == 0x006EF2B8u) {
        uint32_t tire = c->ecx;
        double traction = MF32(tire + 0x10Cu), radius = MF32(tire + 0xC0u), inertia = MF32(0x00A63594u);
        if (!M8(tire + 0x134u) && traction >= 0 && traction < 1 && t->dt > 0 && radius > 0 && inertia > 0) {
            double steps60 = 60.0 / carbon_sim_hz(), weight = 1.0 - pow(0.5, steps60);
            double stock = MF32(tire + 0xF0u), delta_torque = (2 * weight - 1) * (stock - t->torque);
            double free = 1.0 - traction, stock_removal = free * traction;
            double removal = -expm1(steps60 * log1p(-stock_removal));
            double accel = free * delta_torque / inertia +
                           (stock_removal - removal) * MF32(tire + 0xECu) / (t->dt * radius);
            MF32(tire + 0xF0u) = (float)(stock + delta_torque);
            MF32(tire + 0x104u) = (float)(MF32(tire + 0x104u) + accel);
            MF32(tire + 0xCCu) = (float)(MF32(tire + 0xCCu) + t->dt * accel);
        }
    }
    original(c);
}

/* 006EF990 (first-gear burnout update, this = chassis + 0xF4; args dt, speed,
 * largest wheel slip, wheel, yaw rate): when idle (+0 == 0), below 20 m/s and
 * with the slip past 0.5 m/s it starts a burnout from g = graph 00A63A88 (slip):
 * k = g * 0.71428573 at +8 and count = trunc((1.5 - g) * 6 + (wheel & 1)) at +0
 * (006EFA45-006EFAA8). The drive forces (006E04E0) apply the fishtail only while
 * count & 3 is nonzero. A standing start breaks the driven wheels loose in one
 * step, so the sampled slip is one step of spin-up from rest, dt x the tire's
 * torque weight (006EE920): 17.98 m/s after a 1/60 s step at weight 0.5 (count
 * 5, k 0.509), 5.12 m/s after 1/120 s at weight 1 - 0.5^(60/hz) (k 0.574; the
 * graph is not monotonic, so other rates also change the count: 30 Hz gives 6).
 * At other rates off the cadence, start from the slip of one 60 Hz step. */
void carbon_simrate_burnout(Cpu *c, void (*original)(Cpu *)) {
    uint32_t self = c->ecx, sp = c->esp;
    int hz = carbon_sim_hz(), idle = M32(self) == 0;
    float slip = MF32(sp + 12u), speed = MF32(sp + 8u);
    if (idle && carbon_tire_rate() && slip > MF32(0x009C2888u)) {
        /* First-step spin-up from rest is dt x torque weight: scale to one 60 Hz step. */
        double scaled = slip * (hz / 60.0) * 0.5 / (1.0 - pow(0.5, 60.0 / hz));
        MF32(sp + 12u) = (float)scaled;
        original(c);
        MF32(sp + 12u) = slip;
    } else original(c);
    if (!idle || !M32(self)) return;
    if (diag_on && carbon_lock_running)
        diag_event("lockstep burnout tick=%llu self=%08x speed=%.5f slip=%.5f count=%u k=%.6f",
                   (unsigned long long)carbon_lock_ticks, self, speed, slip, M32(self), MF32(self + 8u));
}

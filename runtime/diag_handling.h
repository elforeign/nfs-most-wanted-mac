// MW player-car samples. Included by the Most Wanted side of diag.c.
#pragma once

static FILE *handling_log;
static uint32_t handling_wheels[4], handling_unloaded[4];

void f_0068E370(Cpu *c);
void mw_recorded_wheel_forces(Cpu *c, void (*update_free)(Cpu *));
void car_grip_set_stock_wheel_forces(void (*tick)(Cpu *));

static void handling_update_free(Cpu *c) {
    for (unsigned i = 0; i < 4; ++i)
        if (handling_wheels[i] == c->ecx) ++handling_unloaded[i];
    f_0068E370(c);
}

static void handling_wheel_forces(Cpu *c) {
    mw_recorded_wheel_forces(c, handling_update_free);
}

static int handling_init(const char *dir) {
    const char *value = getenv("BOOT_DIAG_HANDLING");
    if (!value || strcmp(value, "1")) return 0;
    char path[1024];
    snprintf(path, sizeof path, "%s/handling.tsv", dir);
    handling_log = fopen(path, "w");
    if (!handling_log) return 0;
    setvbuf(handling_log, NULL, _IOLBF, BUFSIZ);
    fputs("frame\ttick\tsim_s\tx_m\ty_m\tz_m\tspeed_ms\tvx_ms\tvz_ms\tyaw_rad_s\tgear_id\tshift_s\trpm"
          "\tthrottle\tbrake\tsteer\tsteer_deg\twheels_on_ground"
          "\tw0_slip_ms\tw1_slip_ms\tw2_slip_ms\tw3_slip_ms\tw0_angle_turns\tw1_angle_turns\tw2_angle_turns\tw3_angle_turns"
          "\ttach_needle_deg\tw0_load\tw1_load\tw2_load\tw3_load"
          "\tw0_unloaded\tw1_unloaded\tw2_unloaded\tw3_unloaded\tburnout_count\tburnout_k\n",
          handling_log);
    car_grip_set_stock_wheel_forces(handling_wheel_forces);
    return 1;
}

static float handling_tach_needle(uint32_t player) {
    // LocalPlayer::GetHud, FEngHud's Tachometer and FEObject::SetRotation (005B8200).
    uint32_t hud = M32(player + 0x28), tach = hud ? M32(hud + 0x2C4) : 0;
    if (!tach || M32(M32(tach + 0x30) + 4) != 0x0059EB30u) return NAN;
    uint32_t needle = M32(tach + 0x40), pose = needle ? M32(needle + 0x2C) : 0;
    return pose ? atan2f(MF32(pose + 0x30), MF32(pose + 0x34)) * 114.591559f : NAN;
}

static void handling_frame(uint64_t frame, uint32_t tick, uint32_t player, uint32_t simable) {
    // IRigidBody::GetAngularVelocity may adjust the interface pointer before reading the body.
    uint32_t rigid = M32(simable + 0x4C);
    if (!rigid) return;
    switch (M32(M32(rigid) + 0x28)) {
    case 0x006711A0u: break;
    case 0x00676DC0u: rigid -= 8; break;
    case 0x00676DE0u: rigid -= 0x18; break;
    default: return;
    }
    uint32_t state_ref = M32(rigid + 0x30), body = state_ref ? M32(state_ref) : 0;
    uint32_t suspension = M32(simable + 0xC4);   // PVehicle +0xF0 -> ISuspension
    if (!body || !suspension || M32(suspension) != 0x008ABAC8u) return;
    uint32_t chassis = suspension - 0x4C;       // SuspensionRacer constructor 006B1BB0
    uint32_t transmission = M32(chassis + 0x60), input = M32(chassis + 0x58);
    uint32_t engine = M32(chassis + 0x5C);
    if (transmission && M32(transmission) != 0x008AB720u) transmission = 0;
    if (engine && M32(engine) != 0x008AB6E0u) engine = 0;
    uint32_t controls = input && M32(M32(input) + 8) == 0x0069CBB0u ? input + 8 : 0;
    float vx = MF32(body + 0x20), vy = MF32(body + 0x24), vz = MF32(body + 0x28);
    float slip[4], angle[4], load[4];
    for (unsigned i = 0; i < 4; ++i) {
        uint32_t wheel = M32(suspension + 0x168 + i * 4);
        if (handling_wheels[i] != wheel) {
            handling_wheels[i] = wheel;
            handling_unloaded[i] = 0;
        }
        load[i] = wheel ? MF32(wheel + 0xD4) : NAN;
        // SuspensionRacer::GetWheelSlip (006A94F0) and GetWheelSlipAngle (006A9710).
        slip[i] = wheel ? MF32(wheel + 0xF0) : NAN;
        angle[i] = wheel ? MF32(wheel + 0x118) : NAN;
    }
    float steer = MF32(chassis + 0x11C);   // SuspensionRacer::DoHumanSteering, before conversion to turns
    fprintf(handling_log,
            "%llu\t%u\t%.9g\t%.9g\t%.9g\t%.9g\t%.9g\t%.9g\t%.9g\t%.9g\t%d\t%.9g\t%.9g"
            "\t%.9g\t%.9g\t%.9g\t%.9g\t%u\t%.9g\t%.9g\t%.9g\t%.9g\t%.9g\t%.9g\t%.9g\t%.9g\t%.9g"
            "\t%.9g\t%.9g\t%.9g\t%.9g\t%u\t%u\t%u\t%u\t%d\t%.9g\n",
            (unsigned long long)frame, tick, MF32(0x009885D8u),
            MF32(body + 0x10), MF32(body + 0x14), MF32(body + 0x18),
            sqrtf(vx * vx + vy * vy + vz * vz), vx, vz, MF32(body + 0x34),
            transmission ? (int32_t)M32(transmission + 0x38) : -1,
            transmission ? MF32(transmission + 0x3C) : NAN,
            engine ? MF32(engine + 0x12C) : NAN,
            controls ? MF32(controls + 0x14) : NAN, controls ? MF32(controls + 0x18) : NAN,
            controls ? MF32(controls + 4) : NAN, steer >= 180 ? steer - 360 : steer,
            M32(suspension + 0xB0), slip[0], slip[1], slip[2], slip[3], angle[0], angle[1], angle[2], angle[3],
            handling_tach_needle(player), load[0], load[1], load[2], load[3],
            handling_unloaded[0], handling_unloaded[1], handling_unloaded[2], handling_unloaded[3],
            // SuspensionRacer::Burnout (+0x10C): remaining count and factor k (Burnout::Update 0069EAC0).
            (int32_t)M32(chassis + 0x10C), MF32(chassis + 0x114));
}

static void handling_sample(uint64_t frame, uint32_t tick) {
    static uint32_t last_tick = UINT32_MAX;
    if (tick == last_tick) return;
    last_tick = tick;
    uint32_t players = M32(0x0092D87Cu), count = M32(0x0092D884u);
    for (unsigned i = 0; players && i < count; ++i) {
        uint32_t player = M32(players + 4 * i);
        if (player && M32(player + 0x1C) == 0) {
            uint32_t simable = M32(player - 8);   // LocalPlayer::GetSimable thunk 006F8FB0
            if (simable && M32(simable + 0x58) == player) handling_frame(frame, tick, player, simable);
            return;
        }
    }
}

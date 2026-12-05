// SuspensionRacer::Tire::UpdateLoaded averages wheel torque by 0.5 per tick
// and removes traction*(1-traction) of slip per tick (0069E15B..0069E20A).
// Scale those two factors to the stock 60 Hz retention over the same time.
// The rest of the stock update still runs at the current timestep.
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "host.h"

int simrate_tire_hz;
static double torque_weight;

// Called when the scheduler chooses or changes its effective rate.
void simrate_tire_set_hz(int hz) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *value = getenv("NFS_SIMRATE_TIRE");
        enabled = !value || (strcmp(value, "0") && strcmp(value, "off"));
    }
    simrate_tire_hz = enabled && hz > 0 && hz != 60 ? hz : 0;
    if (simrate_tire_hz) torque_weight = 1.0 - pow(0.5, 60.0 / hz);
}

typedef struct {
    uint32_t tire;
    float dt, previous_torque;
    double ticks_at_60hz, torque_weight;
} TireUpdate;
static _Thread_local const TireUpdate *update;

void f_0069DA90_orig(Cpu *c);
void simrate_tire_loaded(Cpu *c) {
    const TireUpdate *previous = update;
    TireUpdate current = {
        c->ecx, argf(c, 4), MF32(c->ecx + 0xF4), 60.0 / simrate_tire_hz, torque_weight
    };
    update = &current;
    f_0069DA90_orig(c);
    update = previous;
}

static void correct_spin(uint32_t tire, const TireUpdate *entry) {
    double traction = MF32(tire + 0x110);
    double radius = MF32(tire + 0xC4), inertia = MF32(0x008F8AB0u);
    if (M8(tire + 0x134) || !(traction >= 0 && traction < 1) ||
        !(entry->dt > 0 && radius > 0 && inertia > 0)) return;

    double stock_torque = MF32(tire + 0xF4);
    double change = stock_torque - entry->previous_torque;
    double torque_delta = (2 * entry->torque_weight - 1) * change;
    double free = 1.0 - traction;
    double stock_removal = free * traction;
    double removal = -expm1(entry->ticks_at_60hz * log1p(-stock_removal));
    double delta = free * torque_delta / inertia +
                   (stock_removal - removal) * MF32(tire + 0xF0) / (entry->dt * radius);

    MF32(tire + 0xF4) = (float)(stock_torque + torque_delta);
    MF32(tire + 0x108) = (float)(MF32(tire + 0x108) + delta);
    // Add only the corrected increment. The stock integration already used
    // the wheel speed after recontact and any reset from CheckForBrakeLock.
    MF32(tire + 0xD0) = (float)(MF32(tire + 0xD0) + entry->dt * delta);
}

void f_0068E2E0_orig(Cpu *c);
void f_0068E2E0(Cpu *c) {
    if (simrate_tire_hz && M32(c->esp) == 0x0069E215u &&
        update && update->tire == c->ecx)
        correct_spin(c->ecx, update);
    f_0068E2E0_orig(c);
}

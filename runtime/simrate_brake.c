// Below 2.5 m/s with the brake held, InputPlayer::DoAutoReverse (0069CEF0) shifts
// to reverse and swaps the pedals; the tires keep braking for two ticks after
// that tick at any rate. At faster rates hold gas 0 / brake = the held pedal for
// the extra ticks that keep that tail at 33.3 ms, in the chassis update only.
// Gearbox, clutch and engine read the stock controls.
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "host.h"

static int extra_ticks;

// Called when the scheduler chooses or changes its effective rate.
void simrate_brake_set_hz(int hz) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *value = getenv("NFS_SIMRATE_BRAKE");
        enabled = value && (!strcmp(value, "1") || !strcmp(value, "on"));
    }
    extra_ticks = enabled && hz > 60 ? (int)lround(2.0 * (hz / 60.0 - 1.0)) : 0;
}

typedef struct {
    uint32_t chassis, input, transmission;
    int hold;
} Car;
static Car cars[8];

static Car *car_by_input(uint32_t input) {
    for (unsigned i = 0; i < 8; ++i)
        if (cars[i].chassis && cars[i].input == input) return &cars[i];
    return 0;
}

static int gear(const Car *car) { return (int32_t)M32(car->transmission + 0x38); }

void f_0069CEF0_orig(Cpu *c);
void f_0069CEF0(Cpu *c) {
    Car *car = extra_ticks ? car_by_input(c->ecx + 0x48) : 0;   // PInput's IInput
    int before = car ? gear(car) : 0;
    f_0069CEF0_orig(c);
    if (car && before != 0 && gear(car) == 0) car->hold = extra_ticks;
}

void f_006B1DD0_orig(Cpu *c);
void f_006B1DD0(Cpu *c) {
    if (!extra_ticks) { f_006B1DD0_orig(c); return; }
    uint32_t chassis = c->ecx, input = M32(chassis + 0x58), transmission = M32(chassis + 0x60);
    if (!input || M32(M32(input) + 8) != 0x0069CBB0u ||   // PInput::GetControls: input + 8
        !transmission || M32(transmission) != 0x008AB720u) { f_006B1DD0_orig(c); return; }
    Car *car = 0;
    for (unsigned i = 0; i < 8 && !car; ++i)
        if (cars[i].chassis == chassis) car = &cars[i];
    for (unsigned i = 0; i < 8 && !car; ++i)
        if (!cars[i].chassis) car = &cars[i];
    if (!car) car = &cars[0];
    if (car->chassis != chassis || car->input != input || car->transmission != transmission)
        *car = (Car){chassis, input, transmission, 0};

    uint32_t gas = input + 0x1C, brake = input + 0x20;   // controls + 0x14 / + 0x18
    float held = MF32(gas);   // in reverse the gas control carries the brake pedal
    if (car->hold > 0 && (gear(car) != 0 || !(held > 0))) car->hold = 0;
    if (car->hold <= 0) { f_006B1DD0_orig(c); return; }
    float saved_brake = MF32(brake);
    MF32(gas) = 0.0f;
    MF32(brake) = held;
    f_006B1DD0_orig(c);
    MF32(gas) = held;
    MF32(brake) = saved_brake;
    --car->hold;
}

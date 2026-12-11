"""MW timing hook coverage with the effective simulation rate.

Broken control on main: at 120 Hz with no switches, 1/6 fixes active (tire).
Expected: 6/6 at 120 Hz, 0/6 at 60 Hz, and each explicit override wins.
"""

from pathlib import Path
import re
import subprocess
import tempfile

RT = Path(__file__).resolve().parent
HARNESS = r'''
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "host.h"

enum { SELF = 0x1000, INPUT = 0x2000, VTABLE = 0x3000, TRANS = 0x4000 };
uint8_t *G;
static int brake_ticks;
static int hz;
int pacing_sim_hz(void) { return hz; }
int car_grip_owns_burnout(uint32_t burnout) { (void)burnout; return 0; }
int pacing_lockstep_now(void) { return 1; }
int user32_simclock_live(void);
extern int simrate_tire_hz;
void simrate_tire_set_hz(int hz);
void f_0069DA90_orig(Cpu *c) { abort(); }
void f_0068E2E0_orig(Cpu *c) { abort(); }
void simrate_brake_set_hz(int hz);
void f_0069CEF0(Cpu *c);
void f_006B1DD0(Cpu *c);
void f_0069EAC0(Cpu *c);
void simrate_busted_tick(Cpu *c, void (*orig)(Cpu *));
void f_004BC870(Cpu *c);

void f_0069CEF0_orig(Cpu *c) { M32(TRANS + 0x38) = 0; }
void f_006B1DD0_orig(Cpu *c) {
    brake_ticks += MF32(INPUT + 0x1C) == 0.0f && MF32(INPUT + 0x20) == 1.0f;
}
void f_0069EAC0_orig(Cpu *c) {
    if (MF32(c->esp + 12) <= 0.5f) return;
    M32(c->ecx) = 1;
    MF32(c->ecx + 8) = 0.5f;
}
static void busted_orig(Cpu *c) { MF32(c->ecx + 0x11C) += MF32(c->ecx + 0x120); }
void f_004BC870_orig(Cpu *c) {
    MF32(c->ecx + 0x118) = 1.0f;
    MF32(c->ecx + 0x120) = 0.05f;
}
void f_004B4080_orig(Cpu *c) { abort(); }

static void sample(void) {
    G = calloc(1, 0x900000);
    if (!G) abort();
    brake_ticks = 0;
    Cpu c = {0};
    c.ecx = SELF;
    c.esp = 0x5000;
    simrate_tire_set_hz(hz);
    simrate_brake_set_hz(hz);
    M32(SELF + 0x58) = INPUT;
    M32(SELF + 0x60) = TRANS;
    M32(INPUT) = VTABLE;
    M32(VTABLE + 8) = 0x0069CBB0u;
    M32(TRANS) = 0x008AB720u;
    M32(TRANS + 0x38) = 1;
    MF32(INPUT + 0x1C) = 1.0f;
    f_006B1DD0(&c);
    c.ecx = INPUT - 0x48;
    f_0069CEF0(&c);
    c.ecx = SELF;
    for (int tick = 0; tick < 3; ++tick) f_006B1DD0(&c);

    MF32(0x008AB698u) = 0.7f;
    MF32(0x008933D4u) = 0.5f;          // slip crosses the threshold: below, then above
    MF32(c.esp + 12) = 0.25f;
    f_0069EAC0(&c);
    MF32(c.esp + 12) = 1.0f;
    f_0069EAC0(&c);
    MF32(c.esp + 12) = 0.0f;
    M32(SELF + 0x50) = 1;
    M32(c.esp + 4) = 1;
    MF32(c.esp + 8) = 1.0f / hz;
    MF32(SELF + 0x120) = 2.0f;
    simrate_busted_tick(&c, busted_orig);
    MF32(SELF + 0x120) = 0.0f;
    MF32(c.esp + 4) = 1.0f / hz;
    f_004BC870(&c);

    printf("%d %d %d %d %d %d\n", brake_ticks == 2, MF32(SELF + 8) == 0.7f,
           MF32(SELF + 0x11C) == 1.0f,
           fabsf(MF32(SELF + 0x120) - (1.0f - sqrtf(0.95f))) < 1e-6f,
           simrate_tire_hz != 0, user32_simclock_live() != 0);
    free(G);
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc; ++i) {
        hz = atoi(argv[i]);
        sample();
    }
}
'''
FIXES = ('NFS_SIMRATE_BRAKE', 'NFS_SIMRATE_LAUNCH',
         'NFS_SIMRATE_BUSTED', 'NFS_SIMRATE_ENGINEAUDIO')
ALL = 'NFS_SIMRATE_ALL'
PRESET = {'NFS_SIMHZ_PRESET': '120'}
ON = (1,) * len(FIXES)
OFF = (0,) * len(FIXES)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        harness = Path(tmp) / 'harness.c'
        user32 = (RT / 'user32.m').read_text()
        simclock = re.search(r'^int user32_simclock_live\(void\) \{.*?^\}', user32, re.M | re.S)[0]
        harness.write_text('#include "simrate_all.h"\n' + HARNESS + '\n' + simclock)
        exe = Path(tmp) / 'harness'
        subprocess.run(['clang', '-std=c11', '-Werror', '-I', RT, '-I', RT.parent / 'recomp',
                        harness, RT / 'simrate_brake.c', RT / 'simrate_launch.c',
                        RT / 'simrate_busted.c', RT / 'simrate_engineaudio.c',
                        RT / 'simrate_tire.c', '-o', exe], check=True)

        def check_rates(settings, cases):
            run = subprocess.run([exe, *(str(hz) for hz, _ in cases)],
                                 env={'PATH': '/usr/bin:/bin', 'BOOT_KEYS': 'seq:sim:4,RETURN', **settings},
                                 capture_output=True, text=True, check=True)
            actual = [tuple(map(int, line.split())) for line in run.stdout.splitlines()]
            switches = FIXES + ('NFS_SIMRATE_TIRE', 'NFS_SIMCLOCK')
            assert len(actual) == len(cases), run.stdout
            for (hz, expected), result in zip(cases, actual):
                assert result == expected, f'{hz} Hz {settings}: {dict(zip(switches, result))}, expected {expected}'

        def check(settings, expected, tire=1, clock=1, hz=120):
            check_rates(settings, [(hz, expected + (tire, clock))])

        check({}, ON)
        check({}, OFF, tire=0, clock=0, hz=60)
        check_rates({}, [(60, OFF + (0, 0)), (120, ON + (1, 1)), (60, OFF + (0, 0))])
        check(PRESET, ON)
        check({'NFS_SIMHZ_PRESET': 'off'}, ON)
        check({**PRESET, ALL: '0'}, OFF)
        check({'NFS_SIMRATE_TIRE': '0'}, ON, tire=0)
        check({**PRESET, 'NFS_SIMRATE_TIRE': 'off'}, ON, tire=0)
        check({'NFS_SIMCLOCK': '0'}, ON, clock=0)
        check({**PRESET, 'NFS_SIMCLOCK': '0'}, ON, clock=0)
        check({'BOOT_KEYS': 'seq:RETURN'}, ON, clock=0)
        check({ALL: '0'}, OFF)
        check({ALL: '1'}, ON)
        for override in ('0', 'off'):
            for index, fix in enumerate(FIXES):
                expected = tuple(int(i != index) for i in range(len(FIXES)))
                check({fix: override}, expected)
                check({**PRESET, ALL: '1', fix: override}, expected)
        for override in ('1', 'on'):
            for index, fix in enumerate(FIXES):
                check({ALL: '0', fix: override}, tuple(int(i == index) for i in range(len(FIXES))))
    print('simrate_all_test: defaults 6/6 On at 120 Hz and 0/6 at 60 Hz, overrides passed')


if __name__ == '__main__':
    main()

"""At 120 Hz preset-only enables 6/6 MW fixes (main: 1/6, stock tire correction).
Unset keeps the tire correction and leaves all five opt-in fixes Off.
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
int pacing_sim_hz(void) { return 120; }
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
    M32(c->ecx) = 1;
    MF32(c->ecx + 8) = 0.5f;
}
static void busted_orig(Cpu *c) { MF32(c->ecx + 0x11C) += MF32(c->ecx + 0x120); }
void f_004BC870_orig(Cpu *c) {
    MF32(c->ecx + 0x118) = 1.0f;
    MF32(c->ecx + 0x120) = 0.05f;
}
void f_004B4080_orig(Cpu *c) { abort(); }

int main(void) {
    G = calloc(1, 0x900000);
    if (!G) return 2;
    Cpu c = {0};
    c.ecx = SELF;
    c.esp = 0x5000;
    simrate_tire_set_hz(120);
    simrate_brake_set_hz(120);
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
    f_0069EAC0(&c);
    M32(SELF + 0x50) = 1;
    M32(c.esp + 4) = 1;
    MF32(c.esp + 8) = 1.0f / 120;
    MF32(SELF + 0x120) = 2.0f;
    simrate_busted_tick(&c, busted_orig);
    MF32(SELF + 0x120) = 0.0f;
    MF32(c.esp + 4) = 1.0f / 120;
    f_004BC870(&c);

    printf("%d %d %d %d %d %d\n", brake_ticks == 2, MF32(SELF + 8) == 0.7f,
           MF32(SELF + 0x11C) == 1.0f,
           fabsf(MF32(SELF + 0x120) - (1.0f - sqrtf(0.95f))) < 1e-6f,
           simrate_tire_hz == 120, user32_simclock_live() != 0);
    free(G);
}
'''
FIXES = ('NFS_SIMRATE_BRAKE', 'NFS_SIMRATE_LAUNCH',
         'NFS_SIMRATE_BUSTED', 'NFS_SIMRATE_ENGINEAUDIO')
ALL = 'NFS_SIMRATE_ALL'
PRESET = {'NFS_SIMHZ_PRESET': '120'}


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

        def check(settings, expected, tire=1, clock=0):
            run = subprocess.run([exe], env={'PATH': '/usr/bin:/bin', 'BOOT_KEYS': 'seq:sim:4,RETURN', **settings},
                                 capture_output=True, text=True, check=True)
            actual = tuple(map(int, run.stdout.split()))
            expected = expected + (tire, clock)
            switches = FIXES + ('NFS_SIMRATE_TIRE', 'NFS_SIMCLOCK')
            assert actual == expected, f'{settings}: {dict(zip(switches, actual))}, expected {expected}'

        check({}, (0,) * len(FIXES))
        check(PRESET, (1,) * len(FIXES), clock=1)
        check({'NFS_SIMHZ_PRESET': 'off'}, (0,) * len(FIXES))
        check({**PRESET, ALL: '0'}, (0,) * len(FIXES), clock=1)
        check({**PRESET, 'NFS_SIMRATE_TIRE': 'off'}, (1,) * len(FIXES), tire=0, clock=1)
        check({**PRESET, 'NFS_SIMCLOCK': '0'}, (1,) * len(FIXES))
        check({**PRESET, 'BOOT_KEYS': 'seq:RETURN'}, (1,) * len(FIXES))
        check({ALL: '0'}, (0,) * len(FIXES))
        check({ALL: '1'}, (1,) * len(FIXES))
        for override in ('0', 'off'):
            for index, fix in enumerate(FIXES):
                check({ALL: '1', fix: override}, tuple(int(i != index) for i in range(len(FIXES))))
                check({**PRESET, fix: override}, tuple(int(i != index) for i in range(len(FIXES))), clock=1)
        for override in ('1', 'on'):
            for index, fix in enumerate(FIXES):
                check({ALL: '0', fix: override}, tuple(int(i == index) for i in range(len(FIXES))))
    print('simrate_all_test: 33 environments passed, preset 6/6 On, unset 1/6 On (tire)')


if __name__ == '__main__':
    main()

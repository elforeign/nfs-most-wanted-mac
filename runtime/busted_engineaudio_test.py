"""Busted meter and engine-sound blends at other rates (simrate_busted.c, simrate_engineaudio.c).

Replays pinned fragments of AIPursuit::OnTask (00443BA0), SFXCTL_Engine::UpdateRPM
(004BC870) and UpdateTorque (004B4080) through the production hook code at 60 and
120 per second. Bar: meter fill time (0 to 5.0), drain time (3.0 to 0) and the 63 %
time of the RPM and torque blends at 120 within 1 % of 60; the 60 result with the
switches on is bit-identical to off; a repeat at the same rate differs by 0.00.
Broken control (switches off, 120): all four times 0.500x of 60 Hz, FAIL; on: fill
+0.00 %, drain -0.55 % (one 1/120 s step), blends -0.03 %.
"""
import hashlib
import subprocess
import sys
import tempfile
from pathlib import Path

RT = Path(__file__).resolve().parent
DECOMP = RT.parents[1] / 'decomp/src'
# (file, first line, last line, sha256 of those lines + newline)
FRAGMENTS = [
    ('speed_0043db80.c', 4723, 4730, '5bb7d6d24b204be40c4485ed82074eba0c3280de8fb0f70abebfe3694bd76e74'),
    ('speed_0043db80.c', 5008, 5013, '6dd1ff346b84050d4786af33bfc353974e1d7443e95a3e66b897f5a1ed4257d7'),
    ('speed_0043db80.c', 5019, 5021, '34408c5f3112077d57128de0a0b57783be31f9ac23d9589091fe09963030331d'),
    ('speed_004b7850.c', 5641, 5645, 'b49de7fcbd546513d8bc8d20ebbef6e3af1efb35ee3a4e88b7cf005ef1690092'),
    ('speed_004b12b0.c', 3367, 3370, '59dc7a6e5c2a554e00fc2af78d9e772ff1519734f70982bc2892b0f2142e8190'),
]
LIMIT = .01

HARNESS = r'''
#include "host.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
uint8_t *G;
enum { SELF = 0x00100000, SLOW = 0x1111, FAST = 0x2222 };
static int mode;   // 0 fill, 1 drain
static int sim_hz;
int pacing_sim_hz(void) { return sim_hz; }
// Stock OnTask: the pursuit task (+0x4C) caches the increment, the rate-1 task (+0x50)
// adds it and clamps the meter at 0.
void f_00443BA0_orig(Cpu *c) {
    uint32_t self = c->ecx;
    float dt = argf(c, 1);
    if (arg(c, 0) == M32(self + 0x50)) {
        float meter = MF32(self + 0x11C);
        MF32(self + 0x11C) = MF32(self + 0x120) + meter;
        if (!(0.0f <= MF32(self + 0x120) + meter)) MF32(self + 0x11C) = 0;
        return;
    }
    MF32(self + 0x120) = mode ? dt * -0.5f : dt * 0.25f;
}
void simrate_busted_tick(Cpu *c, void (*orig)(Cpu *));
static void run_busted(int hz, int drain) {
    mode = drain;
    Cpu c = {0};
    c.ecx = SELF; c.esp = 0x00200000;
    M32(SELF + 0x4C) = SLOW; M32(SELF + 0x50) = FAST;
    MF32(SELF + 0x11C) = drain ? 3.0f : 0.0f;
    for (int step = 1; step < 100 * hz; ++step) {
        if ((step - 1) % (hz / 15) == 0) {   // 15 Hz task: dt = 1/15
            M32(c.esp + 4) = SLOW; MF32(c.esp + 8) = 1.0f / 15;
            simrate_busted_tick(&c, f_00443BA0_orig);
        }
        M32(c.esp + 4) = FAST; MF32(c.esp + 8) = 1.0f / hz;
        simrate_busted_tick(&c, f_00443BA0_orig);
        float m = MF32(SELF + 0x11C);
        if (drain ? m <= 0.0f : m > 5.0f) {
            uint32_t bits; memcpy(&bits, &m, 4);
            printf("%.6f %08x\n", (float)step / hz, bits);
            return;
        }
    }
    printf("none 0\n");
}
// Stock blends as decompiled; the target is held at 1000 with the offset terms 0.
void f_004BC870_orig(Cpu *c) {
    uint32_t s = c->ecx;
    MF32(s + 0x11C) = MF32(s + 0x118);
    float v = MF32(s + 0x400) + MF32(s + 0x140) + MF32(s + 0x1C4) + MF32(s + 0x140);
    MF32(s + 0x118) = v;
    MF32(s + 0x120) = (float)((double)v * 0.05 + (double)MF32(s + 0x120) * 0.95);
}
void f_004B4080_orig(Cpu *c) {
    uint32_t s = c->ecx;
    MF32(s + 0x124) = MF32(s + 0x144) + MF32(s + 0x5C);
    MF32(s + 0x128) = (float)((double)MF32(s + 0x128) * 0.95 + (double)(MF32(s + 0x144) + MF32(s + 0x5C)) * 0.05);
}
void f_004BC870(Cpu *c);
void f_004B4080(Cpu *c);
static void run_blend(int hz, int torque) {
    Cpu c = {0};
    c.ecx = SELF; c.esp = 0x00200000;
    MF32(SELF + 0x400) = 1000.0f; MF32(SELF + 0x144) = 1000.0f;
    float prev = 0, y = 0;
    for (int pass = 1; pass < 10 * hz; ++pass) {
        MF32(c.esp + 4) = 1.0f / hz;
        (torque ? f_004B4080 : f_004BC870)(&c);
        y = MF32(SELF + (torque ? 0x128 : 0x120));
        if (y >= 632.1206f) {
            float t = ((pass - 1) + (632.1206f - prev) / (y - prev)) / hz;
            uint32_t bits; memcpy(&bits, &y, 4);
            printf("%.6f %08x\n", t, bits);
            return;
        }
        prev = y;
    }
    printf("none 0\n");
}
int main(int argc, char **argv) {
    G = calloc(1, 0x01000000);
    sim_hz = atoi(argv[1]);
    int which = atoi(argv[2]);
    if (which < 2) run_busted(sim_hz, which); else run_blend(sim_hz, which - 2);
    return 0;
}
'''
NAMES = ['fill 0 -> 5.0', 'drain 3.0 -> 0', 'RPM blend 63 %', 'torque blend 63 %']


def build(tmp):
    (tmp / 'harness.c').write_text(HARNESS)
    exe = tmp / 'harness'
    subprocess.run(['clang', '-std=c11', '-O1', '-Werror', '-I', str(RT), '-I', str(RT.parent / 'recomp'),
                    str(tmp / 'harness.c'), str(RT / 'simrate_busted.c'), str(RT / 'simrate_engineaudio.c'),
                    '-o', str(exe)], check=True)
    return exe


def run(exe, hz, which, setting=None):
    env = {'PATH': '/usr/bin:/bin'}
    if setting is not None:
        env['NFS_SIMRATE_BUSTED'] = env['NFS_SIMRATE_ENGINEAUDIO'] = setting
    t, bits = subprocess.run([str(exe), str(hz), str(which)], capture_output=True, text=True, env=env,
                             check=True).stdout.split()
    return float(t), bits


def main():
    if DECOMP.exists():
        for name, a, b, sha in FRAGMENTS:
            lines = (DECOMP / name).read_text(errors='replace').splitlines()
            text = '\n'.join(lines[a - 1:b]) + '\n'
            digest = hashlib.sha256(text.encode()).hexdigest()
            if sha is None:
                print(f'pin {name}:{a}-{b} {digest}')
                sys.exit(2)
            assert digest == sha, f'{name}:{a}-{b} changed'
    ok = True
    with tempfile.TemporaryDirectory() as tmp:
        exe = build(Path(tmp))
        for which, label in enumerate(NAMES):
            r = {(hz, setting): run(exe, hz, which, setting)
                 for hz in (60, 120) for setting in (None, '0', '1')}
            native = r[60, '0']
            repeat = abs(run(exe, 60, which)[0] - native[0])
            ident = r[60, None] == r[60, '1'] == native
            on = r[120, None][0] / native[0] - 1
            off = r[120, '0'][0] / native[0] - 1
            print(f'{label}: 60 Hz {native[0]:.4f} s, 120 Hz off {r[120, "0"][0]:.4f} s ({off:+.1%}, '
                  f'must FAIL), 120 Hz default {r[120, None][0]:.4f} s ({on:+.2%}), '
                  f'60 default == on == off {ident}, repeat {repeat:.2f}')
            ok &= abs(on) <= LIMIT and abs(off) > LIMIT and ident and repeat == 0 and r[120, None] == r[120, '1']
    print('busted_engineaudio_test:', 'PASS' if ok else 'FAIL')
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())

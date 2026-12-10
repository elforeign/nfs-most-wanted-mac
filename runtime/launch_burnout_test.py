"""Burnout start factor and launch time at other simulation rates (simrate_launch.c).

Part 1 replays the burnout start (Burnout::Update 0069EB75..0069EBE3) on the
recorded first rear-slip samples past 0.5 m/s, M3 GTR race 15.1.1:
60 Hz 0.254 -> 0.686, 120 Hz 0.186 -> 1.935. k at 120 must be within 1 % of 60.
Stock (NFS_SIMRATE_LAUNCH off): 0.6947 vs 0.6590, 5.1 % apart, FAIL;
default at 120 Hz: 0.6947 vs 0.7000, 0.8 %, pass; 60 Hz identical in all settings.

Part 2 reads pinned launch traces (7 delays per arm, GO to GO+1.2 s): mean time
GO -> 10 m/s, 120 vs 60, within max(1 %, 8.3 ms). Broken control, 120 Hz with
the tire fix only: +46.2 ms, FAIL. Arms named in PASS_ARMS must pass.
"""
import csv
import hashlib
from collections import defaultdict
from pathlib import Path
from statistics import mean
import subprocess
import sys
import tempfile

RT = Path(__file__).resolve().parent
TRACE = RT / 'fixtures/launch_burnout.tsv'
DECOMP = RT.parents[1] / 'decomp/src/speed_0069bf60.c'
# Start branch of SuspensionRacer::Burnout::Update as decompiled (11 lines from
# 'if (*(int *)this == 0) {'); the stock replay below follows it.
FRAGMENT_SHA = 'e379da9c64dc3ceceb6b90d21025bb30a26306a77d9f072e0a62a13c237b4913'
SLIPS = {60: (0.254, 0.686), 120: (0.186, 1.935)}
CONTROL_ARM, PASS_ARMS = '120-tire', ()
TARGET, LIMIT_REL, LIMIT_ABS = 10.0, .01, .0083

HARNESS = r'''
#include "host.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
uint8_t *G;
static int hz;
int pacing_sim_hz(void) { return hz; }
// Stock start branch: speed < BurnOutMaxSpeed (20), slip > 0.5,
// k = table(slip) * 0.71428573, count = trunc((1.5 - table) * 6 + (wheel & 1)).
static float table(float x) {
    static const float p[][2] = {{0, 1}, {5, .8f}, {9, .9f}, {12.6f, .833f}, {17.1f, .72f}, {25, .65f}};
    if (x <= p[0][0]) return p[0][1];
    for (int i = 0; i < 5; ++i)
        if (p[i][0] <= x && x < p[i + 1][0]) {
            float t = (x - p[i][0]) / (p[i + 1][0] - p[i][0]);
            return t * p[i + 1][1] + (1.0f - t) * p[i][1];
        }
    return p[5][1];
}
void f_0069EAC0_orig(Cpu *c) {
    uint32_t b = c->ecx;
    float speed = argf(c, 1), slip = argf(c, 2);
    if (M32(b) == 0 && speed < 20 && slip > .5f) {
        float v = table(slip);
        MF32(b + 8) = v * 0.71428573f;
        M32(b) = (uint32_t)(int)((1.5f - v) * 6 + (float)(arg(c, 3) & 1));
    }
}
void f_0069EAC0(Cpu *c);
int main(int argc, char **argv) {
    hz = atoi(argv[1]);
    G = calloc(1, 0x01000000);
    uint32_t pts = 0x008F8CDC;
    const float p[] = {0, 1, 5, .8f, 9, .9f, 12.6f, .833f, 17.1f, .72f, 25, .65f};
    memcpy(G + pts, p, sizeof p);
    M32(0x008F8FA8) = pts; M32(0x008F8FAC) = 6;
    MF32(0x008933D4) = .5f; MF32(0x008AB698) = 0.71428573f;
    Cpu c = {0};
    c.ecx = 0x00100000; c.esp = 0x00200000;
    for (int i = 2; i < argc; ++i) {   // one tick per slip sample, burnout idle
        MF32(c.esp + 4) = 1.0f / hz; MF32(c.esp + 8) = 0; MF32(c.esp + 12) = (float)atof(argv[i]);
        M32(c.esp + 16) = 3; MF32(c.esp + 20) = 0;
        f_0069EAC0(&c);
    }
    printf("%u %.6f\n", M32(c.ecx), MF32(c.ecx + 8));
    return 0;
}
'''


def burnout_k(exe, hz, setting):
    env = {'PATH': '/usr/bin:/bin'}
    if setting is not None:
        env['NFS_SIMRATE_LAUNCH'] = setting
    out = subprocess.run([str(exe), str(hz), *map(str, SLIPS[hz])], capture_output=True, text=True,
                         env=env, check=True).stdout.split()
    return int(out[0]), float(out[1])


def part1(source):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        (tmp / 'harness.c').write_text(HARNESS)
        exe = tmp / 'burnout'
        subprocess.run(['clang', '-std=c11', '-O1', '-Werror', '-I', str(RT), '-I', str(RT.parent / 'recomp'),
                        str(tmp / 'harness.c'), str(source), '-o', str(exe)], check=True)
        results = {(hz, setting): burnout_k(exe, hz, setting)
                   for hz in SLIPS for setting in ('0', None, '1')}
    ok = True
    for setting, label in (('0', 'off'), (None, 'default'), ('1', 'on')):
        (c60, k60), (c120, k120) = results[60, setting], results[120, setting]
        diff = abs(k120 / k60 - 1)
        verdict = 'pass' if diff <= .01 else 'FAIL'
        print(f'part 1 {label}: k 60 {k60:.4f} (count {c60}) 120 {k120:.4f} '
              f'(count {c120}) {diff:.1%} (limit 1 %) {verdict}')
        if setting != '0':
            ok &= diff <= .01 and results[60, setting] == results[60, '0'] and c120 == results[120, '0'][0]
        else:
            ok &= diff > .01   # the stock sample must show the gap this check exists for
    return ok


def time_to(rows, hz):
    for a, b in zip(rows, rows[1:]):
        if a[1] < TARGET <= b[1]:
            return (a[0] + (TARGET - a[1]) / (b[1] - a[1])) / hz
    raise ValueError(f'{TARGET} m/s not reached by GO+1.2 s')


def part2():
    groups = defaultdict(list)
    with TRACE.open() as data:
        for row in csv.DictReader(data, delimiter='\t'):
            groups[row['arm'], int(row['delay'])].append((int(row['go_ticks']), int(row['speed_mm_s']) / 1000))
    times = defaultdict(list)
    for (arm, _), rows in sorted(groups.items()):
        times[arm].append(time_to(rows, 60 if arm.startswith('60') else 120))
    assert len(times['60']) == 7 and all(len(times[arm]) == 7 for arm in (CONTROL_ARM, *PASS_ARMS))
    base, ok = mean(times['60']), True
    limit = max(LIMIT_REL * base, LIMIT_ABS)
    for arm in (CONTROL_ARM, *PASS_ARMS):
        gap = mean(times[arm]) - base
        passed = abs(gap) <= limit
        print(f'part 2 {arm}: GO->10 m/s {mean(times[arm]):.4f} s vs 60 Hz {base:.4f} s, '
              f'{gap * 1000:+.1f} ms (limit {limit * 1000:.1f}) {"pass" if passed else "FAIL"}')
        ok &= (not passed) if arm == CONTROL_ARM else passed
    return ok


def main():
    if DECOMP.exists():
        lines = DECOMP.read_text(errors='replace').splitlines()
        start = next(i for i, line in enumerate(lines)
                     if 'SuspensionRacer::Burnout::Update @ 0069eac0' in line)
        start = next(i for i in range(start, len(lines)) if lines[i].strip() == 'if (*(int *)this == 0) {')
        text = '\n'.join(lines[start:start + 11]) + '\n'
        assert hashlib.sha256(text.encode()).hexdigest() == FRAGMENT_SHA, 'Burnout::Update start branch changed'
    source = Path(sys.argv[1]) if len(sys.argv) > 1 else RT / 'simrate_launch.c'
    ok = part1(source) & part2()
    print('launch_burnout_test:', 'PASS' if ok else 'FAIL')
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())

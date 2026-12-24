#!/usr/bin/env python3
"""Exercise Most Wanted's pacing.c scheduler hooks with a fake display and guest state.
Broken startup-only sampling: 60 -> 60 Hz. Refreshed: 60 -> 120 Hz.
Fixed display: 60 -> 60 Hz with identical step and fractional remainder.
LAN session at NFS_SIMHZ=120: without lan_session_active 120 -> 120 Hz (fails); with it 120 -> 60 Hz, 120 Hz after.
At 60 Hz a 40 ms loading pass survives race-only lockstep. Capture mode must give it one tick and clear the carry.
"""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

RT = Path(__file__).resolve().parent
CLOCK = r'''
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "host.h"
static int display = 60;
static uint64_t now;
int diag_on, sign_diag_on;
uint8_t *G;
extern int simrate_tire_hz;
void f_0069DA90_orig(Cpu *c) { (void)c; abort(); }
void f_0068E2E0_orig(Cpu *c) { (void)c; abort(); }
void f_0069CEF0_orig(Cpu *c) { (void)c; abort(); }
void f_006B1DD0_orig(Cpu *c) { (void)c; abort(); }
int user32_display_hz(void) { return display; }
uint64_t host_ticks(void) { return now; }
static void f_006484E0_orig(Cpu *c) { MF32(0x200 + 0x20) = MF32(c->esp + 4); }
void f_0065C6D0_orig(Cpu *c) { (void)c; }
uint32_t call_guest(Cpu *c, uint32_t fn, int n, const uint32_t *args) { abort(); }
void portmenu_pass(Cpu *c) { (void)c; }
void diag_warp_pass(Cpu *c) { (void)c; }
void lanserver_selftest_pass(Cpu *c) { (void)c; }
int portmenu_hold(void) { return 0; }
int rt_path_hold(void) { return 0; }
int sign_diag_hold(void) { return 0; }
int traffic_detail_ab_hold(void) { return 0; }
int postfx_ab_hold(void) { return 0; }
int probe_hold(void) { return 0; }
int carpaint_ab_hold(void) { return 0; }
int detail_ab_hold(void) { return 0; }
int envcube_ab_hold(void) { return 0; }
'''
MAIN = r'''
int main(int argc, char **argv) {
    (void)argc;
    int override = !strcmp(argv[1], "override");
    int preset = !strcmp(argv[1], "preset");
    int original = !strcmp(argv[1], "original");
    int fixed = !strcmp(argv[1], "fixed");
    int lan = !strcmp(argv[1], "lan");
    enum { S = 0x200, SIM = 0x300, TASK = 0x400, PHYSICS = 0x500 };
    G = calloc(1, 0x9C0000);
    assert(G);
    Cpu c = {0};
    f_006484E0(&c);
    int start = override ? 90 : preset || lan ? 120 : 60;
    float step = 1.0f / start;
    assert(pacing_sim_hz() == start && MF32(S + 0x20) == step);
    assert(simrate_tire_hz == (start == 60 ? 0 : start));
    M32(SCHEDULER) = S;
    if (!strncmp(argv[1], "lock", 4)) {
        int mode = atoi(argv[1] + 4);
        for (int flow = 4; flow <= 6; ++flow) {
            M32(0x00925E90u) = flow;
            MF32(RealTimeElapsed) = .040f;
            MF32(0x00925964u) = .0001f;
            ++presents;
            f_0065C6D0(&c);
            int active = (flow == 6 && mode) || (flow == 5 && mode == 2);
            printf("lock %d flow %d: %.6f carry %.6f\n", mode, flow, MF32(RealTimeElapsed), MF32(0x00925964u));
            if (MF32(RealTimeElapsed) != (active ? step : .040f) ||
                MF32(0x00925964u) != (active && mode == 2 ? 0.f : .0001f)) return 1;
            f_0065C6D0(&c);
            if (active && MF32(RealTimeElapsed) != 0.f) return 1;
        }
        free(G);
        return 0;
    }
    MF32(S + 0x1C) = .375f;                  // 3/8 of an old tick still owed
    MF32(S + 0x18) = 15.f; M32(S + 0x28) = 900;
    M32(0x009885E0u) = SIM;
    MF32(SIM + 0x18) = step; MF32(SIM + 0x1C) = step * .5f;
    M32(0x009885D0u) = TASK;
    MF32(TASK) = .5f; MF32(TASK + 8) = .25f; M32(TASK + 0x14) = PHYSICS;
    MF32(PHYSICS) = 1.f; MF32(PHYSICS + 8) = -4.f;
    display = fixed ? 60 : 120;
    if (lan) {                                // OnlineManager+0x19 (009B0FB9): a LAN race joined, then left
        G[0x009B0FB9u] = 1;
        now = 250000000ull; f_0065C6D0(&c);
        int in_lan = pacing_sim_hz();
        G[0x009B0FB9u] = 0;
        now = 500000000ull; f_0065C6D0(&c);
        printf("lan: %d -> %d Hz in a LAN session, %d Hz after it\n", start, in_lan, pacing_sim_hz());
        int ok = in_lan == 60 && pacing_sim_hz() == start && MF32(S + 0x20) == 1.0f / start;
        free(G);
        return !ok;
    }
    now = 250000000ull; f_0065C6D0(&c);
    assert(pacing_sim_hz() == start);
    now = 1500000000ull; f_0065C6D0(&c);
    int target = pacing_sim_hz(), changed = target != start;
    printf("%s: %d -> %d Hz, scheduler step %.6f, remainder %.3f\n",
           argv[1], start, target, MF32(S + 0x20), MF32(S + 0x1C));
    if (target != (fixed || override || original || preset ? start : 120)) { free(G); return 1; }
    assert(simrate_tire_hz == (target == 60 ? 0 : target));
    assert(MF32(S + 0x20) == 1.0f / target && MF32(SIM + 0x18) == 1.0f / target);
    assert(MF32(SIM + 0x1C) == .5f / target);
    assert(MF32(S + 0x1C) == (changed ? .75f : .375f));
    assert(MF32(S + 0x18) == 15.f && M32(S + 0x28) == 900);
    assert(MF32(TASK) == (changed ? .25f : .5f) && MF32(TASK + 8) == .25f);
    assert(MF32(PHYSICS) == 1.f && MF32(PHYSICS + 8) == (changed ? -8.f : -4.f));
    free(G);
}
'''


def function(source, name):
    return re.search(rf'^(?:static )?\w+ {name}\([^\n]*\) \{{.*?^\}}', source, re.M | re.S)[0]


def main():
    source_path = Path(sys.argv[1]) if len(sys.argv) > 1 else RT / 'pacing.c'
    pace = source_path.read_text()
    definitions = '\n'.join(re.findall(r'^#define (?:SCHEDULER|Real\w+) [^\n]+', pace, re.M))
    state = pace[pace.index('static int sim_hz;'):pace.index('static uint32_t catching_up;')]
    state += re.search(r'^static uint32_t hud_obj[^\n]+', pace, re.M)[0] + '\n'
    setup = 'int user32_display_hz(void);\n' + pace[pace.index('int pacing_sim_hz(void)'):pace.index('// SimTask::SimTask')]
    hooks = function(pace, 'pace_on') + '\n' + function(pace, 'hold_real_time') + '\n'
    hooks += pace[pace.index('static int lockstep_mode'):pace.index('static int sim_hz;')]
    boundary = '    refresh_sim_rate(s, lock);'
    advance = function(pace, 'f_0065C6D0')
    dynamic = boundary in advance
    refresh = function(pace, 'refresh_sim_rate') if dynamic else ''
    source = CLOCK + '#include "simrate_all.h"\n' + definitions + '\n' + state + hooks + setup + '\n' + refresh + '\n' + advance + MAIN
    env = dict(os.environ)
    for name in ('NFS_FRAMEPACE', 'NFS_SIMHZ', 'NFS_SIMHZ_PRESET', 'NFS_LOCKSTEP', 'NFS_SIMRATE_TIRE'):
        env.pop(name, None)
    with tempfile.TemporaryDirectory() as tmp:
        c = Path(tmp) / 'test.c'
        binary = Path(tmp) / 'test'
        lan_rule = re.search(r'^static int lan_session_active\(void\) \{\n    return ', source, re.M)
        variants = [False, 'raceonly'] + ([True] if dynamic else []) + (['nolan'] if lan_rule else [])
        for broken in variants:
            text = source
            if broken is True:
                text = source.replace(boundary, '')
            elif broken == 'nolan':
                text = source.replace(lan_rule[0], lan_rule[0] + '0 && ')
            elif broken == 'raceonly':
                text = source.replace('lockstep_mode == 2 && flow == 5', '0')
            c.write_text(text)
            subprocess.run(['clang', '-Werror', '-I', RT, '-I', RT.parent / 'recomp', c, RT / 'simrate_tire.c', RT / 'simrate_brake.c', '-o', binary], check=True)
            scenarios = ['moved'] if broken is True else ['lan'] if broken else ['moved', 'fixed', 'preset', 'override', 'original', 'lan']
            if not broken:
                scenarios.extend(['lock0', 'lock1', 'lock2'])
            elif broken == 'raceonly':
                scenarios = ['lock2']
            for mode in scenarios:
                settings = dict(env)
                if mode.startswith('lock'):
                    settings['NFS_LOCKSTEP'] = mode[-1]
                if mode in ('preset', 'override', 'original'):
                    settings['NFS_SIMHZ_PRESET'] = '120'
                if mode == 'override':
                    settings['NFS_SIMHZ'] = '90'
                if mode == 'lan':
                    settings['NFS_SIMHZ'] = '120'
                if mode == 'original':
                    settings['NFS_FRAMEPACE'] = 'game'
                run = subprocess.run([binary, mode], capture_output=True, text=True, env=settings)
                print({True: 'startup-only ', 'nolan': 'no LAN rule ', 'raceonly': 'race only '}.get(broken, '') + run.stdout.strip())
                assert run.returncode == int(bool(broken)), (run.stdout, run.stderr)


if __name__ == '__main__':
    main()

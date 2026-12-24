#!/usr/bin/env python3
"""Carbon rolling-start hand-over at NFS_SIMHZ=120 against 60 Hz (carbon_handover.py on pinned lockstep rows).

Fixture: runtime/fixtures/carbon_handover.tsv, rows 3.3-4.2 s of the lockstep AI fixture (`qr.3.1`, two racers on
the game's AI), extracted with `carbon_handover.py extract`: main60 / main120 from the code before the hand-over
hook, fix60 / fix120 with it. The offset is each racer's path distance at the 60 Hz release + 0.5 s, bar 0.25 m.
(a) Broken control, the code before: main120 against main60 +1.216 m and +1.383 m, FAIL (the scripted path's
    last 120 Hz step still moves and the two steps before the reset coast).
(b) With the hook: fix120 against main60 -0.056 m and -0.050 m, PASS (released 3.5583 s, moving from 3.55 s as at
    60 Hz; the hook's first placement on the car step 0045DA30 left +0.846 / +0.812 m).
(c) 60 Hz: fix60 releases when main60 does and stays within the bar (-0.014 / +0.021 m). The rows cannot be
    byte-identical: the fixture's start height before lockstep tick 0 varies run to run (racer 1 y 606.0427 or
    606.1381 at tick 0, before any NIS step); at 60 Hz the hook calls the original before reading anything.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

RT = Path(__file__).resolve().parent
sys.path.insert(0, str(RT))
from carbon_handover import BAR, from_fixture, offsets

FIXTURE = RT / 'fixtures' / 'carbon_handover.tsv'
SIMRATE = RT.parent / 'recomp/private_runtime/carbon_simrate.c'

RATE_HARNESS = r'''
#include <assert.h>
#include "carbon_simrate.c"

uint8_t *G;
int diag_on;
int carbon_look_holds_sim(void) { return 0; }
int user32_display_hz(void) { return 120; }
void diag_event(const char *fmt, ...) { abort(); }
uint32_t call_guest(Cpu *c, uint32_t addr, int argc, const uint32_t *args) { abort(); }

static void native(Cpu *c) {}
static void score(Cpu *c) { MF32(c->ecx + 0x134u) += MF32(c->ecx + 0x138u); }
static void burnout(Cpu *c) { MF32(c->ecx + 8u) = MF32(c->esp + 12u); }
static void drift(Cpu *c) {
    MF32(c->ecx + 0x20u) = MF32(M32(c->esp + 8u));
    MF32(M32(c->ecx + 0x70u) + 0x20u) += 1.0f;
}

int main(int argc, char **argv) {
    int hz = atoi(argv[1]), cadence = hz == 120, scaling = hz == 144;
    assert(carbon_sim_hz() == hz);
    assert(carbon_simrate_enabled() == (hz != 60));
    /* Player engine/chassis, simple rival chassis and the off-cadence tire path. */
    assert(carbon_cadence_rate() == cadence);
    assert(carbon_tire_rate() == scaling);
    G = calloc(1, 0xAB0000);
    assert(G);
    Cpu c = {.ecx = 0x1000u, .esp = 0x2000u};
    MF32(c.ecx + 0x14u) = 1.0f / 60.0f;
    carbon_simrate_construct(&c, native);
    assert(MF32(c.ecx + 0x14u) == 1.0f / hz);
    MF32(c.esp + 8u) = 0.25f;
    carbon_simrate_task(&c, native);
    assert(MF32(c.esp + 8u) == 15.0f / hz);

    M32(0x00A996E4u) = 30;
    MF32(0x009D6354u) = 10.0f / 9.0f;
    MF32(0x009C2664u) = 1.0f / 4000.0f;
    MF32(0x009E31E0u) = 1.0f / 3600.0f;
    carbon_simrate_real_time();
    assert(fabsf(MF32(0x00A996ECu) - (hz == 60 ? 0.0f : -1.0f / 12000.0f)) < 1e-8f);

    M32(c.ecx + 0x70u) = 0x3000u;
    M32(c.esp + 8u) = 0x4000u;
    MF32(0x4000u) = 1.0f;
    carbon_simrate_drift(&c, drift);
    assert(MF32(c.ecx + 0x20u) == (hz == 60 ? 1.0f : 0.0f));
    c.esp = 0x2000u;
    MF32(c.ecx + 0x138u) = 2.0f;
    carbon_simrate_busted(&c, score);
    assert(MF32(c.ecx + 0x134u) == 2.0f * (60.0f / hz));
    assert(MF32(c.ecx + 0x138u) == 2.0f);
    M32(c.esp) = 0x007634D7u;
    MF32(c.ecx + 0x24u) = 1.0f / hz;
    MF32(c.ecx + 0x28u) = 1.0f / hz;
    carbon_simrate_nis(&c, native);
    assert(MF32(c.ecx + 0x24u) == (1.0f / hz) / (cadence ? 5 : 1));
    MF32(c.esp + 12u) = 1.0f;
    carbon_simrate_burnout(&c, burnout);
    assert((MF32(c.ecx + 8u) > 1.0f) == scaling);
    assert(MF32(c.esp + 12u) == 1.0f);
    free(G);
}
'''


def check_rate_selection():
    if not SIMRATE.is_file():
        return
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / 'rate.c'
        binary = Path(tmp) / 'rate'
        source.write_text(RATE_HARNESS)
        subprocess.run(['clang', '-std=c11', '-Werror', '-Wno-incompatible-pointer-types-discards-qualifiers',
                        '-I', RT, '-I', RT.parent / 'recomp', '-I', SIMRATE.parent,
                        source, '-o', binary], check=True)
        for hz, settings in ((60, {}), (120, {'NFS_SIMHZ': '120'}), (120, {'NFS_SIMHZ_PRESET': '120'}),
                             (144, {'NFS_SIMHZ_PRESET': '120', 'NFS_SIMHZ': '144'})):
            run = subprocess.run([binary, str(hz)], env=settings, capture_output=True, text=True)
            assert run.returncode == 0, (hz, settings, run.stderr)
    print('Carbon/Combined retains native 60 Hz on a 120 Hz display, with cadence and scaling selected by rate')


def main():
    check_rate_selection()
    runs = from_fixture(FIXTURE)
    fail = 0
    before = offsets(runs['main60'], runs['main120'])
    after = offsets(runs['main60'], runs['fix120'])
    for r, _, _, off in before:
        ok = abs(off) > 1.0
        fail |= not ok
        print(f'(a) racer {r}: code before {off:+.3f} m, expected FAIL over {BAR} m: {"ok" if ok else "WRONG"}')
    for r, _, _, off in after:
        ok = abs(off) <= BAR
        fail |= not ok
        print(f'(b) racer {r}: with hook {off:+.3f} m (bar {BAR} m) {"PASS" if ok else "FAIL"}')
    for r, ra, rb, off in offsets(runs['main60'], runs['fix60']):
        ok = ra == rb and abs(off) <= BAR
        fail |= not ok
        print(f'(c) racer {r}: 60 Hz release {ra:.4f} -> {rb:.4f} s, {off:+.3f} m (bar {BAR} m) {"PASS" if ok else "FAIL"}')
    print('carbon_handover_test', 'FAIL' if fail else 'PASS')
    return 1 if fail else 0


if __name__ == '__main__':
    sys.exit(main())

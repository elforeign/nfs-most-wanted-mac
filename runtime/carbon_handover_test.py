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
import sys
from pathlib import Path

RT = Path(__file__).resolve().parent
sys.path.insert(0, str(RT))
from carbon_handover import BAR, from_fixture, offsets

FIXTURE = RT / 'fixtures' / 'carbon_handover.tsv'


def main():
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

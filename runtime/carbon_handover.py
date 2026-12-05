#!/usr/bin/env python3
"""Carbon rolling-start hand-over: path distance of each racer around the release from the scripted start.

Input: events.log of a lockstep AI fixture run (runtime/docs/diagnostics.md, "Carbon AI fixture"), whose
`lockstep racer=R tick=K sim=S pos=X,Y,Z vel=...` lines give every racer's state before each step.
Time is tick / rate (the sim field counts one step more, so it is not comparable across rates). The release
is a racer's first sample at exactly the start speed, 25 m/s. Distance is the path length in the ground plane
from tick 0.

usage: carbon_handover.py extract LABEL EVENTS_LOG >> fixture.tsv   (rows from 3.3 s to 4.2 s)
       carbon_handover.py compare EVENTS_A EVENTS_B                  (offset of B against A, exit 1 over the bar)
"""
import math
import re
import sys

LINE = re.compile(r'lockstep racer=(\d+) tick=(\d+) sim=([\d.]+) pos=([-\d.]+),([-\d.]+),([-\d.]+) '
                  r'vel=([-\d.]+),([-\d.]+),([-\d.]+)')
START_SPEED = 25.0
WINDOW = (3.3, 4.2)
AFTER = 0.5        # seconds after A's release where the offset is read
BAR = 0.25         # metres


def from_log(path):
    """{racer: [(sim, dist, speed)]} from an events.log."""
    rows, last, lines = {}, {}, open(path, errors='replace').read().splitlines()
    ticks = [int(m.group(2)) for m in map(LINE.search, lines) if m and m.group(1) == '0']
    hz = round(len(ticks) / 64) if ticks else 60
    for text in lines:
        m = LINE.search(text)
        if not m:
            continue
        r = int(m.group(1))
        sim, x, z = int(m.group(2)) / hz, float(m.group(4)), float(m.group(6))
        v = [float(m.group(i)) for i in (7, 8, 9)]
        prev = last.get(r)
        dist = rows[r][-1][1] + math.hypot(x - prev[0], z - prev[1]) if prev else 0.0
        last[r] = (x, z)
        rows.setdefault(r, []).append((sim, dist, math.sqrt(sum(c * c for c in v))))
    return rows


def from_fixture(path):
    """{label: {racer: [(sim, dist, speed)]}} from fixture rows `label racer sim dist speed`."""
    runs = {}
    for text in open(path):
        if text.startswith('#') or not text.strip():
            continue
        label, r, sim, dist, speed = text.split('\t')
        runs.setdefault(label, {}).setdefault(int(r), []).append((float(sim), float(dist), float(speed)))
    return runs


def release(rows):
    return next(s for s, _, v in rows if s > 1.0 and abs(v - START_SPEED) < 1e-4)


def dist_at(rows, t):
    for (s0, d0, _), (s1, d1, _) in zip(rows, rows[1:]):
        if s0 <= t <= s1:
            return d0 + (d1 - d0) * (t - s0) / (s1 - s0)
    raise ValueError(f'no sample around {t:.4f} s')


def offsets(a, b):
    """[(racer, release A, release B, offset m)] of run B against run A at A's release + AFTER."""
    out = []
    for r in sorted(a):
        t = release(a[r]) + AFTER
        out.append((r, release(a[r]), release(b[r]), dist_at(b[r], t) - dist_at(a[r], t)))
    return out


def report(a, b, name):
    fail = 0
    for r, ra, rb, off in offsets(a, b):
        ok = abs(off) <= BAR
        fail |= not ok
        print(f'{name} racer {r}: release {ra:.4f} -> {rb:.4f} s, offset at +{AFTER} s {off:+.3f} m '
              f'(bar {BAR} m) {"PASS" if ok else "FAIL"}')
    return fail


def main(argv):
    if len(argv) == 4 and argv[1] == 'extract':
        for r, rows in sorted(from_log(argv[3]).items()):
            for sim, dist, speed in rows:
                if WINDOW[0] <= sim <= WINDOW[1]:
                    print(f'{argv[2]}\t{r}\t{sim:.6f}\t{dist:.4f}\t{speed:.4f}')
        return 0
    if len(argv) == 4 and argv[1] == 'compare':
        return report(from_log(argv[2]), from_log(argv[3]), 'B vs A')
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))

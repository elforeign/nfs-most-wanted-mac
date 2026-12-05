#!/usr/bin/env python3
"""Replay bars for BOOT_DIAG_TICKBURST (one pass of n steps, MW lockstep) from BOOT_DIAG_HANDLING traces.

usage: tickburst_check.py A0 ARM ASKED   A0 = no-burst diagnostic dir (handling.tsv + timeline.log), ARM = the
burst run's dir (or FIXTURE.tsv:RUN for both), ASKED = steps the burst asked for.
       tickburst_check.py pin OUT.tsv RUN=DIR ...   write the rows from 0.5 s before GO to GO+6.5 s (fixture).
Rows hold the state before a pass's first step; a pass that runs k steps shows as a tick jump of k.
Bar 1 (burst inside the cap): at GO+5 s ARM's position equals A0's at the same wall step, 0.00 m (< 5 mm), no step
lost. Steps lost = asked - 1 - the steps the game gained on the frame count (a burst of n steps in one frame gains
n-1); the same step index alone cannot show a lost step under constant input, so the wall step is the bar.
Bar 2 (burst over the cap): steps lost = asked - steps run = asked - cap (9 at 60 Hz, 18 at 120), and the position at
the same step index equals A0's (A0 shifted by the lost steps).
Pause (F10 held 300 ticks): hold_steps = tick jump across the hold, 1 = none during the hold, at most one in the
first pass after; position at the same step index equals the run without the hold.
Live recipe (runs the game, 75 s each, never in the offline suite): runtime/docs/perf.md, BOOT_DIAG_TICKBURST.
"""
import csv
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from simrate_parity import GO

POS_BAR_M = 0.005
COLUMNS = ("frame", "tick", "sim_s", "x_m", "z_m")


def load(spec):
    """(rows [{tick, sim_s, x_m, z_m}], GO tick) of a diagnostic dir or FIXTURE.tsv:RUN."""
    path, _, run = spec.partition(".tsv:")
    if run:
        with open(path + ".tsv") as file:
            rows = [r for r in csv.DictReader(file, delimiter="\t") if r["run"] == run]
        go = int(rows[0]["go_tick"])
    else:
        with (Path(spec) / "timeline.log").open() as file:
            gosim = next(float(m[1]) for line in file if (m := GO.match(line)))
        with (Path(spec) / "handling.tsv").open() as file:
            rows = list(csv.DictReader(file, delimiter="\t"))
        go = next(int(r["tick"]) for r in rows if float(r["sim_s"]) > gosim - .002)
    return [{k: float(r[k]) for k in COLUMNS} for r in rows], go


def pin(out, runs):
    with open(out, "w") as file:
        file.write("run\tgo_tick\t" + "\t".join(COLUMNS) + "\n")
        for name, spec in runs:
            rows, go = load(spec)
            hz = hz_of(rows)
            for r in rows:
                if go - hz // 2 <= r["tick"] <= go + 13 * hz // 2:
                    file.write("%s\t%d\t%d\t%d\t%.7g\t%.6f\t%.6f\n" % (
                        name, go, r["frame"], r["tick"], r["sim_s"], r["x_m"], r["z_m"]))


HOLD_MIN_FRAMES = 250


def hold_steps(rows):
    """Tick jump across the longest run of frames without a sample (the F10 hold)."""
    a, b = max(zip(rows, rows[1:]), key=lambda p: p[1]["frame"] - p[0]["frame"])
    return int(b["tick"] - a["tick"]), int(b["frame"] - a["frame"])


def steps_run(rows):
    """Most steps one pass ran: the largest tick jump between consecutive rows."""
    return max(int(b["tick"] - a["tick"]) for a, b in zip(rows, rows[1:]))


def hz_of(rows):
    return round(1 / (rows[1]["sim_s"] - rows[0]["sim_s"]))


def at_tick(rows, tick):
    return next(r for r in rows if int(r["tick"]) == tick)


def dist(a, b):
    return math.hypot(a["x_m"] - b["x_m"], a["z_m"] - b["z_m"])


def lead(rows, go, hz):
    """Steps the game gained on the frame count between GO+1 s and GO+5 s: a burst pass of n steps in one frame gives n-1."""
    a, b = at_tick(rows, go + hz), at_tick(rows, go + 5 * hz)
    return int((b["tick"] - b["frame"]) - (a["tick"] - a["frame"]))


def compare(base, arm, asked):
    """Steps lost (asked - 1 - lead, by the frame count), position diffs (m) at GO+5 s at the same wall step (wall_m: A0
    at the arm's step index plus the steps lost) and at the same step index (tick_m), and the steps the burst pass ran."""
    brows, go = base
    arows, ago = arm
    hz = hz_of(brows)
    if go != ago or lead(brows, go, hz):
        raise ValueError("GO tick differs (%d vs %d) or the no-burst trace gains steps" % (go, ago))
    tick = go + 5 * hz
    a, b = at_tick(arows, tick), at_tick(brows, tick)
    lost = asked - 1 - lead(arows, go, hz)
    return {"hz": hz, "wall_m": dist(a, at_tick(brows, tick + lost)), "tick_m": dist(a, b),
            "steps_run": steps_run(arows), "lost": lost, "cap": 6 * hz // 60}


def main():
    if sys.argv[1] == "pin":
        pin(sys.argv[2], [a.split("=", 1) for a in sys.argv[3:]])
        return 0
    base, arm, asked = load(sys.argv[1]), load(sys.argv[2]), int(sys.argv[3])
    r = compare(base, arm, asked)
    over = asked > r["cap"]
    ok = r["lost"] == (asked - r["cap"] if over else 0) and (r["tick_m"] if over else r["wall_m"]) < POS_BAR_M
    print("%d Hz asked %d cap %d: ran %d lost %d, position diff same wall step %.4f m, same step index %.4f m: %s" % (
        r["hz"], asked, r["cap"], r["steps_run"], r["lost"], r["wall_m"], r["tick_m"], "PASS" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

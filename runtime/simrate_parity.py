#!/usr/bin/env python3
"""Compare one MW handling manoeuvre recorded at 60 and at 120 Hz (BOOT_DIAG_HANDLING traces).

usage: simrate_parity.py A B launch|brake|pulse
A and B are diagnostic directories (handling.tsv + timeline.log) or FIXTURE.tsv:RUN. Time counts
whole steps from native GO (Game_NotifyCountdownDone), values between samples are interpolated
linearly. Bars: launch A1 time to 10/20/27.8 m/s max(1 %, 8.3 ms), A2 path at GO+5 s 1 %; the 20 and
27.8 m/s rows compare only traces of one class (1-2 shift "early" below 16 m/s or "late", and re-grip "shock"
when a rear wheel slips below 0 within shift+0.1..0.4 s, else "clean"; both are tick-phase draws): other pairs
print info, 10 m/s always keeps its bar, traces without gear and wheel columns are class unknown;
brake B1 from the 27.8 m/s crossing: distance to 0.5 m/s 0.5 m, time to 3.0 m/s max(1 %, 8.3 ms) (to
0.5 m/s information only: the game shifts to reverse below 2.5 m/s, and where that test falls between
steps alone moves the 60 Hz time by up to 20.5 ms), brake force after the first sample under 2.5 m/s
33.3 ms +-8.3 ms in each trace (stock 60 Hz 33.3 PASS, stock 120 Hz 16.7 FAIL: two steps at any rate);
pulse C1 (half lock held 1.000 s) peak yaw rate and lateral offset at release 3 %, read only to
release+0.5 s. Prints one row per metric, exit 1 on any FAIL. Recipe: docs/diagnostics.md.
"""
import csv
import math
import re
import sys
from pathlib import Path

GO = re.compile(r"^f\d+ tick \d+ sim (\S+) .*  call (?:Game_NotifyCountdownDone\S*|0060E160) from ")
COLUMNS = ("sim_s", "speed_ms", "x_m", "z_m", "vx_ms", "vz_ms", "yaw_rad_s", "steer", "brake", "throttle")
STEP_FLOOR = 1 / 120          # one 120 Hz step: the finest difference either rate can resolve
BRAKE_FROM, BRAKE_TO, STOPPED, PULSE_S = 27.8, 3.0, 0.5, 1.0
EARLY_BELOW, SHOCK_WINDOW = 16.0, (.1, .4)   # 1-2 shift speed split; re-grip window after the shift (s)
CLASSED = (1, 2)              # launch rows (20, 27.8 m/s) that need both traces in one class
EXTRA = ("gear_id", "w2_slip_ms", "w3_slip_ms")
REVERSE_BELOW, BRAKE_TAIL = 2.5, 1 / 30   # InputPlayer::DoAutoReverse 0069CEF0 (008AACEC); 60 Hz: two steps


def load(spec, extra=False):
    """Samples [(step from GO, {column: float})], consecutive, and the step rate."""
    path, _, run = spec.partition(".tsv:")
    if run:
        with open(path + ".tsv") as file:
            rows = [row for row in csv.DictReader(file, delimiter="\t") if row["run"] == run]
        if not rows:
            raise ValueError(f"run {run} missing from {path}.tsv")
        steps = [int(row["step"]) for row in rows]
    else:
        path = Path(spec)
        with (path / "timeline.log").open() as file:
            go = next((float(m[1]) for line in file if (m := GO.match(line))), None)
        if go is None:
            raise ValueError(f"{spec}: native GO missing")
        with (path / "handling.tsv").open() as file:
            rows = list(csv.DictReader(file, delimiter="\t"))
        # a row holds the state before its tick runs: GO's state is the row at GO's simulation time
        first = next(i for i, row in enumerate(rows) if float(row["sim_s"]) > go - .002)
        rows = rows[first:]
        steps = [int(row["tick"]) - int(rows[0]["tick"]) for row in rows]
    if steps[0] != 0 or steps != list(range(len(steps))):
        raise ValueError(f"{spec}: samples are not consecutive steps from GO")
    keys = COLUMNS + (EXTRA if extra and all(rows[0].get(key) for key in EXTRA) else ())
    samples = [{key: float(row[key]) for key in keys} for row in rows]
    hz = round((len(samples) - 1) / (samples[-1]["sim_s"] - samples[0]["sim_s"]))
    if hz not in (60, 120):
        raise ValueError(f"{spec}: step rate {hz} Hz")
    return samples, hz


def at(samples, i, key):
    """Value at fractional sample index i."""
    lo = min(int(i), len(samples) - 2)
    return samples[lo][key] + (i - lo) * (samples[lo + 1][key] - samples[lo][key])


def crossing(samples, key, level, start=0, rising=True):
    """Fractional index where key first crosses level from start on."""
    for i in range(max(start, 1), len(samples)):
        a, b = samples[i - 1][key], samples[i][key]
        if (a < level <= b) if rising else (a > level >= b):
            return i - 1 + (level - a) / (b - a)
    return None


def path(samples, i0, i1):
    """Horizontal path length between fractional indices."""
    points = [(at(samples, i0, "x_m"), at(samples, i0, "z_m"))]
    points += [(s["x_m"], s["z_m"]) for s in samples[math.floor(i0) + 1:math.ceil(i1)]]
    points.append((at(samples, i1, "x_m"), at(samples, i1, "z_m")))
    return sum(math.dist(a, b) for a, b in zip(points, points[1:]))


def launch_class(samples):
    """(shift mode, re-grip shock) of a launch: early/late/none by speed at the first gear change after GO,
    shock/clean by a negative rear slip in the window after it; unknown without the gear and slip columns."""
    if "gear_id" not in samples[0]:
        return "unknown", "unknown"
    shift = next((s for s in samples if s["gear_id"] != samples[0]["gear_id"]), None)
    if shift is None:
        return "none", "clean"
    lo, hi = (shift["sim_s"] + w for w in SHOCK_WINDOW)
    shock = any(min(s["w2_slip_ms"], s["w3_slip_ms"]) < 0 for s in samples if lo <= s["sim_s"] <= hi)
    return "early" if shift["speed_ms"] < EARLY_BELOW else "late", "shock" if shock else "clean"


def launch(samples, hz):
    out = []
    for speed in (10, 20, BRAKE_FROM):
        i = crossing(samples, "speed_ms", speed)
        out.append((f"A1 time GO to {speed:g} m/s (s)", i and i / hz, "time"))
    out.append(("A2 path GO to GO+5 s (m)", path(samples, 0, 5 * hz) if len(samples) > 5 * hz else None, ("rel", .01)))
    return out


def brake_tail(samples, hz, onset):
    """Seconds of brake force after the first sample under REVERSE_BELOW: steps whose deceleration stays
    above half the mean of the 5 steps before that sample."""
    first = next((i for i in range(onset + 5, len(samples)) if samples[i]["speed_ms"] < REVERSE_BELOW), None)
    if first is None:
        return None
    accel = lambda i: (samples[i + 1]["speed_ms"] - samples[i]["speed_ms"]) * hz
    braking = sum(accel(i) for i in range(first - 5, first)) / 5
    end = next((i for i in range(first, len(samples) - 1) if accel(i) > .5 * braking), None)
    return end and (end - first) / hz


def brake(samples, hz):
    # the game holds the brake through the countdown: the manoeuvre's brake follows the throttle
    gas = next((i for i, s in enumerate(samples) if s["throttle"] >= .99 and s["brake"] < .01), len(samples))
    onset = next((i for i, s in enumerate(samples[gas:], gas) if s["brake"] > .5), None)
    start = onset is not None and crossing(samples, "speed_ms", BRAKE_FROM, onset, rising=False)
    slow = start and crossing(samples, "speed_ms", BRAKE_TO, math.ceil(start), rising=False)
    stop = start and crossing(samples, "speed_ms", STOPPED, math.ceil(start), rising=False)
    return [("B1 brake onset after GO (s)", onset and onset / hz, None),
            ("B1 speed at brake onset (m/s)", onset and samples[onset]["speed_ms"], None),
            (f"B1 stop distance {BRAKE_FROM:g}-{STOPPED:g} m/s (m)", stop and path(samples, start, stop), ("abs", .5)),
            (f"B1 brake time {BRAKE_FROM:g}-{BRAKE_TO:g} m/s (s)", slow and (slow - start) / hz, "time"),
            (f"B1 stop time {BRAKE_FROM:g}-{STOPPED:g} m/s (s)", stop and (stop - start) / hz, None),
            (f"B1 brake force after {REVERSE_BELOW:g} m/s (s)", onset is not None and brake_tail(samples, hz, onset),
             ("target", BRAKE_TAIL, STEP_FLOOR))]


def pulse(samples, hz):
    onset = next((i for i, s in enumerate(samples) if abs(s["steer"]) > .001), None)
    if onset is None or onset + (PULSE_S + .5) * hz >= len(samples):
        return [("C1 pulse onset", None, None)]
    release, end = onset + PULSE_S * hz, onset + round((PULSE_S + .5) * hz)
    first = samples[onset]
    heading = math.hypot(first["vx_ms"], first["vz_ms"])
    dx, dz = at(samples, release, "x_m") - first["x_m"], at(samples, release, "z_m") - first["z_m"]
    lateral = (first["vx_ms"] * dz - first["vz_ms"] * dx) / heading
    peak = max((s["yaw_rad_s"] for s in samples[onset:end + 1]), key=abs)
    return [("C1 pulse onset after GO (s)", onset / hz, None),
            ("C1 speed at pulse onset (m/s)", first["speed_ms"], None),
            ("C1 peak yaw rate to release+0.5 s (rad/s)", peak, ("rel", .03)),
            ("C1 lateral offset at release (m)", lateral, ("rel", .03))]


MANOEUVRES = {"launch": launch, "brake": brake, "pulse": pulse}


def compare(a, b, manoeuvre):
    """Rows (metric, value A, value B, difference, bar, verdict); bar None is information only."""
    rows = []
    ca, cb = (launch_class(t[0]) for t in (a, b)) if manoeuvre == "launch" else (None, None)
    for n, ((name, va, bar), (_, vb, _)) in enumerate(zip(MANOEUVRES[manoeuvre](*a), MANOEUVRES[manoeuvre](*b))):
        if n in CLASSED and manoeuvre == "launch" and ca != cb:
            fmt = lambda c: "/".join(c)
            diff = None if va is None or vb is None else vb - va
            rows.append((f"{name} [class differs (A {fmt(ca)}, B {fmt(cb)})]", va, vb, diff, None, "info"))
            continue
        if va is None or vb is None or va is False or vb is False:
            rows.append((name, va, vb, None, None, "FAIL" if bar is not None else "n/a"))
            continue
        diff = vb - va
        if bar is not None and bar[0] == "target":   # each trace against the target, not B against A
            limit = bar[2]
            ok = all(abs(v - bar[1]) <= limit + 1e-12 for v in (va, vb))
            rows.append((name, va, vb, diff, limit, "PASS" if ok else "FAIL"))
            continue
        limit = None if bar is None else max(.01 * abs(va), STEP_FLOOR) if bar == "time" else \
            bar[1] * abs(va) if bar[0] == "rel" else bar[1]
        verdict = "info" if limit is None else "PASS" if abs(diff) <= limit + 1e-12 else "FAIL"
        rows.append((name, va, vb, diff, limit, verdict))
    return rows


def main(argv):
    if len(argv) != 4 or argv[3] not in MANOEUVRES:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    launching = argv[3] == "launch"
    a, b = load(argv[1], launching), load(argv[2], launching)
    rows = compare(a, b, argv[3])
    if launching:
        print("class A", *launch_class(a[0]), "| class B", *launch_class(b[0]))
    print(f"metric\t{a[1]} Hz\t{b[1]} Hz\tdifference\tbar\tverdict")
    for name, va, vb, diff, limit, verdict in rows:
        fmt = lambda v: "-" if v is None or v is False else f"{v:.4f}"
        pct = f" ({100 * diff / va:+.2f} %)" if diff is not None and va else ""
        print(f"{name}\t{fmt(va)}\t{fmt(vb)}\t{fmt(diff)}{pct}\t{fmt(limit)}\t{verdict}")
    return 1 if any(row[5] == "FAIL" for row in rows) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

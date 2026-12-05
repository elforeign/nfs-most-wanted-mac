#!/usr/bin/env python3
"""60 vs 120 Hz handling matrix (simrate_parity.py) on pinned MW M3 GTR traces, race 15.1.1, lockstep.

(a) Same-rate 60 Hz repeats differ by exactly 0 in every row (launch, brake, pulse).
(b) Countdown-burnout launch, delay 0, 120 Hz with the tire fix: 0-10 m/s +35.4 ms (FAIL, bar 9.5 ms),
    path at GO+5 s -0.46 % (PASS). Control: the 120 Hz trace swapped for the 60 Hz one gives +0.0 ms,
    PASS, and this test exits 1.
(c) Throttle at GO+0.10 s: verdicts of the A1/A2, B1 (brake at GO+5.1 s) and C1 (half lock 1.000 s
    at 28 m/s) rows as pinned below; a changed verdict is a handling change at one of the rates.
(d) B1 brake force after the reverse shift below 2.5 m/s, each trace against 33.3 ms +-8.3: stock 60 Hz
    33.3 ms PASS, stock 120 Hz 16.7 ms FAIL (the game brakes two steps after the shift at any rate).
(e) Launch class (synthetic 60 Hz traces: 0-10 m/s at 5 m/s2, then 6 or 5 m/s2; one case 4.5 m/s2 first): the 20 and 27.8 m/s rows keep
    their bar for two traces of one class (FAIL), print info when the shift mode (early below 16 m/s at the
    1-2 shift) or the re-grip shock differs; 0-10 m/s FAILs over its bar in any class. On the code before
    classes the the three different-class cases gave FAIL on those rows, so they fail on the old code.
usage: simrate_parity_test.py [FIXTURE]   (exit 3 without the fixture)
"""
import sys
from pathlib import Path

RT = Path(__file__).resolve().parent
sys.path.insert(0, str(RT))
from simrate_parity import compare, launch_class, load

REPEATS = (("brake60a", "brake60b", "launch"), ("brake60a", "brake60b", "brake"),
           ("pulse60a", "pulse60b", "pulse"))
VERDICTS = {
    ("brake60a", "brake120", "launch"): ["FAIL", "FAIL", "FAIL", "PASS"],
    ("brake60a", "brake120", "brake"): ["info", "info", "PASS", "PASS", "info", "FAIL"],
    ("pulse60a", "pulse120", "pulse"): ["info", "info", "PASS", "PASS"],
}


def synthetic(accel, shift, shock, first=5.0):
    """60 Hz launch trace: `first` m/s2 to 10 m/s, then `accel`; gear 1 to 2 at `shift` m/s; with `shock`, a rear
    wheel slips below 0 for 0.2 s starting 0.2 s after the shift."""
    out, speed, x, tshift = [], 0.0, 0.0, None
    for i in range(361):
        t = i / 60
        gear = 2 if speed >= shift else 1
        tshift = t if gear == 2 and tshift is None else tshift
        hit = shock and tshift is not None and tshift + .2 <= t <= tshift + .4
        out.append({"sim_s": t, "speed_ms": speed, "x_m": x, "z_m": 0.0, "gear_id": float(gear),
                    "w2_slip_ms": -1.0 if hit else 1.0, "w3_slip_ms": 1.0})
        speed += (first if speed < 10 else accel) / 60
        x += speed / 60
    return out, 60


CLASS_CASES = (   # name, A, B, verdicts of the 10, 20 and 27.8 m/s rows
    ("same class", synthetic(6, 13.6, False), synthetic(5, 13.6, False), ["PASS", "FAIL", "FAIL"]),
    ("shock differs", synthetic(6, 13.6, False), synthetic(5, 13.6, True), ["PASS", "info", "info"]),
    ("mode differs", synthetic(6, 13.6, False), synthetic(5, 21.7, False), ["PASS", "info", "info"]),
    ("0-10 over bar, same class", synthetic(6, 13.6, False), synthetic(6, 13.6, False, first=4.5), ["FAIL", "FAIL", "FAIL"]),
    ("0-10 over bar, class differs", synthetic(6, 13.6, False), synthetic(6, 21.7, False, first=4.5), ["FAIL", "info", "info"]),
)


def main(argv):
    fixture = Path(argv[1]) if len(argv) > 1 else RT / "fixtures/simrate_parity.tsv"
    if not fixture.exists():
        print(f"simrate_parity_test: SKIP ({fixture.name} missing)")
        return 3
    run = lambda a, b, m: compare(load(f"{fixture}:{a}"), load(f"{fixture}:{b}"), m)
    bad = []
    for a, b, m in REPEATS:
        bad += [f"repeat {a}/{b}: {row[0]} differs by {row[3]}" for row in run(a, b, m) if row[3] != 0]
    a1, *_, a2 = run("launch60", "launch120", "launch")
    print(f"burnout launch: 0-10 m/s {1000 * a1[3]:+.1f} ms {a1[5]}, GO+5 s path {a2[3]:+.3f} m {a2[5]}")
    if not (abs(a1[3] - .0354) <= .002 and a1[5] == "FAIL" and a2[5] == "PASS"):
        bad.append("burnout launch: expected 0-10 m/s +35.4 ms +-2 FAIL and GO+5 s path PASS")
    for name, ms, want in (("brake60a", 33.3, "PASS"), ("brake120", 16.7, "FAIL")):
        tail = run(name, name, "brake")[-1]
        got = 1000 * tail[1] if tail[1] else float("nan")
        print(f"{name}: brake force after 2.5 m/s {got:.1f} ms {tail[5]}")
        if not (abs(got - ms) < .1 and tail[5] == want):
            bad.append(f"{name}: brake force after 2.5 m/s expected {ms} ms {want}")
    for name, a, b, want in CLASS_CASES:
        got = [row[5] for row in compare(a, b, "launch")[:3]]
        print(f"launch class {name}: {launch_class(a[0])} vs {launch_class(b[0])}: {got}")
        if got != want:
            bad.append(f"launch class {name}: verdicts {got}, expected {want}")
    for key, want in VERDICTS.items():
        got = [row[5] for row in run(*key)]
        if got != want:
            bad.append(f"{' vs '.join(key)}: verdicts {got}, pinned {want}")
    for line in bad:
        print("FAIL", line)
    print("simrate_parity_test:", "FAIL" if bad else "PASS")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

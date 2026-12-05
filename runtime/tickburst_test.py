#!/usr/bin/env python3
"""BOOT_DIAG_TICKBURST replay bars (tickburst_check.py) on pinned MW M3 GTR traces, race 15.1.1, lockstep, full
throttle from GO+0.10 s; each burst lands at race sim 12 s (GO+2.3 s). Fixture: fixtures/tickburst.tsv.

(a) A0 repeat at 60 Hz differs by 0.0000 m (fixture qualified).
(b) Bar 1, burst inside the cap: 60 Hz 4 steps, 120 Hz 7 steps: lost 0, position diff 0.0000 m at GO+5 s, same wall step.
(c) Bar 2, burst over the cap: 15 asked at 60 Hz (cap 6) loses 9, 30 at 120 Hz (cap 12) loses 18, exactly; same step
    index position diff 0.0000 m.
(d) Control: 120 Hz 7 steps with the cap scaling removed (cap 6): 6 run, 1 lost, 0.405 m behind at the same wall step:
    FAIL on the bar, and this test exits 1 if it were to pass.
(e) Bar 3 (a steering pulse stamped inside the burst; 4 steps at 60 Hz, 7 at 120): with NFS_SIMCLOCK=1 the position diff
    vs the no-burst run at GO+5 s is 0.0000 m at 60 and 120 Hz. Control, switch Off: 0.870 m at 60 Hz, 1.405 m at 120
    Hz, which fails the bar (this test exits 1 if it were to pass).
(g) NFS_SIMCLOCK=1 without a burst equals Off exactly (every pinned row, 60 and 120 Hz pulse), and bars (b)/(c) hold
    with the switch On (runs on_*).
(f) Pause (F10 held about 300 ticks): no steps during the hold and one in the first pass after (tick jump 1 over 306
    frames), position at the same step index equals the run without the hold, 0.0000 m. Control: hold ignored (the
    race keeps running through the menu): no frame gap of 250, FAIL.
Runs on_* / off_* are the same recipe with NFS_SIMCLOCK=1 / Off.
usage: tickburst_test.py [FIXTURE]   (exit 3 without the fixture)
"""
import sys
from pathlib import Path

RT = Path(__file__).resolve().parent
sys.path.insert(0, str(RT))
import tickburst_check as tb

FIXTURE = Path(sys.argv[1]) if len(sys.argv) > 1 else RT / "fixtures" / "tickburst.tsv"
if not FIXTURE.exists():
    print("SKIP: fixture missing")
    sys.exit(3)
stem = str(FIXTURE)[:-4]


def run(name):
    return tb.load(stem + ".tsv:" + name)


def verdict(r, asked):
    over = asked > r["cap"]
    return r["lost"] == (asked - r["cap"] if over else 0) and (r["tick_m"] if over else r["wall_m"]) < tb.POS_BAR_M


def pause_ok(rows, base):
    ticks, frames = tb.hold_steps(rows[0])
    at = base[1] + 6 * 60
    return ticks <= 1 and frames >= tb.HOLD_MIN_FRAMES and tb.dist(tb.at_tick(rows[0], at), tb.at_tick(base[0], at)) < tb.POS_BAR_M


failures = []


def check(name, ok):
    print(("PASS " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


a60, a120 = run("a0_60"), run("a0_120")
rep = tb.dist(tb.at_tick(a60[0], a60[1] + 300), tb.at_tick(run("a0_60b")[0], a60[1] + 300))
check("(a) A0 repeat 60 Hz diff %.4f m" % rep, rep == 0)
for base, arm, asked, lost in ((a60, "a1_60", 4, 0), (a120, "a1_120", 7, 0), (a60, "a2_60", 15, 9), (a120, "a2_120", 30, 18)):
    r = tb.compare(base, run(arm), asked)
    print("  %s: ran %d lost %d wall %.4f tick %.4f" % (arm, r["steps_run"], r["lost"], r["wall_m"], r["tick_m"]))
    check("(b/c) %s lost exactly %d, bar met" % (arm, lost), r["lost"] == lost and verdict(r, asked))
r = tb.compare(a120, run("cap_off_120"), 7)
print("  control: ran %d lost %d wall %.4f m" % (r["steps_run"], r["lost"], r["wall_m"]))
check("(d) control (cap scaling removed) fails bar 1 with 1 step lost", not verdict(r, 7) and r["lost"] == 1 and 0.40 < r["wall_m"] < 0.41)
for arm, asked in (("60", 4), ("120", 7)):
    r = tb.compare(run("on_p0_" + arm), run("on_p1_" + arm), asked)
    print("  bar 3 %s Hz, switch On: %.4f m" % (arm, r["tick_m"]))
    check("(e) pulse in burst, NFS_SIMCLOCK=1, %s Hz: diff < %.3f m, none lost" % (arm, tb.POS_BAR_M), r["lost"] == 0 and r["tick_m"] < tb.POS_BAR_M)
for arm, asked, lo, hi in (("60", 4, .86, .88), ("120", 7, 1.40, 1.41)):
    r = tb.compare(run("p0_" + arm), run("p1_" + arm), asked)
    print("  control p1_%s, switch Off: %.4f m" % (arm, r["tick_m"]))
    check("(e) control: switch Off fails bar 3 at %s Hz, pinned" % arm, r["tick_m"] >= tb.POS_BAR_M and lo < r["tick_m"] < hi)
for on, off in (("on_p0_60", "off_p0_60"), ("on_p0_120", "off_p0_120")):
    ron, roff = run(on)[0], run(off)[0]
    check("(g) %s equals %s on every row" % (on, off), ron == roff)
for base, arm, asked, lost in ((run("on_a0_60"), "on_a1_60", 4, 0), (run("on_a0_120"), "on_a1_120", 7, 0), (run("on_a0_60"), "on_a2_60", 15, 9), (run("on_a0_120"), "on_a2_120", 30, 18)):
    r = tb.compare(base, run(arm), asked)
    print("  %s: ran %d lost %d wall %.4f tick %.4f" % (arm, r["steps_run"], r["lost"], r["wall_m"], r["tick_m"]))
    check("(g) %s, switch On: lost exactly %d, bar met" % (arm, lost), r["lost"] == lost and verdict(r, asked))
base, hold = run("nohold_60"), run("hold_60")
print("  hold: tick jump, frames", tb.hold_steps(hold[0]))
check("(f) pause: no steps in hold, first pass <= 1, trace equals no-hold", pause_ok(hold, base))
check("(f) control: hold ignored fails the pause bar", not pause_ok(run("hold_ignored_60"), base))
sys.exit(1 if failures else 0)

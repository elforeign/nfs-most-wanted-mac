#!/usr/bin/env python3
"""Check GO anchoring, missed-tick rejection, contact filtering and paired intervals."""
import csv
import math
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from handling_ensemble import ARMS, mean_ci, measure, table


def write_trace(path, omit_tick=None, steer_tick=None, bad_pose_tick=None):
    columns = ("frame", "tick", "sim_s", "x_m", "z_m", "speed_ms", "gear_id", "throttle", "steer",
               "rpm", "yaw_rad_s", "w2_load", "w3_load", "w0_unloaded", "w1_unloaded", "w2_unloaded", "w3_unloaded")
    recorder = Path(__file__).with_name("diag_handling.h").read_text()
    assert all(column in recorder for column in columns)
    go, hz = 120, 60
    with (path / "handling.tsv").open("w") as file, (path / "frames.log").open("w") as frames:
        writer = csv.writer(file, delimiter="\t")
        writer.writerow(columns)
        for tick in range(go - 5, go + 10 * hz + 1):
            if tick == omit_tick:
                continue
            elapsed = (tick - go) / hz
            gear = 2 if elapsed < 1 else 3
            x = "nan" if tick == bad_pose_tick else max(0, elapsed) * 20
            writer.writerow((tick, tick, tick / hz, x, 0,
                             max(0, elapsed) * 10, gear, int(tick >= go - 3),
                             int(tick == steer_tick), 8400, -.02,
                             0 if tick == go + hz - 1 else 2000,
                             0 if tick == go + hz - 1 else 2000, 0, 0, int(gear == 3), 0))
            frames.write(f"frame {tick} draws 1 t {1000 + tick / hz}\n")
    (path / "timeline.log").write_text(
        "f119 tick 119 sim 1.9833 race 1.98 t 1001.98 rt 0 wt 0 flow 6  call Countdown::Start\n"
        "f120 tick 120 sim 2.0000 race 2.00 t 1002.00 rt 0 wt 0 flow 6  call Game_NotifyCountdownDone__Fv from Lua\n")
    (path / "rumble.tsv").write_text(
        "# 1001990.0 collision type 2 other none dv 9.00\n"
        "# 1004000.0 collision type 3 other none dv 8.00\n"
        "# 1005000.0 collision type 2 other none dv 0.99\n"
        "# 1012000.0 collision type 2 other none dv 4.00\n")


def check_large_ensemble(count, critical):
    runs = {delay: ((2.5, 1.5, 130, 400, 8400 + delay), False)
            for delay in range(count)}
    samples = {arm: runs for arm in ARMS}
    for clean in (False, True):
        rows = list(table(samples, clean))
        assert f"| Runs | {count} | {count} | {count} | {count} pairs | |" in rows
        assert any(row.startswith("| Launch RPM |") and row.endswith("| Yes |") for row in rows)
    _, interval = mean_ci([1, 3] + [2] * (count - 2))
    half = critical * math.sqrt(2 / (count * (count - 1)))
    assert all(math.isclose(actual, expected)
               for actual, expected in zip(interval, (2 - half, 2 + half)))


def main():
    with tempfile.TemporaryDirectory() as scratch:
        path = Path(scratch)
        write_trace(path)
        metrics, wall, hold, yaw, unloaded, rear_zero = measure(path, 60)
        assert abs(metrics[0] - 100 / 36) < 1e-12
        assert metrics[1:] == (1, 100, 200, 8400)
        assert not wall and hold == 3 and abs(yaw + .02) < 1e-12 and unloaded == 1 and rear_zero == 1
        with (path / "rumble.tsv").open("a") as file:
            file.write("# 1011999.0 collision type 2 other none dv 1.00\n")
        assert measure(path, 60)[1]
        for mutation, reason in (({"omit_tick": 150}, "missing scheduler"),
                                 ({"steer_tick": 320}, "straight full"),
                                 ({"bad_pose_tick": 500}, "non-finite")):
            write_trace(path, **mutation)
            try:
                measure(path, 60)
            except ValueError as error:
                assert reason in str(error), error
            else:
                raise AssertionError(f"accepted {mutation}")

    same = (2.5, 1.5, 130, 400, 8400)
    different = (2.5, 1.6, 130, 380, 8200)
    samples = {"60": {0: (same, False), 1: (same, False)},
               "120-off": {0: (different, True), 1: (different, True)},
               "120-on": {0: (same, False), 1: (different, True)}}
    assert mean_ci([1, 3]) == ("2.000 [-10.706, 14.706]", (-10.706, 14.706))
    all_rows = list(table(samples, clean=False))
    assert any("| Wall contacts ≥1 m/s | 0 | 2 | 1 |" in row for row in all_rows)
    assert any("First upshift (s)" in row and "Inconclusive" in row for row in all_rows)
    clean_rows = list(table(samples, clean=True))
    assert any("| Runs | 2 | 0 | 1 | 1 pairs |" in row for row in clean_rows)
    check_large_ensemble(9, 2.306)
    check_large_ensemble(12, 2.201)
    print("Ensemble intervals pass with 9 and 12 matched runs per arm")
    print("Launch fixture: GO and endpoints pass, cutoff and contact-free pairing pass, missing tick, steering and NaN controls rejected")


if __name__ == "__main__":
    main()

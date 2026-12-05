#!/usr/bin/env python3
"""Analyze matched race 15.1.1 launch samples from the MW handling recorder."""
import argparse
import csv
import math
import re
import statistics
from functools import cache
from pathlib import Path

ARMS = {"60": 60, "120-off": 120, "120-on": 120}
METRICS = ("0–100 km/h (s)", "First upshift (s)", "GO+5 s (m)", "GO+10 s (m)", "Launch RPM")
GO = re.compile(r"^f\d+ tick (\d+) sim .*  call (?:Game_NotifyCountdownDone\S*|0060E160) from ")
FRAME = re.compile(r"^frame (\d+) draws \d+ t (\S+)")
WALL = re.compile(r"^# (\S+) collision type 2 other \S+ dv (\S+)")


def measure(path, hz):
    with (path / "handling.tsv").open() as file:
        rows = {int(row["tick"]): row for row in csv.DictReader(file, delimiter="\t")}
    with (path / "timeline.log").open() as file:
        go = next((int(match[1]) for line in file if (match := GO.match(line))), None)
    if go is None:
        raise ValueError("native GO missing")
    end = go + 10 * hz
    if any(tick not in rows for tick in range(go, end + 1)):
        raise ValueError("missing scheduler samples from GO through GO+10 s")

    def val(tick, key):
        return float(rows[tick][key])

    onset = go
    while onset - 1 in rows and val(onset - 1, "throttle") >= .99:
        onset -= 1
    if onset == go or onset - 1 not in rows:
        raise ValueError("pre-GO full throttle onset missing")
    if any(not (val(tick, "throttle") >= .99 and abs(val(tick, "steer")) < .001)
           for tick in range(go, end + 1)):
        raise ValueError("expected straight full throttle from GO through GO+10 s")
    if abs(val(end, "sim_s") - val(go, "sim_s") - 10) > .5 / hz:
        raise ValueError("observed simulation clock disagrees with the named tick rate")

    distance = 0.0
    reach = shift = at_five = None
    for tick in range(go + 1, end + 1):
        distance += math.hypot(val(tick, "x_m") - val(tick - 1, "x_m"),
                               val(tick, "z_m") - val(tick - 1, "z_m"))
        prev, speed = (3.6 * val(sample, "speed_ms") for sample in (tick - 1, tick))
        if reach is None and prev < 100 <= speed:
            reach = (tick - 1 - go + (100 - prev) / (speed - prev)) / hz
        if shift is None and val(tick - 1, "gear_id") == 2 and val(tick, "gear_id") == 3:
            shift = tick
        if tick == go + 5 * hz:
            at_five = distance
    if reach is None or shift is None:
        raise ValueError("100 km/h or first upshift missing inside the measurement window")

    with (path / "frames.log").open() as file:
        frames = {int(match[1]): float(match[2]) for line in file if (match := FRAME.match(line))}
    start_wall = frames[int(rows[go]["frame"])]
    end_wall = frames[int(rows[end]["frame"])]
    with (path / "rumble.tsv").open() as file:
        # Type 2 is world geometry. Exclude ground (3), props and vehicles (1).
        contact = any(start_wall <= float(match[1]) / 1000 < end_wall and float(match[2]) >= 1
                      for line in file if (match := WALL.match(line)))

    rpm = statistics.mean(val(tick, "rpm") for tick in range(go + round(.3 * hz), go + round(1.2 * hz) + 1))
    yaw = sum(val(tick, "yaw_rad_s") for tick in range(go + hz // 2, go + 3 * hz // 2)) / hz
    wheel_counters = [f"w{i}_unloaded" for i in range(4)]
    before_shift = max(go, shift - 3)
    unloaded = (sum(int(val(shift, key) - val(before_shift, key)) for key in wheel_counters)
                if all(key in rows[shift] for key in wheel_counters) else None)
    rear_zero_load = (sum(val(tick, "w2_load") == 0 and val(tick, "w3_load") == 0
                          for tick in range(before_shift, shift))
                      if "w2_load" in rows[shift] and "w3_load" in rows[shift] else None)
    metrics = (reach, (shift - go) / hz, at_five, distance, rpm)
    if not all(math.isfinite(value) for value in (*metrics, yaw)):
        raise ValueError("non-finite handling sample")
    return metrics, contact, go - onset, yaw, unloaded, rear_zero_load


@cache
def t95(df):
    # Substituting t = sqrt(df) * tan(angle) in the Student t density
    # leaves cos(angle)**(df - 1). Find the angle enclosing the central 95%.
    power = df - 1
    low, high = 0.0, math.pi / 2
    for _ in range(40):
        angle = (low + high) / 2
        sine, cosine = math.sin(angle), math.cos(angle)
        # Integrate the cosine power by reduction, both to angle and to pi/2.
        area, total = (sine, 1.0) if power % 2 else (angle, math.pi / 2)
        for exponent in range(2 + power % 2, power + 1, 2):
            factor = (exponent - 1) / exponent
            area = factor * area + sine * cosine ** (exponent - 1) / exponent
            total *= factor
        if area < .95 * total:
            low = angle
        else:
            high = angle
    # Keep the precision used by the original critical values.
    return round(math.sqrt(df) * math.tan((low + high) / 2), 3)


def mean_ci(values):
    if not values:
        return "—", None
    mean = statistics.mean(values)
    if len(values) == 1:
        return f"{mean:.3f} [—]", None
    t = t95(len(values) - 1)
    half = t * statistics.stdev(values) / math.sqrt(len(values))
    return f"{mean:.3f} [{mean-half:.3f}, {mean+half:.3f}]", (mean - half, mean + half)


def table(samples, clean):
    kept = {arm: {delay: values for delay, (values, contact, *_rest) in rows.items() if not clean or not contact}
            for arm, rows in samples.items()}
    paired = kept["60"].keys() & kept["120-on"].keys()
    yield "| Metric | 60 Hz | 120 Hz Off | 120 Hz On | On vs 60 (paired %) | Within ±1% |"
    yield "|---|---:|---:|---:|---:|---|"
    yield f"| Runs | {len(kept['60'])} | {len(kept['120-off'])} | {len(kept['120-on'])} | {len(paired)} pairs | |"
    for index, metric in enumerate(METRICS):
        arms = [mean_ci([values[index] for values in kept[arm].values()])[0] for arm in ARMS]
        effect, ci = mean_ci([100 * (kept["120-on"][delay][index] / kept["60"][delay][index] - 1)
                              for delay in sorted(paired)])
        verdict = "—"
        if ci is not None:
            verdict = ("Yes" if -1 <= ci[0] <= ci[1] <= 1 else
                       "No" if ci[0] > 1 or ci[1] < -1 else "Inconclusive")
        yield "| " + " | ".join((metric, *arms, effect, verdict)) + " |"
    if not clean:
        counts = [str(sum(sample[1] for sample in samples[arm].values())) for arm in ARMS]
        yield "| Wall contacts ≥1 m/s | " + " | ".join(counts) + " | | |"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path, help="TSV with arm, delay in 60 Hz ticks, and BOOT_DIAG directory")
    args = parser.parse_args()
    samples = {arm: {} for arm in ARMS}
    with args.manifest.open() as file:
        for arm, delay, directory in csv.reader(file, delimiter="\t"):
            delay = int(delay)
            if delay in samples[arm]:
                parser.error(f"duplicate {arm} delay {delay}")
            try:
                samples[arm][delay] = measure(Path(directory), ARMS[arm])
            except (ValueError, KeyError, OSError) as error:
                print(f"Invalid {arm} delay {delay}: {error}")
    for clean in (False, True):
        print("\n**Contact-free runs**\n" if clean else "\n**All valid runs**\n")
        print("\n".join(table(samples, clean)))
    baseline, off = samples["60"], samples["120-off"]
    for index in (1, 4):
        differences = [100 * (off[delay][0][index] / baseline[delay][0][index] - 1)
                       for delay in sorted(off.keys() & baseline.keys())]
        print(f"Off vs 60, {METRICS[index]} paired % {mean_ci(differences)[0]}")
    for arm, runs in samples.items():
        print(f"{arm} delay / accepted pre-GO hold ticks / yaw integral (rad) / unloaded updates and zero rear load ticks near shift")
        for delay, (_, _, hold, yaw, unloaded, rear_zero_load) in sorted(runs.items()):
            print(f"  {delay:2} {hold:3} {yaw:+.5f} {unloaded} {rear_zero_load}")


if __name__ == "__main__":
    main()

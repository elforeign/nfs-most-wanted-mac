"""Fixed-duration tire replay through pacing.c, car_grip_bridge.c and simrate_tire.c.

Matched MW M3 GTR launches (race 15.1.1, lockstep, straight full throttle,
native GO + 0.3–1.2 s): 120 Hz On +0.571% RPM, 120 Hz Off −1.880% (limit 1%).
Initial rear slip (GO + 0.3–0.6 s): 120 Hz On +0.314%, Off −1.324%.
Isolated spin replay over 100 ms: 120 Hz On matches 60 Hz within 0.001 m/s;
120 Hz Off loses 82.2% of the 60 Hz residual slip (limit 1%).
"""
import argparse
from collections import defaultdict
import csv
from pathlib import Path
from statistics import mean, median
import sys
import tempfile

RT = Path(__file__).resolve().parent
sys.path.insert(0, str(RT))
from car_grip_bridge_test import HARNESS, compile_run
from display_sim_rate_test import function


# The fixture keeps only GO-relative ticks, RPM and initial mean rear-wheel
# slip from the seven matched M3 launch sets. Delay is in nominal 60 Hz ticks.
TRACE = RT / 'fixtures/tire_launch.tsv'
DELAYS = (0, 4, 11, 17, 25, 32, 43)
RATES = {'60': 60, '120-on': 120, '120-off': 120}
LIMIT = .01


def load_traces():
    groups = defaultdict(list)
    with TRACE.open() as data:
        for row in csv.DictReader(data, delimiter='\t'):
            groups[row['arm'], int(row['delay'])].append(row)
    assert set(groups) == {(arm, delay) for arm in RATES for delay in DELAYS}
    rpm, spin, initial_slip = {}, {}, {}
    for key, rows in groups.items():
        hz = RATES[key[0]]
        ticks = [int(row['go_ticks']) for row in rows]
        assert ticks == list(range(round(.3 * hz), round(1.2 * hz) + 1)), key
        rpm_samples = [int(row['rpm_tenths']) / 10 for row in rows]
        slip_samples = [int(row['rear_slip_mm_s']) / 1000 for tick, row in zip(ticks, rows)
                        if tick <= round(.6 * hz)]
        rpm[key] = mean(rpm_samples)
        spin[key] = mean(slip_samples)
        initial_slip[key] = slip_samples[0]
    return rpm, spin, median(initial_slip['60', delay] for delay in DELAYS)


def replay_source():
    pacing = (RT / 'pacing.c').read_text()
    support = r'''
static int sim_hz, sim_auto;
static uint64_t sim_refresh_at;
int user32_display_hz(void) { return 60; }
uint64_t host_ticks(void) { return 0; }
static void f_006484E0_orig(Cpu *c) { (void)c; }
static void simrate_brake_set_hz(int hz) { (void)hz; }
'''
    return ('#define TIRE_LAUNCH_REPLAY\n#include "simrate_all.h"\n' + HARNESS + support +
            '\n'.join(function(pacing, name) for name in
                      ('pace_on', 'display_sim_hz', 'f_006484E0')))


def paired_change(samples, arm):
    return mean(samples[arm, delay] / samples['60', delay] - 1 for delay in DELAYS)


def gate(name, change):
    result = 'PASS' if abs(change) <= LIMIT else 'FAIL'
    print(f'{name} {change:+.3%}, limit {LIMIT:.0%}: {result}')
    return result == 'PASS'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--broken-control', action='store_true')
    args = parser.parse_args()
    rpm, spin, slip = load_traces()
    # Isolate the loaded tire's slip-removal term from engine, load transfer
    # and recontact. Start from the median recorded 60 Hz launch slip.
    arms = ((60, slip, 'default'), (120, slip, 'default'), (120, slip, 'off'))
    with tempfile.TemporaryDirectory(prefix='tire-launch-') as temp:
        results = compile_run(Path(temp), (RT / 'car_grip_bridge.c').read_text(), arms,
                              'tire_launch', harness=replay_source())
    for result in results:
        assert result.returncode == 0, (result.stdout, result.stderr)
    reference, enabled, disabled = (float(result.stdout) for result in results)
    print(f'Replayed residual slip: 60 Hz {reference:.4f}, '
          f'120 Hz default {enabled:.4f}, 120 Hz Off {disabled:.4f} m/s')
    metrics = {'Replayed spin': (enabled / reference - 1, disabled / reference - 1),
               'Recorded rear slip': tuple(paired_change(spin, arm) for arm in ('120-on', '120-off')),
               'Recorded launch RPM': tuple(paired_change(rpm, arm) for arm in ('120-on', '120-off'))}
    passes = [gate(f'{name}, default', good) for name, (good, _) in metrics.items()]
    controls = [gate(f'{name}, Off', broken) for name, (_, broken) in metrics.items()]
    if args.broken_control:
        return int(not all(controls))
    return int(not all(passes) or any(controls))


if __name__ == '__main__':
    raise SystemExit(main())

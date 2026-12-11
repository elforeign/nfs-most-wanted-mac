#!/usr/bin/env python3
"""The offline lane dies with its runner: source the production lane block into a shell fixture whose jobs are sleepers.
Original code (a plain xargs, no trap): TERM to the runner left xargs and 12/12 jobs alive under init (the orphan a failed
gate left); production block: TERM and HUP leave 0 of them, exit 143, and a normal finish returns 0 with all jobs run.
No game, GPU, assets or the real suite. Run: $TOOLS_PY -I runtime/offline_lane_test.py
"""
from pathlib import Path
import os
import signal
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parent
src = (ROOT / "offline_tests.sh").read_text()
block = src.split("# BEGIN offline lane stop", 1)[1].split("\n", 1)[1].split("# END offline lane stop", 1)[0]
LEGACY = '''[ -z "$par" ] || printf '%s\\n' $par | xargs -P "${OFFLINE_JOBS:-12}" -I{} sh "$self" --one {}
for n in $selected_serial; do sh "$self" --one "$n"; done
[ -z "$heavy" ] || sh "$self" --one "$heavy"
'''
assert "xargs" in block and "xargs" in LEGACY


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def run_case(tmp, mode, code, hold):
    tmp.mkdir()
    job = tmp / "job.sh"
    # --one <name>: record pids, then (hold) sleep like a test or finish at once
    job.write_text(f'#!/bin/sh\necho $$ >> "{tmp}/pids"\n{"sleep 300 & echo $! >> " + str(tmp) + "/pids; wait $!" if hold else "true"}\necho $2 >> "{tmp}/ran"\n')
    runner = tmp / "runner.sh"
    runner.write_text(f'''#!/bin/sh
self="{job}"; par="a b c d e f g h i j k l"; selected_serial="s1"; heavy=
batch="a b c d e f g h i j k"; isolated=l; prepare=
OT_DIR=$(mktemp -d "{tmp}/ot.XXXXXX")
echo $$ > "{tmp}/runner.pid"
OFFLINE_JOBS=12
{code}
echo finished > "{tmp}/finished"
''')
    proc = subprocess.Popen(["/bin/sh", str(runner)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True,
                            preexec_fn=lambda: [signal.signal(n, signal.SIG_DFL) for n in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM)])  # nohup/background parents leave HUP/INT ignored, and an ignored-on-entry signal cannot be trapped
    try:
        if hold:
            end = time.monotonic() + 15
            while time.monotonic() < end and not ((tmp / "pids").exists() and len((tmp / "pids").read_text().split()) >= 24):
                time.sleep(.05)
            pids = [int(p) for p in (tmp / "pids").read_text().split()]
            assert len(pids) >= 24, pids
            sig = signal.SIGHUP if mode == "HUP" else signal.SIGTERM
            os.kill(proc.pid, sig)
            try:
                rc = proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                rc = None
            time.sleep(1)
            left = [p for p in pids if alive(p)]
            return rc, len(pids), left
        rc = proc.wait(timeout=30)
        return rc, len((tmp / "ran").read_text().split()) if (tmp / "ran").exists() else 0, []
    finally:
        # fixture cleanup only: the legacy run leaves sleepers under init
        if (tmp / "pids").exists():
            for p in (tmp / "pids").read_text().split():
                try: os.kill(int(p), signal.SIGKILL)
                except ProcessLookupError: pass
        if proc.poll() is None:
            proc.kill()


with tempfile.TemporaryDirectory(prefix="offline_lane_") as d:
    d = Path(d)
    rc, n, left = run_case(d / "legacy", "TERM", LEGACY, True)
    print(f"original lane, TERM: runner exit {rc}, {len(left)}/{n} fixture pids alive (expected: survivors)")
    assert left, "the original lane should leave jobs behind"
    for mode in ("TERM", "HUP"):
        rc, n, left = run_case(d / mode, mode, block, True)
        print(f"production lane, {mode}: runner exit {rc}, {len(left)}/{n} fixture pids alive")
        assert rc == 143 and not left, (rc, left)
    rc, ran, _ = run_case(d / "ok", "none", block, False)
    print(f"production lane, normal finish: exit {rc}, {ran}/13 jobs ran")
    assert rc == 0 and ran == 13 and (d / "ok" / "finished").exists()
print("OFFLINE LANE PASS")

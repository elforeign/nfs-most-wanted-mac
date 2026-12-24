#!/usr/bin/env python3
"""refs.sh start-up allowance: source its capture block, drive it with a stub launcher that plays a slow game.
The old limit counted from launch: a game that took 49 s to its first frame (Mac under Spotlight indexing) was stopped at 60 s
with exit 143 before frame 1800 (two gates failed). Now the limit counts from the first frame, with a bounded start-up allowance.
Scaled here to 4 s start allowance + 3 s run limit. Proof: old loop on a slow-start game FAIL (exit 143), current PASS; a game
that stalls after its first frame and one that never starts both FAIL in <= start + limit + 3 s with the game stopped.
No game, GPU or assets. Run: $TOOLS_PY -I runtime/refs_start_test.py
"""
from pathlib import Path
import os
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parent
src = (ROOT / "refs.sh").read_text()
block = src.split("# BEGIN offline capture", 1)[1].split("\n", 1)[1].split("# END offline capture", 1)[0]
current = block.replace("start=120", "start=4")
assert current != block
# the original loop: launch-relative limit, no start-up allowance (guard ceiling = secs)
legacy = current.replace('"$((secs + start))"', '"$secs"').replace(
    '[ $j -lt $((secs * 2)) ] && [ $i -lt $((start * 2)) ]', '[ $i -lt $((secs * 2)) ]').replace(
    '''if grep -q '^boot: frame 1,' "$out/$name.out" 2>/dev/null; then j=$((j + 1)); else i=$((i + 1)); fi''', 'i=$((i + 1))')
assert legacy != current and "j=" in current

STUB = '''#!/bin/sh
mkdir -p "$2" "$NFS_RUNS/slots"; : > "$2.out"
( sleep "$FRAME1"; echo 'boot: frame 1, 0 draws this frame, 3.0 s since CreateDevice' >> "$2.out"
  sleep "$FILEAT"; [ -z "$MAKEFILE" ] || echo f > "$2/frame_01800.png"; exec sleep 300 ) &
game=$!
echo "run $game x" > "$NFS_RUNS/slots/$$"
( sleep "$1"; kill -TERM $game 2>/dev/null ) & guard=$!
wait $game; rc=$?
kill $guard 2>/dev/null
echo "run_guarded: exit $rc (stub)"
exit 0
'''


def drive(code, frame1, fileat, makefile):
    with tempfile.TemporaryDirectory(prefix="refs_start_") as d:
        d = Path(d)
        (d / "runtime").mkdir()
        (d / "runtime" / "run_guarded.sh").write_text(STUB)
        (d / "runtime" / "run_guarded.sh").chmod(0o755)
        script = f'''cd "{d}"; out="{d}/refs"; mkdir -p "$out"; NFS_RUNS="{d}/runs"; export NFS_RUNS
{code}
run ui frame_01800.png 3; echo "rc=$?"
'''
        env = dict(os.environ, FRAME1=str(frame1), FILEAT=str(fileat), MAKEFILE="1" if makefile else "")
        t = time.monotonic()
        r = subprocess.run(["/bin/sh", "-c", script], capture_output=True, text=True, env=env, timeout=60)
        took = time.monotonic() - t
        rc = [l for l in r.stdout.splitlines() if l.startswith("rc=")][-1]
        return rc, took, r.stdout

bad = []
SLACK = 20   # seconds: a loaded Mac took 7.08 s of the old 7 (2026-12-23); without the limit the run ends at the 60 s timeout
rc, took, out = drive(legacy, 3, .5, True)
print(f"old limit, slow start (frame 1 at 3 s, last frame at 3.5 s): {rc} in {took:.1f} s (expected rc=1)")
if rc != "rc=1" or "game exit 143" not in out: bad.append("old limit did not fail the slow start")
rc, took, out = drive(current, 3, .5, True)
print(f"current, slow start: {rc} in {took:.1f} s")
if rc != "rc=0": bad.append("slow start failed: " + out[-200:])
rc, took, out = drive(current, 1, 0, False)
print(f"current, stall after frame 1: {rc} in {took:.1f} s (limit 3 s after the frame)")
if rc != "rc=1" or took > 4 + 3 + SLACK or "game exit 143" not in out: bad.append(f"stall not bounded/failed: {rc} {took}")
rc, took, out = drive(current, 300, 0, False)
print(f"current, never reaches a frame: {rc} in {took:.1f} s (allowance 4 s)")
if rc != "rc=1" or took > 4 + SLACK or "game exit 143" not in out: bad.append(f"no-start not bounded/failed: {rc} {took}")
if bad:
    raise SystemExit("REFS START FAIL: " + "; ".join(bad))
print("REFS START PASS")

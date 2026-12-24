#!/bin/sh
# hdr_tiles_check.sh [--counts] <scratch-dir> [--fsaa N]: the HDR route's picture with MSAA (EDR composition target,
# render.m fs_composing; the gate's other launches run NFS_HDR_OUTPUT=off and a background window gets headroom 1).
# Two guarded races at once (15.1.1, no opponents, autodrive, lockstep 60 Hz, 2560x1440, NFS_HDR_OUTPUT=edr with
# NFS_TEST_HDR_HEADROOM=4, g_FSAALevel=N, default 1 = 2x): production (MSAA resolves on store) and the reference
# NFS_TEST_MSAA_RESOLVE=pass (separate resolve passes only). Simshots at sim 8, 10, 12 and 14 s.
# Pin the sun near the original race hour. Lockstep starts in the race, after the lighting clock has sampled
# the loading-dependent phase. Different sun angles change the shadow casters even at matching car positions.
# One number per shot: the mean absolute pixel difference (0-255, RGB) between the two runs over the tiles around the
# HUD (gauge, map, race box, top bar; boxes below). PASS: every shot <= LIMIT (1.0).
# Measured (cc-tilefix, worst shot): sidecar on the composition passes (render.m gbuffer_for_target before the fix)
# 9.67 at 2x, 10.08 at 4x (FAIL, stale picture and HUD in tiles); fix 0.01 at 2x, 0.08 at 4x (PASS). The broken
# frames differ from the reference by 3.5-10 at every shot from sim 8 s on.
# At hour 11.3 the worst HUD difference was below 0.01 at 2x, 4x and on a 2x repeat launched pass-first.
# The 2x control still failed at 9.66 after restoring the composition attachment with NFS_GBUFFER_COMPACT=off
# and NFS_GBUFFER_DETACH_AFTER_POST=off, the original sidecar format and lifetime.
# Disable particle drawing in both captures: tyre smoke can differ at equal race times.
# Recapture once on a race-clock mismatch. --counts never launches a game.
set -u
cd "$(dirname "$0")/.."
. runtime/env.sh
nfs_need_py
launch=1; fsaa=1
if [ "${1:-}" = --counts ]; then launch=0; shift; fi
out=${1:?scratch-dir}; shift
if [ "${1:-}" = --fsaa ]; then fsaa=$2; shift 2; fi
SHOTS=8,10,12,14
last=simshot_$(echo "$SHOTS" | tr ',' '\n' | tail -1 | awk '{printf "%03d.00", $1}').png
capture() {
    mkdir -p "$out"
    pids=
    for run in store pass; do
        if [ -n "${PRELOOK_TIMING_HOLD:-}" ] && [ -e "$PRELOOK_TIMING_HOLD" ]; then
            for pid in $pids; do kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; done
            exit 1
        fi
        rm -rf "$out/$run" "$out/$run.user"
        runtime/run_guarded.sh 120 "$out/$run" NFS_SIMHZ=60 NFS_LOCKSTEP=1 NFS_DISPLAY_PIXELS=2560x1440 \
            BOOT_RACE=15.1.1 BOOT_RACE_AI=0 BOOT_AUTODRIVE=1 BOOT_DIAG_SIMSHOTS="$SHOTS" \
            NFS_DAYNIGHT=on NFS_TEST_DAYNIGHT_HOUR=11.3 \
            NFS_HDR_OUTPUT=edr NFS_TEST_HDR_HEADROOM=4 BOOT_REG=FirstTime=0,g_FSAALevel=$fsaa,g_ParticleSystemEnable=0 NFS_TEST_MSAA_RESOLVE=$run \
            > "$out/$run.launch" 2>&1 &
        pids="$pids $!"
    done
    for pid in $pids; do
        while kill -0 "$pid" 2>/dev/null && [ ! -s "$out/store/$last" -o ! -s "$out/pass/$last" ]; do sleep 2; done
    done
    sleep 3
    for pid in $pids; do kill -TERM "$pid" 2>/dev/null; done
    for pid in $pids; do wait "$pid" 2>/dev/null; done
}
compare() {
"$TOOLS_PY" -I - "$out" "$SHOTS" <<'EOF'
import os, sys
import numpy as np
from PIL import Image
sys.path.insert(0, os.path.abspath('runtime'))
from refs_compare import clock_differs
d, shots = sys.argv[1], sys.argv[2].split(',')
LIMIT = 1.0
# HUD boxes (fractions of the 2560x1440 frame), each widened by 0.05: map, gauge, race box, top bar.
HUD = [(0.0, 0.58, 0.24, 1.0), (0.75, 0.58, 1.0, 1.0), (0.71, 0.0, 1.0, 0.24), (0.34, 0.0, 0.66, 0.16)]
worst, seen = 0.0, 0
for s in shots:
    name = 'simshot_%03d.00.png' % int(s)
    a, b = (os.path.join(d, r, name) for r in ('store', 'pass'))
    if not (os.path.exists(a) and os.path.exists(b)):
        print(f'sim {s}: missing'); continue
    seen += 1
    A = np.asarray(Image.open(a).convert('RGB'), float); B = np.asarray(Image.open(b).convert('RGB'), float)
    if clock_differs(A, B):
        print(f'sim {s}: race clocks differ')
        sys.exit(4)
    diff = np.abs(A - B).mean(2)
    h, w = diff.shape
    mask = np.zeros((h, w), bool)
    for x0, y0, x1, y1 in HUD:
        mask[int(y0 * h):int(y1 * h), int(x0 * w):int(x1 * w)] = True
    v = diff[mask].mean()
    if v > LIMIT and os.environ.get('PRELOOK_TIMING_HOLD'):
        Image.fromarray(diff.astype('uint8')).save(os.path.join(d, 'hdr_diff_' + name))
    worst = max(worst, v)
    print(f'sim {s}: HUD tiles {v:.2f} (whole frame {diff.mean():.2f})')
print(f'hdr_tiles: worst {worst:.2f}, limit {LIMIT}')
print('hdr_tiles_check: ' + ('PASS' if worst <= LIMIT and seen == len(shots) else 'FAIL: ' + (f'{len(shots) - seen} shots missing' if seen < len(shots) else f'stale tiles around the HUD ({worst:.2f} > {LIMIT})')))
sys.exit(0 if worst <= LIMIT and seen == len(shots) else 1)
EOF
}
[ "$launch" = 0 ] || capture
compare
rc=$?
if [ "$rc" = 4 ] && [ "$launch" = 1 ]; then
    ls "$out/store" "$out/pass" | grep -qiE 'crash|hang_|stall_' && exit 1
    echo "hdr_tiles_check: recapturing once"
    capture
    compare
    rc=$?
fi
[ "$rc" != 4 ] || echo "hdr_tiles_check: FAIL: race clocks differ"
exit "$rc"

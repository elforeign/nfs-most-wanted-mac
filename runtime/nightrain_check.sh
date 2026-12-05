#!/bin/sh
# nightrain_check.sh <scratch-dir> [--counts]: rain streaks at night follow the scene light (materials.m f_006D1E30,
# daynight_rain_level). One guarded race (15.1.1 with its own rain, no opponents, autodrive, lockstep 120 Hz) at a
# fixed midnight with the high beams; live frames at sim 15.5-17.5 s are kept for a look; it runs to sim 22 s (the rain draws from about sim 17 s).
# The number: the mean colour scale given to the rain streaks (BOOT_DIAG `rain light: ... streaks N mean scale S`,
# every 240 frames), weighted by streaks. Each streak's authored colour (0x80808080) times that scale is what the
# streak shader draws, so it sets the streaks' brightness on screen.
# PASS: >= 1000 streaks and mean scale <= 0.50 (midway: headlit night streaks ~0.30, daytime colour 1.00). Deliberately
# broken (rain_light returning 1, the old daytime colour) FAILs. Measured (cc-nightspeckle): fixed 155,040 streaks mean
# 0.3016 (level 0.087 + two lamps) PASS; broken control 154,885 streaks mean 1.0000 FAIL.
# --counts <scratch-dir> re-measures an existing run and never launches a game.
set -u
cd "$(dirname "$0")/.."
. runtime/env.sh
nfs_need_py
launch=1
if [ "${1:-}" = --counts ]; then launch=0; shift; fi
out=${1:?scratch-dir}
last=simshot_022.00.png
if [ "$launch" = 1 ]; then
    mkdir -p "$out"
    rm -rf "$out/race" "$out/race.user"
    runtime/run_guarded.sh 150 "$out/race" \
        BOOT_REG=FirstTime=0,VERSION=1,SIZE=132,g_ParticleSystemEnable=1,g_RainEnable=1,g_FSAALevel=1,g_RacingResolution=4,g_PerformanceLevel=5,g_ShadowDetail=2,g_VisualTreatment=1 \
        BOOT_RACE=15.1.1 BOOT_RACE_CAR=bmwm3gtre46 BOOT_RACE_AI=0 BOOT_RACE_TRAFFIC=0 BOOT_AUTODRIVE=1 \
        NFS_LOCKSTEP=1 NFS_SIMHZ=120 NFS_DAYNIGHT=on NFS_TEST_DAYNIGHT_HOUR=0 NFS_NIGHT_BEAM=on NFS_AUTO_BEAM=on \
        NFS_TEST_AUTO_BEAM=high BOOT_DIAG_SIMSHOTS=15.5,16,16.5,17,17.5,22 > "$out/race.launch" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null && [ ! -s "$out/race/$last" ]; do sleep 2; done
    sleep 3; kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
fi
"$TOOLS_PY" -I - "$out/race" <<'PY'
import os, re, sys
d = sys.argv[1]
n = 0; total = 0.0
for line in open(os.path.join(d, 'events.log'), errors='replace'):
    m = re.search(r'rain light: level ([0-9.]+) lamps (\d+) streaks (\d+) mean scale ([0-9.]+)', line)
    if m:
        k = int(m.group(3)); n += k; total += k * float(m.group(4))
mean = total / n if n else 1.0
ok = n >= 1000 and mean <= 0.50
print('nightrain: streaks %d mean scale %.4f (limit 0.50) -> %s' % (n, mean, 'PASS' if ok else 'FAIL'))
sys.exit(0 if ok else 1)
PY

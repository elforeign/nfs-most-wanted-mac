#!/bin/sh
# carshadow_check.sh <scratch-dir> [--counts]: the car's ground shadow (CARSHADOW, CarRenderInfo::DrawAmbientShadow
# 00743EA0) under the soft-particle depth fade (Particles Physical + soft smoke, decal_depth.m / render.m).
# One guarded race (15.1.1, no opponents, autodrive, lockstep 60 Hz, 2560x1440, far chase camera from sim 4) with
# X360 shadow fit, Particles Physical, soft smoke On and the speed-reactive chase camera.
# At sim 16 the held look variants redraw the same frame with the soft-particle path disabled (`softoff`)
# and with the ground shadow disabled (`carbloboff`). Sample the road under the rear bumper
# (x1170-1270 y1075-1100), clear of the bright particle trail to the right of the car.
# PASS: the production frame's strip is within 3 levels of `softoff` (the fade leaves the ground shadow alone).
# Control: the strip must be >= 15 levels brighter with its ground shadow disabled.
# Measured strip: production 26.4, softoff 26.8, carbloboff 46.0 (PASS). Using carbloboff
# as production gives a 19.2-level difference from softoff (FAIL).
# --counts <scratch-dir> measures the three captures from an existing run.
# --ray-counts <diag-dir> <shot stem> <x0,y0,x1,y1> checks a held C6 shot with
# carshadowref, carshadowon, carshadowflat and carshadownofade variants. Measure
# road only. Race 15.1.1, noon sim 32, 4K, ROI 1630,1896,2450,2068: fade +5.324
# and contact +5.830 Rec.709 levels, repeat noise 0.886. Substituting the no-fade
# or flat control for On gives zero for its corresponding signal (FAIL).
set -u
cd "$(dirname "$0")/.."
. runtime/env.sh
nfs_need_py
if [ "${1:-}" = --ray-counts ]; then
    "$TOOLS_PY" -I - "${2:?diag-dir}" "${3:?shot stem}" "${4:?x0,y0,x1,y1}" <<'EOF'
from pathlib import Path
import sys
import numpy as np
from PIL import Image

directory, stem, box = sys.argv[1:]
box = tuple(map(int, box.split(',')))
if len(box) != 4 or box[0] < 0 or box[1] < 0 or box[2] <= box[0] or box[3] <= box[1]:
    sys.exit('invalid road ROI')

def luma(suffix):
    name = Path(directory) / (stem + suffix + '.png')
    with Image.open(name) as image:
        if box[2] > image.width or box[3] > image.height:
            sys.exit(f'road ROI outside {name}')
        rgb = np.asarray(image.convert('RGB').crop(box),dtype=np.float32)
    return .2126 * rgb[...,0] + .7152 * rgb[...,1] + .0722 * rgb[...,2]

off, ref, on, flat, nofade = map(luma, ('','_carshadowref','_carshadowon','_carshadowflat','_carshadownofade'))
noise = np.abs(ref - off).mean()
fade = (on - nofade).mean()
contact = (flat - on).mean()
floor = max(.5, 2 * noise)
passed = fade > floor and contact > floor
print(f'carshadow rays: {"PASS" if passed else "FAIL"} fade={fade:.3f} contact={contact:.3f} noise={noise:.3f} floor={floor:.3f}')
sys.exit(not passed)
EOF
    exit $?
fi
launch=1
if [ "${1:-}" = --counts ]; then launch=0; shift; fi
out=${1:?scratch-dir}
last=simshot_016.00_carbloboff.png
if [ "$launch" = 1 ]; then
    mkdir -p "$out"
    rm -rf "$out/race" "$out/race.user"
    runtime/run_guarded.sh 120 "$out/race" NFS_SIMHZ=60 NFS_LOCKSTEP=1 NFS_DISPLAY_PIXELS=2560x1440 \
        BOOT_RACE=15.1.1 BOOT_RACE_AI=0 BOOT_AUTODRIVE=1 BOOT_KEYS=seq:sim:4,C BOOT_DIAG_SIMSHOTS=16 \
        BOOT_DIAG_LOOK_AB=softoff,carbloboff NFS_TEST_DAYNIGHT_HOUR=11.30 \
        NFS_SHADOW_FIT=x360 NFS_PARTICLES=physical NFS_SOFT_SMOKE=on NFS_CHASE_CAM=on > "$out/race.launch" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null && [ ! -s "$out/race/$last" ]; do sleep 2; done
    sleep 3; kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
fi
"$TOOLS_PY" -I - "$out/race" <<'EOF'
import os, sys
import numpy as np
from PIL import Image
d = sys.argv[1]
def lum(name):
    p = os.path.join(d, name)
    if not os.path.exists(p): return None
    with Image.open(p) as image:
        return np.asarray(image.convert('RGB').crop((1170, 1075, 1270, 1100)), float).mean()
base, off, no_shadow = map(lum, ('simshot_016.00.png', 'simshot_016.00_softoff.png', 'simshot_016.00_carbloboff.png'))
fails = []
if base is None or off is None or no_shadow is None:
    fails.append('missing simshots')
else:
    print(f'strip production {base:.1f} softoff {off:.1f} carbloboff {no_shadow:.1f}')
    if no_shadow - base < 15: fails.append('control: disabling the ground shadow did not brighten the strip by 15 levels')
    if abs(base - off) > 3: fails.append(f'soft fade changes the ground shadow by {abs(base - off):.1f} levels')
print('carshadow_check: ' + ('PASS' if not fails else 'FAIL: ' + '; '.join(fails)))
sys.exit(1 if fails else 0)
EOF

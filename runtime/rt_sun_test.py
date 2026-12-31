"""Run the production directional shadow passes with real Metal casters.

The fixture rejects missing caster layers, missing reprojection and an
unfiltered foliage grid.
Dry 16:30/noon strength replay: 0.507 with the game fade, 1.000 with the clock.
Fixture sources: rt_sun.m, rt_sun.h, rt_sun_msl.h, rt_shadow_msl.h,
car_shadow.m, car_shadow.h, car_shadow_msl.h.

Use --capture-settings for the guarded game-run request. Pass its diagnostic
directory to check the lossless stills. The held cars-only redraw traces the
current caster once, with no history from the live arm.
"""
import argparse
from itertools import groupby
import json
import os
from pathlib import Path
from statistics import median
import re
import subprocess
import sys
import tempfile


DETAIL_REGISTRY = (
    "FirstTime=0,VERSION=1,SIZE=132,g_CarEnvironmentMapEnable=3,"
    "g_CarEnvironmentMapUpdateData=1,g_RoadReflectionEnable=3,g_MotionBlurEnable=1,"
    "g_ParticleSystemEnable=1,g_WorldLodLevel=3,g_CarLodLevel=1,g_OverBrightEnable=1,"
    "g_FSAALevel=1,g_RainEnable=1,g_TextureFiltering=2,g_RacingResolution=3,"
    "g_PerformanceLevel=5,g_VSyncOn=0,g_ShadowDetail=2,g_VisualTreatment=1"
)
CAPTURE_SETTINGS = [
    "BOOT_RACE=15.1.1",
    "BOOT_RACE_CAR=bmwm3gtre46",
    "BOOT_AUTODRIVE=1",
    "BOOT_RACE_AI=0",
    "BOOT_RACE_TRAFFIC=0",
    "NFS_LOCKSTEP=1",
    "NFS_TEST_RAIN=dry",
    "NFS_DAYNIGHT=on",
    "NFS_TEST_DAYNIGHT_HOUR=12",
    "NFS_DISPLAY_PIXELS=1920x1080",
    f"BOOT_REG={DETAIL_REGISTRY}",
    "BOOT_DIAG_SIMSHOTS=46.44,47.77",
    "BOOT_DIAG_LOOK_AB=rtsuncars,rtsunopen,rtsunworld,rtsunraster",
]

# The strip runs from under the rear bumper toward the camera. Subtracting
# the held car-free redraw cancels the asphalt, lane paint and world shadows.
STRIP = (840, 950, 895, 1080)


def bands(path, clear_path, strip=STRIP, attenuation=0.40):
    from PIL import Image

    def read_strip(filename):
        with Image.open(filename) as image:
            if image.format != "PNG" or image.size != (1920, 1080):
                raise ValueError(f"{filename} must be a 1920x1080 PNG capture")
            return list(image.crop(strip).convert("L").getdata())

    frame = read_strip(path)
    clear = read_strip(clear_path)
    width = strip[2] - strip[0]
    dark = []
    for start in range(0, len(frame), width):
        stop = start + width
        darkness = median(
            (lit - shade) / max(lit, 1)
            for shade, lit in zip(frame[start:stop], clear[start:stop])
        )
        dark.append(darkness >= attenuation)

    # Ignore dots and seams narrower than 8 pixels in either direction.
    runs = [(state, len(list(rows))) for state, rows in groupby(dark)]
    result = []
    y = strip[1]
    for state, length in runs:
        if state and length >= 8:
            if result and y - result[-1][1] < 8:
                result[-1] = (result[-1][0], y + length)
            else:
                result.append((y, y + length))
        y += length
    return result


def game_capture():
    parser = argparse.ArgumentParser(description="Check lossless Rosewood captures for duplicate car shadows.")
    parser.add_argument("capture", type=Path, nargs="?")
    parser.add_argument("--capture-settings", action="store_true")
    parser.add_argument("--probe-bounce", action="store_true", help="check the road beside the car for probe-grid bands")
    args = parser.parse_args()
    if args.capture_settings:
        settings = CAPTURE_SETTINGS
        if args.probe_bounce:
            settings = [s for s in settings if not s.startswith(("BOOT_DIAG_SIMSHOTS=", "BOOT_DIAG_LOOK_AB="))]
            settings += [
                "NFS_RT_QUALITY=1", "NFS_RT_BOUNCE=on", "NFS_SPEED_BLUR=off",
                "BOOT_DIAG_SIMSHOTS=43.45", "BOOT_DIAG_LOOK_AB=rtbounceoff",
            ]
        print(json.dumps({
            "label": "probe-bounce-rosewood" if args.probe_bounce else "shadow-copy-rosewood",
            "seconds": 230 if args.probe_bounce else 150,
            "settings": settings,
        }, indent=2))
        return 0
    if args.capture is None:
        parser.error("provide the guarded run's diag directory")
    if args.probe_bounce:
        result = bands(args.capture / "simshot_043.45.png", args.capture / "simshot_043.45_rtbounceoff.png",
                       strip=(1388, 650, 1488, 930), attenuation=0.24)
        print(f"Rosewood 043.45s   probe-bounce bands {len(result)} {result}   expected 0")
        return int(bool(result))

    passed = True
    for time in ("046.44", "047.77"):
        prefix = args.capture / f"simshot_{time}"
        live = bands(Path(f"{prefix}.png"), Path(f"{prefix}_rtsunworld.png"))
        single = bands(Path(f"{prefix}_rtsuncars.png"), Path(f"{prefix}_rtsunopen.png"))
        print(f"Rosewood {time}s   live {len(live)} {live}   single pass {len(single)} {single}")
        passed &= len(live) == len(single) == 1
    return 0 if passed else 1


def gpu_fixture():
    root = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory(prefix='rt-sun-') as temporary:
        # Replay the dry noon and 16:30 game values through the MW post's strength calculation.
        post = (root / "rt_sun.m").read_text().split("void rt_sun_mw_post(", 1)[1]
        calculation = post[post.index("float strength ="):post.index("int stack =")]
        replay = r"""
#include <math.h>
#include <stdio.h>
#include "daynight_clock.h"
#define MF32(addr) ((addr) == 0x008FAE64u ? game : game_cloud)
static float game_cloud;
static const unsigned tod = 0x1000;
#define daynight_bounce_live() 1
#define daynight_lamp_level() level
static float shadow(float game, float z, float level) {
    float direction[] = {0, 0, z};
""" + calculation + r"""
    return strength;
}
int main(void) {
    float noon = shadow(1, .878f, 0), low = shadow(.365f, .336f, 0);
    float horizon = shadow(0, 0, 1), moon = shadow(1, .878f, 1);
    game_cloud = 1;
    float overcast = shadow(1, .878f, 0), moon_overcast = shadow(1, .878f, 1);
    printf("ray_sun overcast noon %.3f moon %.3f\n", overcast, moon_overcast);
    if (!(overcast > .1f && overcast <= .4f*noon && fabsf(moon_overcast-moon) < .0001f)) return 1;
    printf("ray_sun noon %.3f 16:30 %.3f ratio %.3f horizon %.3f moon %.3f\n",
           noon, low, low/noon, horizon, moon);
    return !(noon >= .89f && low >= .9f*noon && horizon == 0 && fabsf(moon-.2448f) < .0001f);
}
"""
        probe = Path(temporary) / "strength"
        subprocess.run(["clang", "-I", str(root), "-x", "c", "-", "-o", probe],
                       input=replay, text=True, check=True)
        if subprocess.run([probe]).returncode:
            return 1
        output = Path(temporary) / 'sun-test'
        result = subprocess.run([
            'clang', '-O2', '-fobjc-arc', '-DNFS_GAME=1', '-I', str(root.parent / 'recomp'),
            str(root / 'rt_sun_test.m'), '-framework', 'Metal', '-framework', 'Foundation', '-o', str(output),
        ], check=False)
        if result.returncode:
            return result.returncode
        env = dict(os.environ)
        env.pop('NFS_RT_SUN_SHADOWS', None)
        env.pop('NFS_TEST_RT_SUN_BASELINE', None)
        env.pop('NFS_TEST_RT_SUN_OLD_EDGES', None)
        env.pop('NFS_CAR_GROUND_SHADOW', None)
        env.pop('NFS_DUSK_GROUND', None)
        env.pop('BOOT_DIAG_LOOK_AB', None)
        result = subprocess.run([output], env=env, check=False, text=True, stdout=subprocess.PIPE)
        output_text = result.stdout
        if result.returncode == 0:
            for key, value, checks in (
                ('NFS_TEST_RT_SUN_OLD_EDGES', '1', ('change<=.01f', 'error<.1f', 'width[0]>=2', '!dark', 'soft>=4')),
                ('NFS_DUSK_GROUND', 'off', ('rival<.4f',)),
                ('BOOT_DIAG_LOOK_AB', 'rollbaseline', ('dark[0]>dark[1]+50',)),
                ('NFS_CAR_GROUND_SHADOW', 'off', ('partial[1]>', 'kerb[1]<', 'road[1]<', 'flight>landing', 'blocked_sky<')),
            ):
                broken = subprocess.run([output], env={**env, key: value}, text=True, capture_output=True)
                output_text += f'{key}={value}\n' + broken.stdout
                if broken.returncode != 1 or any(check not in broken.stderr for check in checks):
                    print(f'failed to reject {key}={value}\n{broken.stderr}', file=sys.stderr)
                    return 1
                if key == 'NFS_TEST_RT_SUN_OLD_EDGES':
                    def ground_values(log):
                        match = re.search(r'kerb [\d.]+ -> ([\d.]+) road without strip [\d.]+ -> ([\d.]+)', log)
                        return [round(float(v)*255) for v in match.groups()]
                    before, after = ground_values(broken.stdout), ground_values(result.stdout)
                    print(f'player contact kerb/road in 255: {before} -> {after}')
                    if max(abs(a-b) for a, b in zip(before, after)) > 2:
                        return 1
            for mode, expected in ((2, 'car contact mode'), (3, 'car contact mode'), (4, 'foliage grid: direct 0.00000'), (5, 'car contact mode 5')):
                broken = subprocess.run([output, str(mode)], env=env, check=False, text=True, capture_output=True)
                output_text += broken.stdout
                if broken.returncode != 1 or expected not in broken.stdout:
                    print(f'directional shadow fixture did not reject broken control {mode}', file=sys.stderr)
                    return 1
        print(output_text, end='')
        if cache := env.get('NFS_METAL_CACHE'):
            (Path(cache) / 'rt-sun-fixture.txt').write_text(output_text)
        return result.returncode


if __name__ == "__main__":
    raise SystemExit(game_capture() if len(sys.argv) > 1 else gpu_fixture())

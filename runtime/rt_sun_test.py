"""Run the production directional shadow passes with real Metal casters.

The switch starts Off. Removing the world and vehicle layers must fail the
shadow threshold, and disabling reprojection must fail the shimmer threshold.
Fixture sources: rt_sun.m, rt_sun.h, rt_sun_msl.h, rt_shadow_msl.h,
car_shadow.m, car_shadow.h, car_shadow_msl.h.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile


root = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory(prefix='rt-sun-') as temporary:
    output = Path(temporary) / 'sun-test'
    result = subprocess.run([
        'clang', '-O2', '-fobjc-arc', '-DNFS_GAME=1', '-I', str(root.parent / 'recomp'),
        str(root / 'rt_sun_test.m'), '-framework', 'Metal', '-framework', 'Foundation', '-o', str(output),
    ], check=False)
    if result.returncode:
        sys.exit(result.returncode)
    env = dict(os.environ)
    env.pop('NFS_RT_SUN_SHADOWS', None)
    result = subprocess.run([output], env=env, check=False, text=True, stdout=subprocess.PIPE)
    output_text = result.stdout
    if result.returncode == 0:
        for mode in (2, 3):
            broken = subprocess.run([output, str(mode)], env=env, check=False, text=True, capture_output=True)
            output_text += broken.stdout
            if broken.returncode != 1 or 'car contact mode' not in broken.stdout:
                sys.exit('car contact fixture did not reject its broken control')
    print(output_text, end='')
    if cache := env.get('NFS_METAL_CACHE'):
        (Path(cache) / 'rt-sun-fixture.txt').write_text(output_text)
    sys.exit(result.returncode)

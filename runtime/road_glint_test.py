"""Sun glint on the road (road_glint.h): it must not pulse with the road mesh, and must not shine in shade.

Renders the production worldreflect pair on a flat road with a vertex row every
9 m, while the camera moves over one segment. The reference is the game's own
shader on a 0.25 m mesh. Swing of the road's brightness: 0.000 (limit 0.02);
with the game's per-vertex eye vector (control `eye`) 0.071, and 0.059 off the
reference. Glint left under a full sun shadow: 0.000; without the mask read
(control `shade`) 1.000. Both controls must fail.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from headlights_test import ROOT, RT, function, initializer, run


def main():
    data = ROOT / 'host/shaders/testdata/worldreflect'
    if not (data / 't0_world_reflect_noshadow_2_0_p0_vs_1_1.bin').exists():
        print('SKIP: needs private shader fixtures'); return 3
    material = (RT / 'materials.m').read_text()
    text = '#include "gen/port_rain_ripples.inc"\nstatic const int ripple_provider = 2;\nstatic const char ripple_ps_helpers[] = "";\n#define X360S_RIPPLE_TILE "2.0"\n'
    text += initializer(material, 'port_ripple_ps_helpers')
    for name in ('edit', 'count', 'ripple_vs_patch', 'ripple_ps_patch'):
        text += function(material, name)
    with tempfile.TemporaryDirectory(prefix='road-glint-') as folder:
        tmp = Path(folder)
        (tmp / 'road_glint_compat.inc').write_text(text)
        objects = []
        for file in ('sm_parse.cpp', 'sm_msl.cpp'):
            objects.append(tmp / (file + '.o'))
            run(['clang++', '-std=c++17', '-O1', '-c', ROOT / 'host/shaders' / file, '-o', objects[-1]])
        test = tmp / 'road_glint'
        run(['clang', '-O1', '-fobjc-arc', '-I', RT, '-I', tmp, RT / 'road_glint_test.m', *objects, '-lc++',
             '-framework', 'Foundation', '-framework', 'Metal', '-o', test])
        for mutant, expected in (('', 0), ('eye', 1), ('shade', 1)):
            p = subprocess.run([test, data, mutant], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            if p.returncode == 77:
                print('SKIP: no Metal device'); return 3
            print(f'{mutant or "production"}: {p.stdout.strip()}', flush=True)
            assert p.returncode == expected, f'{mutant or "production"}: exit {p.returncode}, expected {expected}'
    print('road glint PASS')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

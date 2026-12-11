"""Exercise the production startup selectors without a game or Metal device.

The inherited bounce and paint selectors fail 4/44 and 2/18 checks.
With probe bounce added to the bundle expectations, the prior selectors fail 5/46 checks and the new selectors fail 0/46.
The old paint draw gate can reuse paint state for a carbon-fibre draw (2/5).
The reported wing tint adds 17 RGB levels of blue over green (limit 2).
"""

import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent
QUALITY = 'NFS_RT_QUALITY'
ROAD = 'NFS_RT_ROAD_REFLECTIONS'
SUN = 'NFS_RT_SUN_SHADOWS'
BOUNCE = 'NFS_RT_BOUNCE'
PAINT = 'NFS_RT_PAINT_REFLECTIONS'
GI = 'NFS_RT_GI'
PATH_TRACE = 'NFS_PATH_TRACE'


def wing_blue_excess(pixels):
    return sum(blue - green for _, green, blue in pixels) / len(pixels)


def wing_tinted(reference, candidate):
    return wing_blue_excess(candidate) - wing_blue_excess(reference) > 2


if len(sys.argv) > 1:
    from PIL import Image

    if len(sys.argv) != 3:
        raise SystemExit('usage: rt_quality_test.py [held-native.png held-paint.png]')
    # Visible graphite wing at 30 s on the 1920x1080 Rosewood reference pose.
    patches = []
    for path in sys.argv[1:]:
        with Image.open(path) as frame:
            if frame.size != (1920, 1080):
                raise SystemExit(f'{path}: expected a 1920x1080 held wing frame')
            patches.append(list(frame.convert('RGB').crop((870, 662, 899, 668)).getdata()))
    native, paint = patches
    excess = wing_blue_excess(paint) - wing_blue_excess(native)
    print(f'Wing paint added {excess:.2f} blue-over-green RGB levels (limit 2)')
    raise SystemExit(wing_tinted(native, paint))

# Pixel control for the reported color shift.
assert not wing_tinted([(27, 24, 28)], [(27, 24, 28)])
assert wing_tinted([(27, 24, 28)], [(40, 40, 61)])


def selector(filename, name, latched=False):
    source = (ROOT / filename).read_text()
    include = re.search(r'^#include "rt_quality\.h"$', source, re.M)
    gate = re.search(r'^#include "rt_osgate\.h"$', source, re.M)
    function = re.search(rf'^int {name}\(void\) \{{.*?^\}}', source, re.M | re.S)
    assert function, f'{filename}: {name} moved or changed signature'
    once = '#define dispatch_once(once, block) ((void)(once), (block)())' if latched else ''
    return '\n'.join([include[0] if include else '', gate[0] if gate else '', 'typedef long dispatch_once_t;' if latched else '', once, function[0]])


def check(game, name, source, cases):
    env = {key: value for key, value in os.environ.items() if key not in (QUALITY, ROAD, SUN, BOUNCE, PAINT, GI, PATH_TRACE)}
    failures = 0
    with tempfile.TemporaryDirectory(prefix='rt-quality-') as directory:
        executable = Path(directory) / 'selector'
        code = '\n'.join([
            '#include <stdlib.h>', '#include <string.h>', '#include "game_select.h"',
            source, f'int main(void) {{ return {name}(); }}',
        ])
        subprocess.run([
            'clang', '-std=c11', '-fblocks', '-Wall', '-Wextra', '-Werror', '-x', 'c', '-',
            '-I', ROOT, '-I', ROOT.parent / 'recomp', f'-DNFS_GAME={game}', '-o', executable,
        ], input=code, text=True, check=True)
        for overrides, expected in cases:
            actual = subprocess.run([executable], env=env | overrides).returncode
            if actual != expected:
                print(f'{name} (game {game}) {overrides}: expected {expected}, got {actual}')
                failures += 1
    return failures


road = selector('rt_road.m', 'rt_road_requested')
sun = selector('rt_sun.m', 'rt_sun_requested')
failures = check(1, 'rt_road_requested', road, [
    ({}, 0), ({QUALITY: '0'}, 0), ({QUALITY: 'off'}, 0), ({QUALITY: 'unknown'}, 0),
    ({QUALITY: '1'}, 1), ({QUALITY: 'on'}, 1), ({QUALITY: '1', ROAD: 'off'}, 0),
    ({QUALITY: '1', ROAD: '0'}, 0), ({QUALITY: '1', ROAD: ''}, 0),
    ({QUALITY: '1', ROAD: 'nocars'}, 2), ({QUALITY: 'off', ROAD: 'on'}, 1),
])
failures += check(1, 'rt_sun_requested', sun, [
    ({}, 1), ({QUALITY: 'off'}, 1), ({QUALITY: '1', SUN: 'off'}, 0),
])
failures += check(2, 'rt_sun_requested', sun, [
    ({}, 0), ({QUALITY: '0'}, 0), ({QUALITY: 'off'}, 0), ({QUALITY: 'unknown'}, 0),
    ({QUALITY: '1'}, 1), ({QUALITY: 'on'}, 1), ({QUALITY: '1', SUN: 'off'}, 0),
    ({QUALITY: '1', SUN: '0'}, 0), ({QUALITY: 'off', SUN: '1'}, 1), ({SUN: ''}, 0),
])
gi = selector('rt_path.m', 'rt_path_requested') + '\n' + selector('rt_gi.m', 'rt_gi_requested', latched=True)
bounce = selector('rt_bounce.m', 'rt_bounce_enabled', latched=True)
bounce_cases = [
    ({}, 0), ({QUALITY: 'off'}, 0), ({QUALITY: 'unknown'}, 0),
    ({QUALITY: '1'}, 1), ({QUALITY: 'on'}, 1),
    ({QUALITY: 'on', BOUNCE: '0'}, 0), ({QUALITY: 'on', BOUNCE: 'off'}, 0),
    ({QUALITY: 'on', BOUNCE: ''}, 0), ({QUALITY: 'off', BOUNCE: '1'}, 1),
    ({BOUNCE: 'on'}, 1),
]
for game in (1, 2):
    cases = bounce_cases + [({QUALITY: 'on', GI: 'on'}, int(game == 2))]
    failures += check(game, 'rt_bounce_enabled', (gi + '\n' if game == 1 else '') + bounce, cases)
print(f'RT quality road, sun and bounce selectors: {failures}/46 failures')

gi_cases = [
    ({}, 0), ({QUALITY: '1'}, 0), ({GI: 'off'}, 0), ({QUALITY: '1', GI: '0'}, 0),
    ({GI: 'on'}, 1), ({QUALITY: '1', GI: '1', PATH_TRACE: '0'}, 1), ({GI: '1', PATH_TRACE: '1'}, 0),
]
gi_failures = check(1, 'rt_gi_requested', gi, gi_cases)
print(f'Raster GI selector: {gi_failures}/{len(gi_cases)} failures')
failures += gi_failures

paint = '#include "rt_paint.h"'
paint_cases = [
    ({}, 0), ({QUALITY: '1'}, 0), ({QUALITY: 'on'}, 0),
    ({QUALITY: 'off'}, 0), ({QUALITY: '1', PAINT: '0'}, 0),
    ({QUALITY: '1', PAINT: 'off'}, 0), ({QUALITY: '1', PAINT: ''}, 0),
    ({QUALITY: 'off', PAINT: '1'}, 1), ({PAINT: 'on'}, 1),
]
paint_failures = check(1, 'rt_paint_requested', paint, paint_cases)
paint_failures += check(2, 'rt_paint_requested', paint, [(args, 0) for args, _ in paint_cases])
print(f'RT quality paint selectors: {paint_failures}/18 failures')

# The submitted source view and the driver's WorldConn ID are separate from
# the draw-target view and the simulation table key. The old view comparison
# rejects the normal driving draw via both decoded call sites (2/7 failures).
paint_owner = re.search(r'^int rt_paint_car\(.*?^\}', (ROOT / 'rt_paint.m').read_text(), re.M | re.S)
assert paint_owner, 'player paint owner selector missing'
owner_fixture = '''
int main(void) {
    Cpu c = {.esp = 0x1000, .ecx = 0x8800};
    M32(0x00925e90) = 6; M32(0x008ef998) = 1;
    M32(0x0092d884) = 1; M32(0x0092d87c) = 0x2000;
    M32(0x2000) = 0x3008; M32(0x3000) = 0x4000;
    M32(0x4000) = 0x5000; M32(0x5070) = 0x00686af0;
    M32(0x4060) = 0x65; M32(0x6030) = 0x65; M32(0x6044) = c.ecx;
    M32(c.esp) = 0x007511ba; M32(c.esp+4) = 0x00919650; M32(c.esp+16) = 0x6130;
    M32(0x009196b0) = 0x7000;
    unsigned failures = !rt_paint_car(&c);
    M32(c.esp) = 0x0075114d; failures += !rt_paint_car(&c);
    M32(c.esp+4) = 0x009197a0; failures += rt_paint_car(&c);
    M32(c.esp+4) = 0x00919650; M32(c.esp+36) = 1; failures += rt_paint_car(&c);
    M32(c.esp+36) = 0; M32(0x6030) = 0x66; failures += rt_paint_car(&c);
    M32(0x6030) = 0x65; M32(0x0092d884) = 2; failures += rt_paint_car(&c);
    M32(0x0092d884) = 1; M32(0x5070) = 0; failures += rt_paint_car(&c);
    return (int)failures;
}
'''
owner_errors = []
for broken in (False, True):
    code = paint_owner[0]
    if broken:
        before = 'M32(c->esp + 4) != 0x00919650u'
        assert before in code
        code = code.replace(before, 'M32(c->esp + 4) != M32(0x009196B0u)')
    with tempfile.TemporaryDirectory(prefix='rt-paint-owner-') as directory:
        executable = Path(directory) / 'owner'
        fixture = '\n'.join([
            '#include <stdint.h>', 'typedef struct { uint32_t esp, ecx; } Cpu;',
            'static uint32_t guest[0xa00000 / 4];', '#define M32(addr) guest[(addr)/4]', code, owner_fixture,
        ])
        subprocess.run(['clang', '-std=c11', '-Wall', '-Wextra', '-Werror', '-x', 'c', '-', '-o', executable],
                       input=fixture, text=True, check=True)
        owner_errors.append(subprocess.run([executable]).returncode)
print(f'RT paint draw ownership: {owner_errors[0]}/7 failures, wrong view control {owner_errors[1]}/7')

# GTRE46's wing shares the body solid and uses the CARBONFIBRE diffuse.
# A missing setter leaves the previous draw's paint state in the renderer.
baseline_queue = '''int rt_paint_queue_owner(uint32_t record) {
    if (record < 0x0093E878u || M32(0x00982A20u) != M32(0x009196B0u) ||
        (record - 0x0093E878u) % 0x44) return 0;
    unsigned index = (record - 0x0093E878u) / 0x44;
    if (index >= PAINT_QUEUE_SIZE || index >= M32(0x00982CDCu) || owner[index] != queue_generation || M32(record + 4)) return 0;
    uint32_t effect = M32(record + 16);
    return effect && M32(effect + 4) == 4;
}
'''
assert hashlib.sha256(baseline_queue.encode()).hexdigest() == 'dbe48e53c3bfa3e416eadd31add8354309a8e47e24f6447c98f90e98b9aab0ce'
body_queue = re.search(r'^int rt_paint_queue_owner\(.*?^\}', (ROOT / 'rt_paint.m').read_text(), re.M | re.S)[0]
paint_name = re.search(r'^int clearcoat_is_paint\(.*?^\}', (ROOT / 'clearcoat.c').read_text(), re.M | re.S)[0]
body_fixture = '''
int main(void) {
    const uint32_t q = 0x0093e878;
    owner[0] = queue_generation;
    M32(0x00982cdc) = 1;
    M32(0x00982a20) = M32(0x009196b0) = 0x2000;
    M32(q + 16) = 0x3000; M32(0x3004) = 4;
    strcpy((char *)G + 0x4014, "REGPAINTRED");
    strcpy((char *)G + 0x5014, "CARBONFIBER");
    M32(0x6024) = 0x721aff7c;  // carbon-fibre diffuse

    M32(q + 24) = 0x4000;
    unsigned failures = !draw(q, 1);
    M32(q + 36) = 0x6000; M32(q + 24) = 0x5000;
    failures += draw(q, 0);  // stock wing
    M32(q + 24) = 0;
    failures += draw(q, 1);  // no setter after body paint
    M32(q + 24) = 0x4000;
    failures += draw(q, 1);  // paint override with the wing's diffuse
    M32(q + 36) = 0; owner[0] = 0;
    failures += draw(q, 1);  // opponent
    return (int)failures;
}
'''
body_errors = []
for broken in (False, True):
    draw = ('return rt_paint_queue_owner(q) && last_paint;' if broken else
            '(void)last_paint; return rt_paint_queue_owner(q);')
    code = '\n'.join([
        '#include <stdint.h>', '#include <string.h>', 'enum { PAINT_QUEUE_SIZE = 4096 };',
        'static uint32_t guest[0xa00000 / 4], owner[PAINT_QUEUE_SIZE], queue_generation = 1;',
        '#define G ((unsigned char *)guest)', '#define M32(addr) guest[(addr) / 4]',
        baseline_queue if broken else paint_name + '\n' + body_queue,
        f'int draw(uint32_t q, int last_paint) {{ {draw} }}', body_fixture,
    ])
    with tempfile.TemporaryDirectory(prefix='rt-paint-wing-') as directory:
        executable = Path(directory) / 'wing'
        subprocess.run(['clang', '-std=c11', '-Wall', '-Wextra', '-Werror', '-x', 'c', '-', '-o', executable],
                       input=code, text=True, check=True)
        body_errors.append(subprocess.run([executable]).returncode)
print(f'RT paint wing exclusion: {body_errors[0]}/5 failures, original gate {body_errors[1]}/5')

# Two large ray-grid cases failed with the planar-sized grid. With a 720p cap,
# both fit the budget and both native grids are preserved.
road_grid = re.search(r'^static void road_grid\(.*?^\}', (ROOT / 'rt_road.m').read_text(), re.M | re.S)
assert road_grid, 'road trace grid policy missing'
with tempfile.TemporaryDirectory(prefix='rt-road-grid-') as directory:
    executable = Path(directory) / 'grid'
    code = '\n'.join([
        '#include <stdint.h>', road_grid[0],
        'int main(void) {',
        '    unsigned w = 1920, h = 1080, errors = 0;',
        '    road_grid(&w, &h, 1); errors += (w != 1280 || h != 720);',
        '    w = 1720; h = 720;',
        '    road_grid(&w, &h, 1); errors += (w != 1280 || h != 535);',
        '    w = 1920; h = 1080;',
        '    road_grid(&w, &h, 0); errors += (w != 1920 || h != 1080);',
        '    w = 960; h = 540;',
        '    road_grid(&w, &h, 1); errors += (w != 960 || h != 540);',
        '    return errors;',
        '}',
    ])
    subprocess.run(['clang', '-std=c11', '-Wall', '-Wextra', '-Werror', '-x', 'c', '-', '-o', executable],
                   input=code, text=True, check=True)
    grid_failures = subprocess.run([executable]).returncode
print(f'RT road grid: {grid_failures}/4 failures')
raise SystemExit(bool(failures or paint_failures or grid_failures or owner_errors != [0, 2] or body_errors != [0, 2]))

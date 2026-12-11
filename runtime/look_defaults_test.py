"""Shipped defaults of five look switches and built-in sign layers: Particles Physical,
Headlamp glass Clear, Traffic detail On, Clear coat On,
Rain cover On. Unset (or empty) switch = the new default; an explicit value
(a saved Retail / Off) still wins.
Checks per switch: switches.tsv column 3, the F10 row's .def, and the production selector compiled and
run with the switch unset, empty, set to the other value and set to the default value.
Production: 0 failures / 20 selector cases + 0 / 10 table cases. Old-defaults control (selectors reverted
to "only an explicit value turns it on/Clear/Physical", rows .def back): 10 / 20 selector cases (unset and
empty fail on each of the five) and 10 / 10 table cases.
Sign-layer controls: 1/8 failures per case for missing bias or ground exclusion,
0/8 for production, each under four obsolete switch values.
Control: --old. Run: tools/.venv/bin/python -I runtime/look_defaults_test.py   (from the checkout root)

The local shadow and side-buffer cases cover capabilities and overrides for both games.
The old opt-in side-buffer defaults return 31 for the first MW case.
The default-on selectors return 127. The old local-shadow control enables none.
"""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import sys as _source_sys
_source_sys.path.insert(0, str(Path(__file__).resolve().parent))
from save_file_fixture import mw_source

RT = Path(__file__).resolve().parent
def switch_registry(root):
    """runtime/switches.tsv, or None in a public copy. The registry is dev-only (tools/publish/denylist.txt keeps it out
    of the public repos), so only a tree without tools/publish may lack it; in the dev repo a missing file still fails."""
    path = root / 'runtime/switches.tsv'
    if path.is_file() or (root / 'tools/publish').is_dir():
        return path.read_text()
    print('skip: switch registry checks (runtime/switches.tsv is not exported to the public repo)', flush=True)
    return None

# switch, file holding the Setting row, row anchor, selector source, extraction, harness prelude, default, other
FEATURES = [
    ('NFS_PARTICLES', 'physical', 'retail', 'settings_port.c', 'graphics.particles', 'particles_physical.c',
     r'int particles_physical_enabled\(void\) \{.*?\n\}',
     '#include <stdlib.h>\n#include <string.h>\nstatic int diag_on;\nstatic int postfx_look_variant(const char *v) {(void)v; return 0;}\nstatic int physical = -1;\n',
     'return particles_physical_enabled();'),
    ('NFS_HEADLAMP_GLASS', 'clear', 'retail', 'settings_port.c', 'graphics.headlamp_glass', 'materials.m',
     r'static int headlamp_glass_on\(void\) \{.*?\n\}',
     '#include <stdlib.h>\n#include <string.h>\nstatic int headlamp_glass = -1;\n', 'return headlamp_glass_on();'),
    ('NFS_TRAFFIC_DETAIL', 'on', 'off', 'settings_port.c', 'graphics.traffic_detail', 'traffic_detail.c',
     r'int traffic_detail_on\(void\) \{.*?\n\}',
     '#include <stdlib.h>\n#include <string.h>\nstatic int enabled = -1;\n', 'return traffic_detail_on();'),
    ('NFS_CLEARCOAT', 'on', 'off', 'clearcoat.c', 'graphics.clearcoat', 'clearcoat.c',
     r'int clearcoat_enabled\(void\) \{.*?\n\}',
     '#include <stdlib.h>\n#include <string.h>\nstatic int postfx_look_variant(const char *v) {(void)v; return 0;}\nstatic int enabled = -1;\n',
     'return clearcoat_enabled();'),
    ('NFS_RAIN_COVER', 'on', 'off', 'settings_port.c', 'graphics.rain_cover', 'rain_cover.m',
     r'int rain_cover_on\(void\) \{.*?\n\}',
     '#include <stdlib.h>\n#include <string.h>\nstatic int rain_cover_enabled = -1;\n', 'return rain_cover_on();'),
]


def tsv_default(name, text):
    for line in text.splitlines():
        cols = line.split('\t')
        if cols[0] == name:
            return cols[2]
    return None


def row_default(src, ident, old=False):
    """Index of the row's .def and the spelling it selects, read from its .values array."""
    row = re.search(r'Setting\s+\w+\s*=\s*\{[^;]*?\.id\s*=\s*"%s".*?\n?[^\n]*?\};' % re.escape(ident), src, re.S)[0]
    d = int(re.search(r'\.def\s*=\s*(\d+)', row)[1])
    if old:
        d = 0         # control: the rows as they were before the decision
    if re.search(r'\.type\s*=\s*SET_TOGGLE', row):
        return ('off', 'on')[d]
    v = re.search(r'\.values\s*=\s*(\w+|\(const char \*const\[\]\)\{[^}]*\})', row)[1]
    if not v.startswith('('):
        v = re.search(r'\b%s\[\]\s*=\s*\{([^}]*)\}' % v, src)[1]
        v = '{' + v + '}'
    names = re.findall(r'"([^"]*)"', v)
    return names[d]


def run_selector(tmp, label, body, prelude, call, env_name, want_default, want_other, mutate):
    src = prelude + body + '\nint main(void) {%s}\n' % call
    if mutate:
        assert '!(e && *e) || ' in src, label
        src = src.replace('!(e && *e) || ', 'e && ')
    c = tmp / (label + ('_old' if mutate else '') + '.c')
    c.write_text(src)
    exe = tmp / c.stem
    subprocess.run(['clang', '-O0', '-w', str(c), '-o', str(exe)], check=True)
    fails = 0
    default_on = want_default
    cases = ((None, 1), ('', 1), (want_other, 0), (default_on, 1))
    for value, want in cases:
        env = {k: v for k, v in os.environ.items() if k != env_name}
        if value is not None:
            env[env_name] = value
        r = subprocess.run([str(exe)], env=env, capture_output=True)
        fails += r.returncode != want
    return fails, len(cases)


def sign_layers(tmp):
    # decal_depth.h exports separate soft-particle and vehicle-shadow queries.
    source = (RT / 'decal_depth.m').read_text()
    source = re.sub(r'^#include .*\n', '', source, flags=re.M)
    assert 'NFS_DECAL_DEPTH' not in source
    registry = switch_registry(RT.parent)
    assert registry is None or 'NFS_DECAL_DEPTH' not in registry
    render = mw_source(RT / 'render.m')
    assert 'eb.decal_back = decal_depth_tagged(dev.tex[0]);' in render
    assert 'decal_depth_ground(dev.tex[0])' in render
    prelude = r'''#include <stdint.h>
#include <string.h>
static unsigned char memory[128];
static unsigned char *G = memory;
#define M32(at) (*(uint32_t *)(G + (at)))
typedef struct {int decal_back, ground_decal; uint32_t guest;} Obj;
static Obj texture;
static Obj *obj(uint32_t id) { return id == 1 ? &texture : 0; }
static int diag_on;
#define diag_event(...) ((void)0)
'''
    main = r'''int main(void) {
    int failures = 0;
    M32(64 + 0x18) = 1;
    uint32_t hashes[] = {0x452ECD84u, 0xE43D65FBu, 0x12345678u};
    for (unsigned i = 0; i < 3; ++i) {
        M32(0x24) = hashes[i];
        decal_depth_texture(0, 64);
        failures += decal_depth_tagged(1) != (i == 0);
        failures += decal_depth_ground(1) != (i == 1);
        failures += decal_depth_car_shadow(1) != (i == 1);
    }
    failures += decal_depth_tagged(0) || decal_depth_ground(0);
    texture.ground_decal = 1;    // underglow also bypasses the soft-particle fade
    failures += !decal_depth_ground(1) || decal_depth_car_shadow(1);
    float bias = 0.5f, slope = 2;
    decal_depth_offset(&bias, &slope);
    failures += bias != 0.5f + 16 / 16777216.0f || slope != 3;
    return failures;
}
'''
    for label, body, want in (('built-in', source, 0),
            ('missing-bias', source.replace('*bias += BACK_UNITS / 16777216.0f;', '*bias += 0;'), 1),
            ('missing-ground', source.replace('hash == kGroundHash', '0'), 2),
            ('glow-as-shadow', source.replace('CAR_GROUND_DECAL = 2', 'CAR_GROUND_DECAL = 1'), 1)):
        c = tmp / 'sign.c'; exe = tmp / 'sign'
        c.write_text(prelude + body + main)
        subprocess.run(['clang', '-Wall', '-Wextra', '-Wno-unused-variable', str(c), '-o', str(exe)], check=True, capture_output=True)
        for value in (None, '', 'off', 'on'):
            env = dict(os.environ); env.pop('NFS_DECAL_DEPTH', None)
            if value is not None: env['NFS_DECAL_DEPTH'] = value
            result = subprocess.run([str(exe)], env=env)
            assert result.returncode == want, (label, value, result.returncode)
        print('sign layers %s: 4 cases, failures per case=%d' % (label, want))


def local_shadow_defaults(tmp, registry):
    def function(file, name):
        source = (RT / file).read_text()
        return re.search(rf'^\w+ {name}\([^\n]*\) \{{.*?^\}}', source, re.M | re.S)[0]

    switches = ('NFS_RT_SHADOWS', 'NFS_RT_WORLD', 'NFS_RT_VEHICLES', 'NFS_GBUFFER')
    side_buffer_modes = ('NFS_GBUFFER_COMPACT', 'NFS_GBUFFER_DETACH_AFTER_POST')
    if registry is not None:
        for name in switches:
            assert tsv_default(name, registry) == 'auto', name
        assert tsv_default('NFS_LAMP_REFLECTIONS', registry) == 'on'

    prelude = r'''
#import <Metal/Metal.h>
#include <math.h>
#include "rt_shadow.h"
#include "rt_paint.h"
#include "rt_quality.h"
#include "rt_osgate.h"
static int capabilities, render_gbuffer_on;
static int render_gbuffer_compact, detach_after_post;
static int diag_on;
static float roadmask_seconds;
static unsigned temporal;
static void temporal_state_request(int value) { temporal = value; }
@interface TestDevice : NSObject
@end
@implementation TestDevice
- (BOOL)supportsRaytracing { return capabilities & 1; }
- (BOOL)supportsFamily:(MTLGPUFamily)family { return family == MTLGPUFamilyApple9 && (capabilities & 2); }
- (BOOL)supportsRaytracingFromRender { return (capabilities & 4) != 0; }
@end
static id<MTLDevice> test_device(void) { return (id<MTLDevice>)[TestDevice new]; }
#define MTLCreateSystemDefaultDevice test_device
static BOOL rtw_uncached, rebuild, compare, probe;
static int rtw_enabled = -1;
static struct { unsigned section, placement, submesh; BOOL probe, active; } rtw_omission;
enum { RTV_CAR, RTV_PROP };
static unsigned omit_ordinal[2];
static int rt_sun_requested(void) { return 0; }
static int car_lamp_reflections_on;
'''
    shadow = function('rt_shadow.m', 'rt_shadow_requested')
    path_trace = function('rt_path.m', 'rt_path_requested')
    gi = function('rt_gi.m', 'rt_gi_requested')
    gbuffer = function('render_gbuffer.m', 'render_gbuffer_init')
    scene_options = '\n'.join((
        function('rt_bounce.m', 'rt_bounce_enabled'),
        function('rt_world.m', 'rt_world_enabled'),
        function('rt_vehicles.m', 'rt_vehicles_enabled'),
        gbuffer,
    ))
    source = prelude + function('rt_scene.m', 'rt_scene_supported') + '\n' + '''
#if NFS_GAME == NFS_GAME_MW
''' + shadow + '''
#else
static id<MTLDevice> mtl;
#endif
''' + path_trace + '\n#if NFS_GAME == NFS_GAME_MW\n' + gi + '\n#endif\n' + scene_options + r'''
int main(int argc, char **argv) {
    @autoreleasepool {
        capabilities = atoi(argv[1]);
        const char *lamp = getenv("NFS_LAMP_REFLECTIONS");
        car_lamp_reflections_on = !(lamp && (!strcmp(lamp, "0") || !strcmp(lamp, "off")));
        int world = rt_world_enabled();
        int vehicles = rt_vehicles_enabled();
        render_gbuffer_init();
        return rt_shadow_requested() | (world << 1) | (vehicles << 2)
            | (render_gbuffer_on << 3) | (temporal << 4)
            | (render_gbuffer_compact << 5) | (detach_after_post << 6);
    }
}
'''
    env = {name: value for name, value in os.environ.items()
           if name not in (*switches, *side_buffer_modes, 'NFS_LAMP_REFLECTIONS',
                           'NFS_RT_QUALITY', 'NFS_RT_BOUNCE', 'NFS_RT_PAINT_REFLECTIONS',
                           'NFS_PATH_TRACE', 'NFS_RT_GI')}

    def build(label, game, body):
        path = tmp / f'{label}.m'
        exe = tmp / label
        path.write_text(body)
        subprocess.run(['clang', '-fobjc-arc', f'-DNFS_GAME={game}', '-I', str(RT),
                        '-I', str(RT.parent / 'recomp'), str(path),
                        '-framework', 'Foundation', '-o', str(exe)], check=True)
        return exe

    mw = build('mw-shadow-defaults', 1, source)
    carbon = build('carbon-shadow-defaults', 2, source)

    def check(exe, capabilities, expected, **overrides):
        result = subprocess.run([str(exe), str(capabilities)], env=env | overrides)
        assert result.returncode == expected, (exe.name, capabilities, overrides, expected, result.returncode)

    shadows, world, vehicles, surface, temporal = 1, 2, 4, 8, 16
    compact, detach = 32, 64
    surface_motion = surface | temporal
    all_on = shadows | world | vehicles | surface_motion

    def check_mw(capabilities, expected, modes=compact | detach, **overrides):
        check(mw, capabilities, expected | modes, **overrides)

    check_mw(7, all_on)
    check_mw(3, surface_motion)
    check_mw(3, 0, NFS_LAMP_REFLECTIONS='off')
    check_mw(6, 0, NFS_LAMP_REFLECTIONS='off')
    check_mw(5, 0, NFS_LAMP_REFLECTIONS='off')
    check_mw(7, surface_motion, NFS_RT_SHADOWS='off')
    check_mw(7, world | vehicles | surface_motion, modes=detach, NFS_RT_SHADOWS='off',
             NFS_LAMP_REFLECTIONS='off', NFS_GBUFFER='off', NFS_PATH_TRACE='on')
    check_mw(3, surface_motion, NFS_RT_SHADOWS='on')
    check_mw(7, shadows | world | vehicles, NFS_RT_SHADOWS='1', NFS_GBUFFER='0', NFS_LAMP_REFLECTIONS='off')
    check_mw(7, all_on ^ world, NFS_RT_WORLD='off')
    check_mw(7, all_on ^ vehicles, NFS_RT_VEHICLES='0')
    check_mw(3, surface_motion, NFS_GBUFFER='1')
    check_mw(3, surface_motion, NFS_GBUFFER='0')
    check_mw(7, all_on, modes=compact, NFS_GBUFFER_COMPACT='on', NFS_GBUFFER_DETACH_AFTER_POST='0')
    check_mw(7, all_on, modes=detach, NFS_GBUFFER_COMPACT='off', NFS_GBUFFER_DETACH_AFTER_POST='1')
    check_mw(7, all_on, modes=0, NFS_GBUFFER_COMPACT='0', NFS_GBUFFER_DETACH_AFTER_POST='off')
    check_mw(7, all_on, NFS_GBUFFER_COMPACT='', NFS_GBUFFER_DETACH_AFTER_POST='')
    check(carbon, 7, 0)
    check(carbon, 7, world | vehicles | surface, NFS_PATH_TRACE='on')
    check(carbon, 7, 0, NFS_LAMP_REFLECTIONS='on')
    check(carbon, 7, surface, NFS_GBUFFER='1')
    check(carbon, 7, surface, NFS_GBUFFER='1', NFS_GBUFFER_COMPACT='on', NFS_GBUFFER_DETACH_AFTER_POST='on')
    check(carbon, 7, world | vehicles, NFS_RT_QUALITY='on')
    check(carbon, 7, world | vehicles, NFS_RT_QUALITY='on', NFS_RT_BOUNCE='on')
    check_mw(7, 0, NFS_RT_QUALITY='on', NFS_RT_BOUNCE='off',
             NFS_RT_SHADOWS='off', NFS_LAMP_REFLECTIONS='off')
    check_mw(7, world, NFS_RT_PAINT_REFLECTIONS='on',
             NFS_RT_SHADOWS='off', NFS_LAMP_REFLECTIONS='off')
    check_mw(7, world | vehicles, NFS_RT_GI='on', NFS_RT_SHADOWS='off', NFS_LAMP_REFLECTIONS='off')
    check_mw(7, vehicles, NFS_RT_GI='on', NFS_RT_WORLD='0',
             NFS_RT_SHADOWS='off', NFS_LAMP_REFLECTIONS='off')
    check(carbon, 7, 0, NFS_RT_GI='on')
    old = source.replace(shadow, '''int rt_shadow_requested(void) {
        const char *option = getenv("NFS_RT_SHADOWS");
        return option && (!strcmp(option, "1") || !strcmp(option, "on"));
    }''').replace(' : rt_shadow_requested();', ' : 0;')
    control = build('old-shadow-defaults', 1, old)
    old_env = env | dict.fromkeys((*side_buffer_modes, 'NFS_LAMP_REFLECTIONS'), 'off')
    assert subprocess.run([str(control), '7'], env=old_env).returncode == 0
    if registry is not None:
        for name in side_buffer_modes:
            assert tsv_default(name, registry) == 'on', name
    print('Local shadows, quality dependencies and side-buffer defaults passed 27 cases. Old shadow control 0/4.')


def main():
    tsv = switch_registry(RT.parent)
    old_mode = '--old' in sys.argv
    sel_fail = sel_n = tab_fail = tab_n = 0
    with tempfile.TemporaryDirectory(prefix='look-defaults-') as td:
        tmp = Path(td)
        sign_layers(tmp)
        local_shadow_defaults(tmp, tsv)
        for name, default, other, row_file, ident, sel_file, rx, prelude, call in FEATURES:
            body = re.search(rx, (RT / sel_file).read_text(), re.S)[0]
            label = name.lower()
            f, n = run_selector(tmp, label, body, prelude, call, name, default, other, old_mode)
            sel_fail += f; sel_n += n
            tsv_got = tsv_default(name, tsv) if tsv is not None else None
            if old_mode:
                tsv_got = other      # control: switches.tsv column 3 as it was before the decision
            tables = [('switches.tsv', tsv_got)] if tsv is not None else []
            tables.append(('F10 row .def', row_default((RT / row_file).read_text(), ident, old_mode)))
            for what, got in tables:
                tab_n += 1
                bad = got is None or got.lower() != default
                tab_fail += bad
                if bad:
                    print('FAIL %s %s: %r, want %r' % (name, what, got, default))
    print('look_defaults: selectors %d/%d failures, tables %d/%d failures' % (sel_fail, sel_n, tab_fail, tab_n))
    return 1 if (sel_fail or tab_fail) else 0


if __name__ == '__main__':
    sys.exit(main())

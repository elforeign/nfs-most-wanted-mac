"""Ray-traced shadow defaults on macOS 15 and older (public issue: driver crash in the world acceleration build).

The default selectors rt_sun_requested and rt_shadow_requested (the two that schedule the world build by default)
are compiled from the production source and run with BOOT_FAKE_MACOS_MAJOR. Expected: 15 -> both Off, 26/27 -> On
(unchanged), an explicit =1 -> On on 15, an explicit =0 -> Off on 27. The F10 rows follow the same rule.
Broken control: the gate removed from both selectors (the code on main) -> 15 reports On, the older-OS cases fail. Also force an OS query error for both selectors.
"""

import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
SUN, LAMP, FAKE = 'NFS_RT_SUN_SHADOWS', 'NFS_RT_SHADOWS', 'BOOT_FAKE_MACOS_MAJOR'


def function(filename, name):
    source = (ROOT / filename).read_text()
    found = re.search(rf'^int {name}\(void\) \{{.*?^\}}', source, re.M | re.S)
    assert found, f'{filename}: {name} moved'
    return source, found[0]


def build(filename, name, gate_removed, query_error):
    source, body = function(filename, name)
    assert '#include "rt_osgate.h"' in source, f'{filename} does not read the OS gate'
    if name == 'rt_shadow_requested':   # the Metal capability lines are not under test
        body, count = re.subn(r'id<MTLDevice> device = .*?;\n\s*requested = [^\n]*;', 'requested = 1;', body, flags=re.S)
        assert count == 1
        body = body.replace('dispatch_once(&once, ^{', 'if (!once) { once = 1; {').replace('    });\n    return', '    }}\n    skip: return')
        body = body.replace('!rt_osgate_default()) return;', '!rt_osgate_default()) goto skip;')
        body = body.replace('static dispatch_once_t once;', 'static int once;')
    if gate_removed:
        assert 'rt_osgate_default()' in body
        body = body.replace('rt_osgate_default()', '1')
    # Include the system declaration before replacing only the gate's lookup.
    prefix = ['#include <sys/sysctl.h>', '#define sysctlbyname(a,b,c,d,e) ((void)(c), -1)'] if query_error else []
    return '\n'.join(prefix + ['#include "game_select.h"', '#include "rt_quality.h"', '#include "rt_osgate.h"', body,
                      f'int main(void) {{ return {name}(); }}'])


def run(filename, name, cases, gate_removed=False, query_error=False):
    failures = 0
    env = {k: v for k, v in os.environ.items() if k not in (SUN, LAMP, FAKE, 'NFS_RT_QUALITY')}
    with tempfile.TemporaryDirectory(prefix='rt-osgate-') as directory:
        exe = Path(directory) / 'sel'
        subprocess.run(['clang', '-std=c11', '-Wall', '-Wextra', '-Werror', '-x', 'c', '-', '-I', ROOT, '-I', ROOT.parent / 'recomp',
                        '-DNFS_GAME=1', '-o', exe], input=build(filename, name, gate_removed, query_error), text=True, check=True)
        for overrides, expected in cases:
            got = subprocess.run([exe], env=env | overrides).returncode
            if got != expected:
                print(f'{name} {overrides}: expected {expected}, got {got}')
                failures += 1
    return failures


def cases(var):
    return [({FAKE: '15'}, 0), ({FAKE: '14'}, 0), ({FAKE: '26'}, 1), ({FAKE: '27'}, 1), ({}, int(host_major >= 26)),
            ({FAKE: '15', var: '1'}, 1), ({FAKE: '15', var: 'on'}, 1), ({FAKE: '27', var: '0'}, 0)]


def all_failures(gate_removed):
    return (run('rt_sun.m', 'rt_sun_requested', cases(SUN), gate_removed) +
            run('rt_shadow.m', 'rt_shadow_requested', cases(LAMP), gate_removed))


host_major = int(subprocess.check_output(['sysctl', '-n', 'kern.osproductversion'], text=True).split('.')[0])
real_failures = all_failures(False)
control = all_failures(True)
query_failures = 0
for filename, name, var in [('rt_sun.m', 'rt_sun_requested', SUN), ('rt_shadow.m', 'rt_shadow_requested', LAMP)]:
    query_failures += run(filename, name, [({}, 0), ({var: '1'}, 1), ({var: '0'}, 0)], query_error=True)
print(f'RT shadow OS gate failures {real_failures}/16, query failures {query_failures}/6, gate removed {control}/16')
sys.exit(1 if real_failures or query_failures or control < 4 else 0)

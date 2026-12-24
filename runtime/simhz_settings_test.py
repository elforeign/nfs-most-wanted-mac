"""Offline F10 regression for the 120 Hz simulation preset.

Original menu: 0 registered preset rows in each target, 10/10 cases fail.
With the row: 1 per target, 0/10 cases fail.
"""

import os
from pathlib import Path
import re
import subprocess
import tempfile


RT = Path(__file__).resolve().parent
HARNESS = r'''
#include "simrate_preset.h"

@ROW@

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL: %s\n", #x); return 1; } } while (0)
int main(int argc, char **argv) {
    if (argc != 4) return 2;
    const char *key = "graphics.simulation_120hz";
    if (strcmp(argv[1], "-")) app_pref_set(key, argv[1]);
    int expected = atoi(argv[2]);
    int edit = atoi(argv[3]);
    const char *override = getenv("NFS_SIMHZ_PRESET");
    @REGISTER@
    settings_init();

    Setting *rows[16], *row = NULL;
    int count = 0;
    int n = settings_rows(NFS_GAME == NFS_GAME_MW ? SET_EFFECTS : SET_DISPLAY, rows, 16);
    for (int i = 0; i < n; i++) {
        if (rows[i]->env && !strcmp(rows[i]->env, "NFS_SIMHZ_PRESET")) {
            row = rows[i];
            ++count;
        }
    }
    CHECK(count == 1);
    CHECK(!strcmp(row->id, key) && !strcmp(row->label, "120 Hz simulation"));
    CHECK(row->restart && row->def == 0 && row->value == expected);
    char label[16];
    CHECK(!strcmp(settings_value_name(row, expected, label, sizeof label), expected ? "On" : "Off"));
    CHECK(simrate_preset_120() == expected);
    const char *rate = simrate_rate_setting();
    CHECK(expected ? rate && !strcmp(rate, "120") : rate == NULL);
    CHECK(row->locked == (override != NULL));
    if (override) {
        CHECK(!settings_set(row, !expected));
        CHECK(!strcmp(app_pref(key), argv[1]));
    } else if (edit >= 0) {
        CHECK(settings_set(row, edit));
        CHECK(row->value == edit && row->boot_value == expected);
        CHECK(!strcmp(app_pref(key), edit ? "120" : "off"));
        CHECK(simrate_preset_120() == expected);
    }
    return 0;
}
'''


def main():
    port = (RT / 'settings_port.c').read_text()
    boot = (RT / 'boot.c').read_text()
    boot = boot[boot.index('int main(int argc, char **argv) {'):]
    stubs = (RT / 'settings_look_test.c').read_text()
    stubs = stubs[stubs.index('#include <stdio.h>'):stubs.index('static int failures;')]
    match = re.search(r'static Setting s_simulation_120hz = \{.*?\};\s*void settings_register_simulation\(void\) \{[^}]*\}', port, re.S)
    row = match[0] if match else ''
    startup = re.search(r'^    settings_register_simulation\(\);\n    settings_init\(\);', boot, re.M)
    register = 'settings_register_simulation();' if match and startup else ''
    env = {key: value for key, value in os.environ.items() if key not in ('NFS_SIMHZ', 'NFS_SIMHZ_PRESET')}
    cases = (
        ('-', '0', '1', None),      # turn on, pending restart
        ('120', '1', '0', None),    # reload On, then turn off
        ('off', '0', '-1', None),   # reload Off
        ('120', '0', '-1', 'off'),  # launcher overrides either saved choice
        ('off', '1', '-1', '120'),
    )
    failures = 0
    with tempfile.TemporaryDirectory(prefix='simhz-settings-') as temp:
        source, exe = Path(temp) / 'test.c', Path(temp) / 'test'
        source.write_text(stubs + HARNESS.replace('@ROW@', row).replace('@REGISTER@', register))
        for target in (1, 2):
            subprocess.run(['clang', '-std=c11', '-DNFS_GAME=' + str(target), '-I', str(RT), '-I', str(RT.parent / 'recomp'),
                            str(source), str(RT / 'settings.c'), '-o', str(exe)], check=True)
            for saved, expected, edit, override in cases:
                run_env = dict(env, NFS_SIMHZ_PRESET=override) if override is not None else env
                result = subprocess.run([exe, saved, expected, edit], env=run_env)
                failures += result.returncode != 0
    print(f'120 Hz menu: {2 * len(cases)} cases, {failures} failures', flush=True)
    return bool(failures)


if __name__ == '__main__':
    raise SystemExit(main())

#!/usr/bin/env python3
"""Most Wanted startup resolution: 4K/120 originally chose slot 4 (2160p), now slot 3 (1800p)."""
import os
import re
import subprocess
import tempfile
from pathlib import Path

RT = Path(__file__).resolve().parent
FIXTURE = r'''
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "host.h"

uint8_t *G;
static int width, height, hz, saved, override;
void user32_display_pixels(int *w, int *h) { *w = width; *h = height; }
int user32_display_hz(void) { return hz; }
int user32_notch_fill(void) { return 0; }
int boot_reg_first_run(void) { return !saved; }
int boot_reg_override(const char *name) { return override && !strcmp(name, "g_RacingResolution"); }
void boot_reg_reapply(Cpu *c) { if (override) M32(RES_INDEX) = 2; }
void f_006C1990_orig(Cpu *c) { M32(RES_INDEX) = 1; }
void f_006C27D0(Cpu *c);

int main(int argc, char **argv) {
    width = atoi(argv[1]);
    height = atoi(argv[2]);
    hz = atoi(argv[3]);
    saved = !strcmp(argv[4], "saved");
    override = !strcmp(argv[4], "override");
    int want_slot = atoi(argv[5]), want_height = atoi(argv[6]);
    G = calloc(1, 0x9C0000);
    if (!G) return 2;
    widescreen_setup();
    M32(RES_INDEX) = saved ? 0 : 1;  // Saved profile load or WinMain's hardware detection.
    Cpu c = {.esp = 0x100};
    M32(0x104) = 0x200;
    M32(0x108) = 0x204;
    f_006C27D0(&c);
    unsigned slot = M32(RES_INDEX), selected_height = M32(0x204);
    if (!saved) f_006C1990(&c);
    printf("%dx%d/%d %s: WinMain slot %u (%up), final slot %u (expected %d / %dp)\n",
           width, height, hz, argv[4], slot, selected_height, M32(RES_INDEX), want_slot, want_height);
    int failed = slot != want_slot || selected_height != want_height || M32(RES_INDEX) != want_slot;
    free(G);
    return failed;
}
'''


def main():
    source = (RT / 'd3d9.m').read_text()
    definitions = re.findall(r'^#define (?:FSAA_LEVEL|RES_INDEX|SHADOW_DETAIL) .+$', source, re.M)
    prototypes = 'int user32_display_hz(void);\n'
    prototypes += '\n'.join(re.findall(r'^int widescreen_\w+\(.*\);.*$', source, re.M))
    hooks = [re.search(rf'^void {name}\([^\n]*\) \{{.*?^\}}', source, re.M | re.S)[0]
             for name in ('first_run_settings', 'f_006C1990')]
    cases = (
        (3840, 2160, 120, 'fresh', 3, 1800),
        (3840, 2160, 60, 'fresh', 4, 2160),
        (2560, 1440, 120, 'fresh', 2, 1440),
        (3840, 2160, 120, 'saved', 0, 720),
        (3840, 2160, 120, 'override', 2, 1440),
    )
    with tempfile.TemporaryDirectory() as tmp:
        test = Path(tmp) / 'test.c'
        binary = Path(tmp) / 'test'
        test.write_text('\n'.join(definitions + [prototypes, '#include "host.h"',
                                               'void f_006C1990_orig(Cpu *c);', *hooks, FIXTURE]))
        subprocess.run(['clang', '-Werror', '-Wl,-dead_strip', '-I', RT, '-I', RT.parent / 'recomp',
                        test, RT / 'widescreen.c', '-o', binary], check=True)
        env = dict(os.environ, NFS_WIDESCREEN='on')
        results = [subprocess.run([binary, *map(str, case)], env=env).returncode for case in cases]
    return any(results)


if __name__ == '__main__':
    raise SystemExit(main())

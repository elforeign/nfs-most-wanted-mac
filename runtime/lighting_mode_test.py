"""Back after preview (1e-6 h limit). Production 23.250000000 h, error 0 h,
profile mismatch 0. Removed restore 12.000000000 h, error 11.25 h, mismatch 1.
Leaving the preview phase stale also gives 12.000000000 h, mismatch 0.
Accept writes 1 preference. With picture preset tracking it writes 5.
Carbon Right reaches Lighting once with one layout, or zero times when the
row is attached after Carbon appends the trailing spacer.
"""
from pathlib import Path
import hashlib
import json
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
PRIVATE = ROOT.parent / "recomp/private_runtime"
HARNESS = r'''
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include "lighting_mode.h"
#include "settings.h"

static int saved;
void settings_add(Setting *s) { (void)s; }
int settings_set(Setting *s, int value) { saved = s->value = value; return 1; }
int main(void) {
    lighting_mode_register();
    lighting_mode_load();
    DaynightSample sample;
    daynight_sample(23.25, 0, 0, &sample);
    float phase = sample.phase;
    DaynightClock clock = {.hour = 23.25, .race_hour = 22, .authored_hour = 14,
        .ready = 1, .phase = phase, .phase_valid = 1, .race_id = 42};
    DaynightClock original = clock;
    lighting_mode_begin();
    int before = lighting_mode_choice();
    lighting_mode_preview(LIGHTING_D65_DAY, &clock, 5, &phase);
    DaynightMode mode = DAYNIGHT_CYCLE;
    double hour = 12;
    lighting_mode_clock(&mode, &hour);
    assert(mode == DAYNIGHT_FIXED && hour == 12);
    daynight_clock_step(&clock, &(DaynightClockInput){.phase = phase, .active = 1, .paused = 1},
        mode, hour, 150, NAN, &(DaynightClockOutput){0});
    phase = clock.phase;
    clock.hour = 18; // Exercise rollback even if a native phase write rebases the preview clock.
    lighting_mode_cancel(&clock, 5, &phase);
    mode = DAYNIGHT_CYCLE;
    lighting_mode_clock(&mode, &hour);
    DaynightClockOutput output;
    daynight_clock_step(&clock, &(DaynightClockInput){.phase = phase, .active = 1, .paused = 1},
        mode, hour, 150, NAN, &output);
    int profile_error = lighting_mode_choice() != before;
    double error = fabs(output.hour - 23.25);
    printf("Back %.9f h, hour error %.9f h, profile mismatch %d, saved %d\n",
           output.hour, error, profile_error, saved);
    return error > 1e-6 || profile_error || saved || clock.race_hour != original.race_hour ||
           clock.authored_hour != original.authored_hour;
}
'''

CARBON_MENU = r'''
#include <assert.h>
#include <stdlib.h>
#include "carbon_lighting_menu.h"
#include "settings.h"

uint8_t *G;
int diag_on;
static uint32_t allocated = 0x10000;
static const uint32_t screen = 0x2000, item = 0x3000, name = 0x4000, value = 0x5000;
static HostFn callbacks[6];
static unsigned count, saves, layouts, previews;
static uint32_t focusable;
static Setting *setting;
static DaynightClock clock_policy;
void diag_event(const char *fmt, ...) { (void)fmt; }
void settings_add(Setting *s) { setting = s; }
int settings_set(Setting *s, int choice) { ++saves; s->value = choice; return 1; }
uint32_t galloc(uint32_t bytes) { uint32_t start = allocated; allocated += bytes; return start; }
uint32_t host_fn(HostFn fn, const char *label) {
    (void)label;
    assert(count < sizeof callbacks / sizeof *callbacks);
    callbacks[count] = fn;
    return HOSTFN_BASE + 4 * count++;
}
DaynightClock *carbon_lighting_clock_state(uint32_t *world) { *world = 0; return &clock_policy; }
void carbon_lighting_clock_sample(uint32_t world, float phase) { assert(!world && !phase); }
void dispatch(Cpu *c, uint32_t fn) {
    if (fn >= HOSTFN_BASE) {
        assert(callbacks[(fn - HOSTFN_BASE) / 4](c));
        return;
    }
    assert(c->ecx == screen);
    if (fn == 0x005C5EF0u) {
        // The first layout seals the real rows with a trailing spacer.
        if (layouts++ == 0 && M32(screen + 0x164) == 4) focusable = item;
        c->esp += 4;
    } else if (fn == 0x005CA050u) {
        uint32_t message = M32(c->esp + 4);
        if ((message == 0x9120409Eu || message == 0xB5971BF1u) && M32(screen + 0x34) == item) {
            Cpu widget = *c;
            widget.ecx = M32(item + 0x48);
            call_guest(&widget, M32(M32(widget.ecx) + 0x10), 2, (uint32_t[]){0, message});
            ++previews;
        }
        c->esp += 20;
    }
    else { assert(fn == 0x005C8840u); c->esp += 8; }
}
uint32_t call_guest(Cpu *c, uint32_t fn, int n, const uint32_t *args) {
    if (fn == 0x005711C0u) { assert(n == 2 && args[1] == 4); return 4; }
    if (fn == 0x006A1560u) { assert(n == 1 && args[0] == 0x8C); return galloc(args[0]); }
    if (fn == 0x0058C0E0u) { assert(n == 7); return c->ecx; }
    if (fn == 0x005BCA70u) {
        assert(c->ecx == screen && n == 2 && args[0] == 4);
        uint32_t toggle = args[1];
        M32(item + 0x3C) = 3;
        M32(item + 0x48) = toggle;
        M32(toggle + 0x18) = name;
        M32(toggle + 0x1C) = value;
        c->ecx = toggle;
        call_guest(c, M32(M32(toggle) + 4), 0, NULL);
        return item;
    }
    if (fn == 0x00583B10u) {
        assert(n == 2 && (args[0] == name || args[0] == value));
        memcpy(G + args[0], G + args[1], 128);
        return 0;
    }
    Cpu guest = *c;
    for (int i = n - 1; i >= 0; --i) {
        guest.esp -= 4;
        M32(guest.esp) = args[i];
    }
    guest.esp -= 4;
    dispatch(&guest, fn);
    return guest.eax;
}
static void basic(Cpu *c) {
    M32(VIDEO_SCREEN) = screen;
    M32(screen + 0x164) = 3;
    Cpu guest = *c;
    guest.ecx = screen;
    call_guest(&guest, M32(M32(screen) + 0x1C), 0, NULL);
    c->esp += 4;
}
static void notify(uint32_t message, int focused) {
    Cpu cpu = {.esp = 0x9000, .ecx = screen};
    M32(screen + 0x34) = focused ? focusable : 0;
    M32(cpu.esp + 4) = message;
    dispatch(&cpu, M32(M32(screen) + 4));
    assert(cpu.esp == 0x9014);
}
int main(void) {
    G = calloc(1, 0xB00000);
    assert(G);
    lighting_mode_register();
    lighting_mode_load();
    M32(screen) = 0x009D5490u;
    M32(M32(screen) + 0x1C) = 0x005C5EF0u;
    Cpu cpu = {.esp = 0x9000};
    M32(VIDEO_SCREEN) = screen;
    carbon_lighting_menu(&cpu, basic);
    assert(cpu.esp == 0x9004 && M32(screen + 0x164) == 4);
    assert(M16(name) == 'L' && M16(value) == 'C' && lighting_mode_choice() == LIGHTING_CURRENT);
    notify(0xB5971BF1u, 1);
    printf("Carbon Basic: Right routed %u, layouts %u\n", previews, layouts);
    if (lighting_mode_choice() != LIGHTING_MW_DAY || previews != 1 || layouts != 1) return 1;
    notify(LEAVE, 1);
    notify(0x9120409Eu, 1);
    assert(lighting_mode_choice() == LIGHTING_CARBON && !saves);
    notify(CONFIRM, 0);
    assert(!saves);
    notify(LEAVE, 1);
    assert(lighting_mode_choice() == LIGHTING_CURRENT && !saves);
    notify(0x9120409Eu, 1);
    notify(CONFIRM, 1);
    assert(setting->value == LIGHTING_CARBON && saves == 1);
    notify(0xB5971BF1u, 1);
    cpu = (Cpu){.ecx = screen, .esp = 0x9000};
    dispatch(&cpu, M32(M32(screen)));
    assert(cpu.esp == 0x9008 && saves == 1 && lighting_mode_choice() == LIGHTING_CARBON);
    free(G);
    puts("Carbon Basic slot 4 fixture: binds label/value, accepts when focused, cancels on Back/teardown");
}
'''

MW_REGISTRY = r'''
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lighting_mode.h"
#include "settings.h"

int diag_on;
static int writes;
static char value[64];
void diag_event(const char *fmt, ...) { (void)fmt; }
void report_note(const char *fmt, ...) { (void)fmt; }
void daynight_configure(void) {}
void daynight_sky_configure(void) {}
void daynight_lighting_clock_setup(void (*policy)(DaynightMode *, double *)) { (void)policy; }
int roots_x360_has(const char *kind) { (void)kind; return 0; }
const char *app_pref(const char *key) {
    return !strcmp(key, "graphics.lighting_mode") ? value : "";
}
void app_pref_set(const char *key, const char *text) {
    ++writes;
    if (!strcmp(key, "graphics.lighting_mode")) snprintf(value, sizeof value, "%s", text);
}
int main(void) {
    DaynightClock clock = {0};
    float phase = 0;
    lighting_mode_register();
    settings_init();
    lighting_mode_load();
    lighting_mode_begin();
    lighting_mode_preview(LIGHTING_MW_DAY, &clock, 0, &phase);
    assert(writes == 0);
    lighting_mode_accept(&clock, 0, &phase);
    printf("MW Accept preference writes %d, value %s\n", writes, value);
    return writes != 1 || strcmp(value, "mw-day") != 0;
}
'''


def run():
    hooks = json.loads((PRIVATE / "hooks/lighting_menu.json").read_text())["hooks"]
    assert [(row["address"], row["provider"]) for row in hooks] == [
        ("005C68A0", "carbon_lighting_menu"),
    ]
    feature = json.loads((PRIVATE / "features" / "lighting_menu.json").read_text())
    binding = feature["bindings"]["carbon_lighting_menu.c"]
    assert hashlib.sha256((PRIVATE / binding["source"]).read_bytes()).hexdigest() == binding["sha256"]
    sources = json.loads((ROOT / "runtime_sources.json").read_text())["sources"]
    assert sources["mw_lighting_menu.c"]["targets"] == ["mw-private", "mw-public"]
    with tempfile.TemporaryDirectory(prefix="lighting-mode-") as directory:
        scratch = Path(directory)
        harness = scratch / "harness.c"
        harness.write_text(HARNESS)
        source = (ROOT / "lighting_mode.c").read_text()
        for label, old, new in (
            ("Restore removed",
             "void lighting_mode_cancel(DaynightClock *clock, uint32_t world, float *phase) {\n"
             "    restore_preview(clock, world, phase);",
             "void lighting_mode_cancel(DaynightClock *clock, uint32_t world, float *phase) {\n"
             "    (void)clock; (void)world; (void)phase;"),
            ("Phase left stale", "*phase = edit.phase;", "(void)phase;"),
            ("Production", "", ""),
        ):
            candidate = scratch / "lighting_mode.c"
            if old:
                assert source.count(old) == 1
            candidate.write_text(source.replace(old, new, 1) if old else source)
            exe = scratch / "check"
            subprocess.run(["clang", "-std=c11", "-D_DARWIN_C_SOURCE", "-DNFS_GAME=2",
                            "-I", str(ROOT), str(harness), str(candidate),
                            str(ROOT / "daynight_clock.c"), str(ROOT / "daynight.c"), "-o", str(exe)],
                           check=True)
            env = {key: value for key, value in os.environ.items() if not key.startswith("NFS_")}
            env.update(NFS_WORLD_LIGHTING="original", NFS_DAYNIGHT_MODE="cycle")
            result = subprocess.run([exe], env=env, capture_output=True, text=True)
            print(label + " " + result.stdout.strip())
            assert result.returncode == int(bool(old)), result.stderr
        harness.write_text(CARBON_MENU)
        menu = (PRIVATE / binding["source"]).read_text()
        attach = "    if (M32(screen + 0x164) == 3) lighting_add_row(c, screen);\n"
        finish = "    dispatch(c, 0x005C5EF0u);\n"
        assert menu.count(attach + finish) == 1
        for late in (True, False):
            (scratch / binding["source"]).write_text(menu.replace(attach + finish, finish + attach)
                                                      if late else menu)
            subprocess.run(["clang", "-std=c11", "-D_DARWIN_C_SOURCE", "-DNFS_GAME=2",
                            "-I", str(ROOT), "-I", str(ROOT.parent / "recomp"), "-I", str(PRIVATE),
                            str(harness), str(ROOT / "lighting_mode.c"), "-o", str(exe)], check=True)
            result = subprocess.run([exe], env={k: v for k, v in env.items() if not k.startswith("NFS_")},
                                    capture_output=True, text=True)
            print(("Attached late " if late else "Production ") + result.stdout.strip())
            assert result.returncode == int(late), result.stderr
        harness.write_text(MW_REGISTRY)
        for tracked in (True, False):
            candidate.write_text(source.replace(".category = SET_GAMEPLAY", ".category = SET_PICTURE")
                                 if tracked else source)
            subprocess.run(["clang", "-std=c11", "-D_DARWIN_C_SOURCE", "-DNFS_GAME=1",
                            "-I", str(ROOT), "-I", str(ROOT.parent / "recomp"),
                            str(harness), str(candidate), str(ROOT / "settings.c"),
                            str(ROOT / "offline_stubs.c"), "-o", str(exe)], check=True)
            result = subprocess.run([exe], env={k: v for k, v in env.items() if not k.startswith("NFS_")},
                                    capture_output=True, text=True)
            print(result.stdout.strip())
            assert result.returncode == int(tracked), result.stderr


if __name__ == "__main__":
    run()

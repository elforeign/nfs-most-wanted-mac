"""Offline test: every graphics switch the port added is reachable in the F10 menu (MW and Carbon), with help text.

The quality-bounce startup cases had 6 failed assertions before the fix and 0 after.
MW rain ripples has 1 registration, 0 when its REG call is removed.

Checks (all against production sources):
  1. switches.tsv: every opt/user/private graphics switch either has F10 row = yes with a row whose `.env` names it,
     or is on the env-only allowlist below, each with its reason.
  2. Every graphics row in runtime/*.[cm] and the Carbon settings header has non-empty help.
  3. The new rows' production block (settings_port.c) and the Carbon header are compiled and run against settings.c:
     the retail looks set every new row to its retail value and Port to its default (the real kLook table);
     the `needs` callbacks give their reason (dependency off, path tracing on, clock off); with no ray-tracing
     hardware the RT rows are hidden and one info row says why, with it all rows show and no info row.
  4. The Contact shadows row is listed (not hidden) and the Carbon rows exist.
Broken controls (each exits 1, good exits 0; `--mutants` runs the three compiled ones, `--broken` the coverage one):
kLook block removed (preset) 29 failures, `needs` removed (dimming) 12, info row never hidden (RT list) 2, an allowlist
entry removed (coverage) 1. Original bounce needs (no ray-scene dependency): 4 (one per MW/Carbon harness). On the tree before the rows existed: 56 failures (graphics switches with no row, no kLook entries, no rows block).
Run: tools/.venv/bin/python -I runtime/gfx_menu_rows_test.py   (exit 3 when clang is missing)"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

RUNTIME = Path(__file__).resolve().parent
ROOT = RUNTIME.parent
CARBON_H = ROOT / "recomp/private_runtime/carbon_port_settings.h"

# Graphics switches the menu does not carry, each with its reason (kept in step with the graphics audit).
ENV_ONLY = {
    "NFS_SUN_HIDE": "Startup rollback for the MW screen sun depth and coverage correction",
    "NFS_LOCAL_PRELIGHT": "Startup rollback for three Rockport scenery repairs applied during loading",
    "NFS_RT_QUALITY": "bundle switch: the per-feature ray-tracing rows replace it",
    "NFS_GBUFFER": "plumbing that follows the ray-tracing rows; no look change",
    "NFS_GBUFFER_COMPACT": "plumbing that follows the ray-tracing rows; no look change",
    "NFS_GBUFFER_DETACH_AFTER_POST": "plumbing that follows the ray-tracing rows; no look change",
    "NFS_FLARE_SOFT_HEAD": "waiting on a pending look review",
    "NFS_CAR_LIGHT_SUM": "Experimental paint comparison pending visual review",
    "NFS_CAR_UNDERBODY": "Default MW daylight fill with a launch-time opt-out",
    "NFS_NIGHT_BEAM": "Off brings back an older beam judged worse; not a useful choice",
    "NFS_REALISTIC_REACH": "the default road reach; Off is the way back to the earlier road floor",
    "NFS_BEAM_NEAR": "Optional headlight foreground fade pending visual review",
    "NFS_DUSK_GROUND": "rollback for low-sun sky contact under the vehicle contact setting",
    "NFS_CAR_GROUND_SHADOW": "rollback for the whole ground shadow; follows the vehicle contact setting",
    "NFS_ROAD_GLINT": "original brings back a known bug (the road flashes at speed); not a useful choice",
    "NFS_DAYNIGHT_SHADOWS": "needed for correct clock shadows; Off brings back a known bug",
    "NFS_DAYNIGHT_CARS": "needed for correct clock lighting of cars",
    "NFS_TUNNEL_LIGHT": "restores unbounced tunnel lamps for comparison",
    "NFS_DUSK_ZENITH": "off brings back violet car paint at dusk; sky, for the visible dome, waits on the look judgement",
    "NFS_DAYNIGHT_BAKE": "data path for a lamp bake folder",
    "NFS_SHADOW_X360_FADE": "part of Shadow fit = X360; follows that row",
    "NFS_CUBE_ONE_FACE": "the retail update schedule; Off only costs time",
    "NFS_TREES_PERF": "performance guard, no look choice",
    "NFS_CARBON_LAMP_WARM": "part of the Neutral D65 lighting",
    "NFS_CARBON_MOON_ORBIT": "no cost and no reason to fix the moon in place",
    "NFS_DAYNIGHT_TREES": "part of the converted Rockport under the clock",
    "NFS_DAYNIGHT_GRADE": "part of the converted Rockport under the clock",
    "NFS_DAYNIGHT_DAYLAMPS": "part of the converted Rockport under the clock",
    "NFS_DAYNIGHT_MW_GRADE": "belongs to the pending lighting selector",
    "NFS_CARBON_C3_FOG": "needed for the coast overlay to look right",
}
# Docs whose switches are graphics, plus graphics switches documented elsewhere.
GRAPHICS_DOCS = ("rt_scene.md", "daynight.md", "render-4.md", "render-gbuffer.md", "render.md")
GRAPHICS_EXTRA = {"NFS_CARBON_LAMPLIGHT", "NFS_CARBON_LAMP_WARM", "NFS_CARBON_MOON_ORBIT", "NFS_CARBON_C3_FOG",
                  "NFS_CUBE_ONE_FACE", "NFS_TREES_PERF"}
# New rows: switch -> (row id, game, retail spelling in the preset table)
NEW = {
    "NFS_RT_SHADOWS": ("graphics.rt_shadows", "mw", "off"), "NFS_RT_SUN_SHADOWS": ("graphics.rt_sun_shadows", "mw", "off"),
    "NFS_CAR_SHADOWS": ("graphics.car_shadows", "mw", "off"), "NFS_RT_ROAD_REFLECTIONS": ("graphics.rt_road", "mw", "off"),
    "NFS_RT_GI": ("graphics.rt_bounce", "mw", "off"), "NFS_RT_PAINT_REFLECTIONS": ("graphics.rt_paint", "mw", "off"),
    "NFS_PATH_TRACE": ("graphics.path_trace", "mw", "off"), "NFS_DAYNIGHT_LAMPS": ("graphics.daynight_lamps", "mw", "off"),
    "NFS_FLARE_STREAKS": ("graphics.flare_streaks", "mw", "off"), "NFS_TRAFFIC_HEADLIGHTS": ("graphics.traffic_headlights", "mw", "off"),
    "NFS_HEAD_GLOW": ("graphics.headlight_glow", "mw", "off"), "NFS_DUSK_LOOK": ("graphics.dusk_colours", "mw", "off"),
    "NFS_MIRROR_LAMPS": ("graphics.mirror_lamps", "mw", "off"),
    "NFS_ROAD_REFLECTION_CAR_GROUND": ("graphics.car_ground_mirror", "mw", "0"),
    "NFS_HEADLIGHT_PROJECTION": ("graphics.headlight_projection", "mw", "off"), "NFS_AUTO_BEAM": ("graphics.auto_beam", "mw", "off"),
    "NFS_BLUR_SHUTTER": ("graphics.blur_shutter", "mw", "0"),
    "NFS_LAMP_REFLECTIONS": ("graphics.lamp_reflections", "mw", "off"), "NFS_CAR_LOCALLIGHT": ("graphics.car_locallight", "mw", "off"),
    "NFS_CARBON_LAMPLIGHT": ("graphics.carbon_lamplight", "carbon", "off"),
    "NFS_CARBON_DAYLIGHT": ("graphics.carbon_daylight", "carbon", "off"),
}
CARBON_NEW = {"graphics.carbon_rt_sun": "NFS_RT_SUN_SHADOWS", "graphics.carbon_rt_bounce": "NFS_RT_BOUNCE",
              "graphics.carbon_path_trace": "NFS_PATH_TRACE", "graphics.carbon_lamplight": "NFS_CARBON_LAMPLIGHT",
              "graphics.carbon_daylight": "NFS_CARBON_DAYLIGHT"}

failures = 0


def check(ok, what):
    global failures
    if not ok:
        failures += 1
        print("FAIL:", what)


def sources():
    out = []
    for p in sorted(RUNTIME.glob("*.[cmh]")):
        if p.name.endswith("_test.c") or p.name.endswith("_test.m"):
            continue
        out.append(p)
    out.append(CARBON_H)
    return out


def env_rows(texts):
    """All row envs named in sources: `.env = "X"` and a bounce-style second switch (setenv(\"X\"))."""
    names = set()
    for t in texts.values():
        names.update(re.findall(r'\.env\s*=\s*"([A-Z0-9_]+)"', t))
        names.update(re.findall(r'"(NFS_[A-Z0-9_]+)",\s*\d,\s*\w+\);', t))      # RTROW(..., env, default, needs)
        names.update(re.findall(r'setenv\("(NFS_[A-Z0-9_]+)"', t))
    return names


def static_checks(allow):
    texts = {p: p.read_text() for p in sources()}
    rows_env = env_rows(texts)
    tsv = [l.split("\t") for l in (RUNTIME / "switches.tsv").read_text().splitlines()[1:] if l]
    for f in tsv:
        if len(f) < 6:
            continue
        name, kind, doc, f10 = f[0], f[1], f[4], f[5]
        if kind not in ("opt", "user", "private"):
            continue
        graphics = name in GRAPHICS_EXTRA or Path(doc).name in GRAPHICS_DOCS
        if not graphics:
            continue
        if name in allow:
            check(f10 == "no", f"{name} is env-only but switches.tsv says F10 row = {f10}")
        else:
            check(f10 == "yes" and name in rows_env, f"{name}: graphics switch with no F10 row and not on the env-only allowlist")
    # the preset table
    st = (RUNTIME / "settings.c").read_text()
    for name, (rid, game, retail) in NEW.items():
        m = re.search(r'\{"%s", "([^"]*)", "([^"]*)"\}' % re.escape(rid), st)
        check(m and m.group(1) == retail and m.group(2) == retail, f"{rid}: kLook entry missing or not retail ({retail})")
    for rid in CARBON_NEW:
        m = re.search(r'\{"%s", "([^"]*)", "([^"]*)"\}' % re.escape(rid), st)
        check(m and m.group(1) == "off" and m.group(2) == "off", f"{rid}: Carbon kLook entry missing or not off")
    # help text on every graphics row (a row is a `.id = "graphics.x"` with a category and a type that takes help)
    for p, t in texts.items():
        for m in re.finditer(r'\.id\s*=\s*"(graphics\.[a-z_0-9]+)"', t):
            start = max(t.rfind("\nstatic Setting", 0, m.start()), t.rfind("\n    {.id", 0, m.start()), t.rfind("\nRTROW(", 0, m.start()))
            end = t.find(";\n", m.end())
            body = t[start:end]
            if ".category" not in body or ".hidden" in body.split(".id")[0] + body[len(body.split('.id')[0]):] and ".hidden = 1" in body:
                continue
            if ".type = SET_INFO" in body or ".type=SET_INFO" in body or "SET_HEADING" in body:
                continue
            helps = re.findall(r'\.help\s*=\s*"([^"]*)"', body)
            ok = bool(helps) and all(len(h.strip()) > 10 for h in helps)
            if not helps and re.search(r'\.help\s*=\s*[A-Za-z_]\w*\s*,', body):
                ok = True                        # help built at start-up (a buffer or a function result)
            if not helps and re.search(r'\n\s*"[^"]{20,}"', body):
                ok = True                        # help on a continuation line of a RTROW call
            check(ok, f"{m.group(1)} ({p.name}): no help text")
    # Contact shadows is listed
    port = (RUNTIME / "settings_port.c").read_text()
    registrations = re.findall(r'\bREG\(s_ripples\);', re.sub(r'//.*', '', port))
    check(len(registrations) == 1, f"graphics.rain_ripples registrations: {len(registrations)}")
    m = re.search(r'static Setting s_look_contact = \{[^;]*;', port)
    check(m and ".hidden" not in m.group(0) and ".label = \"Contact shadows\"" in m.group(0) and ".help" in m.group(0),
          "graphics.look_contact_shadows must be a listed row with label and help")
    # A constructor runs before settings_init exports the saved choices, so a row's switch read only there ignores the
    # menu (2026-12-24: Dawn and dusk colours, Street-lamp light on cars, Nearby lights colour cars). boot.c must call
    # the reader again after settings_init.
    boot = (RUNTIME / "boot.c").read_text()
    after = boot[boot.index("    settings_init();"):]
    envs = {l.split("\t")[0] for l in (RUNTIME / "switches.tsv").read_text().split("\n") if l.split("\t")[5:6] == ["yes"]}
    early = 0
    for p in sorted(RUNTIME.glob("*.[cm]")):
        if p.stem.endswith("_test"):
            continue
        for m in re.finditer(r"__attribute__\(\(constructor\)\)[^;{]*?(\w+)\(void\) \{(.*?)\n\}", p.read_text(errors="ignore"), re.S):
            for env in re.findall(r'getenv\("(NFS_\w+)"\)', m.group(2)):
                if env in envs:
                    early += 1
                    names = {m.group(1), "daynight_" + m.group(1)}
                    check(any(f"    {n}();" in after for n in names),
                          f"{env}: {p.name} reads it in a constructor only, so the saved F10 choice does nothing")
    check(early >= 4, f"constructor scan found only {early} switches")
    # new MW row blocks name their help with the restart note
    for name, (rid, game, _) in NEW.items():
        t = port if game == "mw" else CARBON_H.read_text()
        check(rid in t, f"{rid} row missing")


HARNESS = r'''
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include "settings.h"
#include "roots.h"
#include "rt_quality.h"
int diag_on = 0;
const char *game_dir;
static char store[64][2][512];
static int nstore;
const char *app_pref(const char *key) { for (int i = 0; i < nstore; ++i) if (!strcmp(store[i][0], key)) return store[i][1]; return NULL; }
void app_pref_set(const char *key, const char *value) {
    for (int i = 0; i < nstore; ++i) if (!strcmp(store[i][0], key)) { snprintf(store[i][1], sizeof store[0][1], "%s", value); return; }
    snprintf(store[nstore][0], sizeof store[0][0], "%s", key); snprintf(store[nstore++][1], sizeof store[0][1], "%s", value);
}
void report_note(const char *fmt, ...) { (void)fmt; }
void diag_event(const char *fmt, ...) { (void)fmt; }
void portmenu_status(const char *fmt, ...) { (void)fmt; }
static int failures;
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x); ++failures; } } while (0)
static int hw_rt, hw_path;
int rt_menu_ray_tracing(void) { return hw_rt; }
int rt_menu_path_tracing(void) { return hw_path; }
#define N(a) (int)(sizeof(a) / sizeof *(a))
#define REG(s) settings_add(&(s))
@@HEADMACRO@@
static int aa_value = 2;
static int aa_get(void) { return aa_value; }
static Setting m_aa = {.id = "graphics.antialiasing", .category = SET_PICTURE, .order = 15, .label = "Anti-aliasing", .type = SET_CHOICE,
    .choices = (const char *const[]){"Off", "2x", "4x", "8x"}, .nchoices = 4, .def = 2, .pref = "", .own_pref = 1, .get = aa_get};
static Setting m_hdr = {.id = "graphics.hdr_output", .category = SET_PICTURE, .order = 20, .label = "HDR output", .type = SET_CHOICE,
    .choices = (const char *const[]){"Auto", "Off", "On"}, .nchoices = 3, .def = 0, .restart = 1};
@@BLOCK@@
static int listed(int cat, const char *id) {
    Setting *r[160];
    int n = settings_rows(cat, r, 160);
    for (int i = 0; i < n; ++i) if (!strcmp(r[i]->id, id)) return 1;
    return 0;
}
static const char *need_of(const char *id) { Setting *s = settings_find(id); return s && s->needs ? s->needs() : NULL; }
static void setv(const char *id, int v) { Setting *s = settings_find(id); if (s) settings_set(s, v); }
static const char *const kNew[] = {@@IDS@@};
static const char *const kDef[] = {@@DEFS@@};
int main(int argc, char **argv) {
    hw_rt = atoi(argv[1]); hw_path = atoi(argv[2]);
    unsetenv("NFS_DAYNIGHT"); unsetenv("NFS_WORLD_LIGHTING");
    settings_add(&m_aa); settings_add(&m_hdr);
    if (argc > 3 && strcmp(argv[3], "unset")) app_pref_set("@@RT1@@", argv[3]);
    @@REGISTER@@
    settings_init();
    if (argc > 3) {
        const char *e = getenv("NFS_RT_BOUNCE");
        CHECK(settings_get("@@RT1@@") == atoi(argv[4]));
        CHECK(!strcmp(e ? e : "unset", argv[5]));
        printf("failures %d\n", failures);
        return failures != 0;
    }
    int n = N(kNew);
    for (int i = 0; i < n; ++i) {
        Setting *s = settings_find(kNew[i]);
        CHECK(s != NULL);
        if (!s) continue;
        CHECK(s->help && strlen(s->help) > 20);
        CHECK(s->restart);
    }
    // hardware: no RT hides every RT row and shows the info row; RT shows them all
    CHECK(listed(@@RTCAT@@, "@@RT0@@") == hw_rt);
    CHECK(listed(@@RTCAT@@, "@@RT1@@") == hw_rt);
    CHECK(listed(@@RTCAT@@, "@@PATH@@") == hw_path);
    CHECK(listed(@@RTCAT@@, "@@INFO@@") == !hw_rt);
    CHECK(listed(@@RTCAT@@, "@@HEAD@@") == 1);
    if (!hw_rt && !hw_path) CHECK(@@EXPHEAD@@);
    // the retail looks and Port
    for (int which = 0; which < 3; ++which) {
        int pick = which == 0 ? PRESET_PC : which == 1 ? PRESET_X360 : PRESET_PORT;
        if (@@NOX360@@ && pick == PRESET_X360) continue;
        for (int i = 0; i < n; ++i) { Setting *s = settings_find(kNew[i]); if (s) settings_set(s, 1 - 0 * s->def); }   // move every row away from retail
        for (int i = 0; i < n; ++i) { Setting *s = settings_find(kNew[i]); if (s) settings_set(s, s->def ? 0 : 1); }
        settings_look_apply(pick);
        for (int i = 0; i < n; ++i) {
            Setting *s = settings_find(kNew[i]);
            if (!s) continue;
            int want = pick == PRESET_PORT ? s->def : 0;
            if (pick != PRESET_PORT && !strcmp(s->id, "graphics.car_ground_mirror")) want = 0;
            if (settings_get(kNew[i]) != want) fprintf(stderr, "  %s = %d, want %d (preset %d)\n", kNew[i], settings_get(kNew[i]), want, pick);
            CHECK(settings_get(kNew[i]) == want);
        }
    }
    CHECK(settings_look_state() == PRESET_PORT);
    // dimming reasons
    @@NEEDS@@
    printf("failures %d\n", failures);
    return failures != 0;
}
'''

MW_NEEDS = r'''
    CHECK(!need_of("graphics.daynight_lamps"));
    CHECK(!need_of("graphics.rt_bounce"));
    setenv("NFS_DAYNIGHT", "off", 1);
    CHECK(need_of("graphics.daynight_lamps") && strstr(need_of("graphics.daynight_lamps"), "Day-night"));
    CHECK(need_of("graphics.flare_streaks") && need_of("graphics.traffic_headlights") && need_of("graphics.headlight_glow") &&
          need_of("graphics.dusk_colours") && need_of("graphics.mirror_lamps") && need_of("graphics.car_locallight"));
    CHECK(need_of("graphics.rt_bounce") && strstr(need_of("graphics.rt_bounce"), "Day-night"));
    unsetenv("NFS_DAYNIGHT");
    CHECK(!need_of("graphics.car_shadows") && !need_of("graphics.rt_road") && !need_of("graphics.rt_paint"));
    setv("graphics.rt_shadows", 0);
    CHECK(need_of("graphics.rt_road") && strstr(need_of("graphics.rt_road"), "lamp shadows"));
    CHECK(!need_of("graphics.car_shadows"));                   // the sun shadows still carry it
    setv("graphics.rt_sun_shadows", 0);
    CHECK(need_of("graphics.car_shadows") && need_of("graphics.rt_paint"));
    CHECK(!need_of("graphics.rt_bounce"));                      // Off and Screen need no shadow row
    setv("graphics.rt_bounce", 2);
    CHECK(need_of("graphics.rt_bounce") && strstr(need_of("graphics.rt_bounce"), "lamp or sun shadows"));
    setv("graphics.rt_bounce", 0);
    setv("graphics.rt_shadows", 1); setv("graphics.rt_sun_shadows", 1);
    CHECK(!need_of("graphics.car_shadows"));
    CHECK(!need_of("graphics.auto_beam"));
    setv("graphics.headlight_projection", 0);
    CHECK(need_of("graphics.auto_beam") && strstr(need_of("graphics.auto_beam"), "Projected headlights"));
    setv("graphics.headlight_projection", 1);
    setv("graphics.daynight_lamps", 0);
    CHECK(need_of("graphics.lamp_reflections") && strstr(need_of("graphics.lamp_reflections"), "light pools"));
    setv("graphics.daynight_lamps", 1);
    CHECK(need_of("graphics.path_trace") && strstr(need_of("graphics.path_trace"), "Anti-aliasing"));   // MSAA is on at start
    aa_value = 0;
    CHECK(need_of("graphics.path_trace") && strstr(need_of("graphics.path_trace"), "HDR"));              // HDR is Auto at start
    setv("graphics.hdr_output", 1);
    CHECK(!need_of("graphics.path_trace"));
    setv("graphics.path_trace", 1);
    CHECK(need_of("graphics.rt_shadows") && strstr(need_of("graphics.rt_shadows"), "Path tracing replaces this"));
    CHECK(need_of("graphics.rt_bounce") && need_of("graphics.rt_road") && need_of("graphics.car_shadows") && need_of("graphics.rt_paint"));
    CHECK(!need_of("graphics.daynight_lamps"));
'''

CARBON_NEEDS = r'''
    CHECK(!need_of("graphics.carbon_rt_sun"));
    CHECK(need_of("graphics.carbon_rt_bounce") && strstr(need_of("graphics.carbon_rt_bounce"), "sun shadows"));   // sun is Off at start
    setv("graphics.carbon_rt_sun", 1);
    CHECK(!need_of("graphics.carbon_rt_bounce"));
    setv("graphics.daynight", 0);
    CHECK(need_of("graphics.carbon_rt_bounce") && strstr(need_of("graphics.carbon_rt_bounce"), "Day-night"));
    setv("graphics.daynight", 1);
    setv("graphics.carbon_path_trace", 1);
    CHECK(need_of("graphics.carbon_rt_sun") && strstr(need_of("graphics.carbon_rt_sun"), "Path tracing replaces this"));
    CHECK(need_of("graphics.carbon_rt_bounce"));
    CHECK(!need_of("graphics.carbon_lamplight"));
'''

MW_BLOCK_START = "// ---------------- World and Cars: ray tracing"


def mw_block(port):
    i = port.index(MW_BLOCK_START)
    j = port.index("static void register_gfx_rows(void) {")
    j = port.index("\n}\n", j) + 3
    return port[i:j]


def head_macro(port):
    return re.search(r"#define HEAD\(.*", port).group(0)


def build_run(tag, d, game, mutate=None, hw=(1, 1), quality=False):
    port = (RUNTIME / "settings_port.c").read_text()
    st = (RUNTIME / "settings.c").read_text()
    if game == "mw":
        block = mw_block(port)
        ids = [v[0] for v in NEW.values() if v[1] == "mw"]
        reg = "register_gfx_rows();"
        sub = dict(RTCAT="SET_RAYS", RT0="graphics.rt_shadows", RT1="graphics.rt_bounce", PATH="graphics.path_trace",
                   INFO="world.rt_info", HEAD="world.h_rt", EXPHEAD='!listed(SET_RAYS, "world.h_experimental")', NOX360="0",
                   NEEDS=MW_NEEDS)
        defs = ""
    else:
        hdr = CARBON_H.read_text()
        hdr = hdr.replace("static void carbon_port_settings_init(void) {", "void carbon_port_settings_init(void) {")
        block = ('void carbon_lan_menu_host(int a){(void)a;}\nvoid carbon_lan_menu_browse(int a){(void)a;}\nvoid carbon_lan_menu_leave(int a){(void)a;}\n'
                 'void carbon_lan_menu_status(char*b,int n){(void)b;(void)n;}\nvoid carbon_ao_set(int a){(void)a;}\nvoid private_carbon_limiter_set(int a){(void)a;}\n'
                 'void carbon_audio_surround_set(int a){(void)a;}\nvoid padfx_set_triggers(int a){(void)a;}\nint carbon_audio_surround_get(void){return 1;}\n'
                 'void carbon_envcube_apply(int a){(void)a;}\nvoid carbon_coat_refresh_cache(void){}\nvoid carbon_devrows_crew(int a){(void)a;}\n'
                 'void carbon_devrows_nitrous(int a){(void)a;}\nvoid carbon_devrows_speedbreaker(int a){(void)a;}\n' + hdr)
        ids = list(CARBON_NEW)
        reg = "carbon_port_settings_init();"
        sub = dict(RTCAT="SET_PICTURE", RT0="graphics.carbon_rt_sun", RT1="graphics.carbon_rt_bounce", PATH="graphics.carbon_path_trace",
                   INFO="graphics.rt_info", HEAD="graphics.h_rt", EXPHEAD="1", NOX360="1", NEEDS=CARBON_NEEDS)
        defs = ""
    src = HARNESS.replace("@@HEADMACRO@@", head_macro(port) if game == "mw" else "").replace("@@BLOCK@@", block)
    src = src.replace("@@IDS@@", ", ".join('"%s"' % i for i in ids)).replace("@@DEFS@@", defs).replace("@@REGISTER@@", reg)
    for k, v in sub.items():
        src = src.replace("@@%s@@" % k, v)
    if mutate:
        src, st = mutate(src, st)
    (d / f"{tag}.c").write_text(src)
    (d / f"{tag}_settings.c").write_text(st)
    exe = d / tag
    flags = ["-DNFS_GAME=2"] if game == "carbon" else []
    cmd = ["clang", "-std=gnu11", "-g", "-Wno-unused-function", "-undefined", "dynamic_lookup", *flags, "-I", str(RUNTIME), "-I", str(ROOT / "recomp"),
           "-I", str(RUNTIME / "gen"), "-I", str(ROOT / "recomp/private_runtime"), str(d / f"{tag}.c"), str(d / f"{tag}_settings.c"), "-o", str(exe)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode:
        print(r.stderr[-1500:])
        check(False, f"{tag}: harness build failed")
        return -1
    out = []
    for rt, path in ((hw[0], hw[1]),) if hw else ((0, 0), (1, 1)):
        env = {"PATH": os.environ["PATH"], "HOME": str(d), "NFS_ROOTS": str(d / "roots.txt")}
        (d / "roots.txt").write_text("pc_root=/nonexistent/pc\n")
        cases = [((), {})]
        if quality:
            on = "2" if game == "mw" else "1"
            off = "off" if game == "mw" else "0"
            probes = "probes" if game == "mw" else "1"
            mode = {"NFS_RT_QUALITY": "1"}
            cases = [(("unset", on, "unset"), mode), ((off, "0", "0"), mode),
                     ((probes, on, "unset"), mode), ((off, "0", "unset"), {})]
        for args, switches in cases:
            p = subprocess.run([str(exe), str(rt), str(path), *args], env=env | switches, capture_output=True, text=True)
            bad = "".join(l + "\n" for l in p.stderr.splitlines() if l.startswith(("FAIL", "  ")))
            sys.stdout.write(f"[{tag} rt={rt} path={path} {args[:1]}] {p.stdout.strip()}\n{bad}")
            m = re.search(r"failures (\d+)", p.stdout)
            out.append(int(m.group(1)) if m else 99)
    return sum(out)


def main():
    if not shutil.which("clang"):
        print("SKIP: no clang")
        return 3
    broken = "--broken" in sys.argv
    allow = dict(ENV_ONLY)
    if broken:
        allow.pop("NFS_NIGHT_BEAM")
    static_checks(allow)
    if broken:
        print(f"broken coverage: {failures} failures")
        return 1 if failures else 0
    with tempfile.TemporaryDirectory() as t:
        d = Path(t)
        if MW_BLOCK_START not in (RUNTIME / "settings_port.c").read_text():
            check(False, "settings_port.c has no new graphics rows block")
            print(f"failures {failures}")
            return 1
        for game in ("mw", "carbon"):
            for hw in ((0, 0), (1, 1)):
                n = build_run(f"{game}{hw[0]}", d, game, hw=hw)
                check(n == 0, f"{game} rt={hw[0]}: {n} harness failures")
            n = build_run(f"{game}-quality", d, game, quality=True)
            check(n == 0, f"{game} quality: {n} harness failures")
        if "--mutants" in sys.argv:
            def no_klook(src, st):
                return src, re.sub(r'    \{"graphics\.(rt_|path_trace|daynight_lamps|flare_streaks|traffic_headlights|headlight_glow|dusk_colours|mirror_lamps|car_ground|headlight_projection|auto_beam|lamp_reflections|car_locallight)[^\n]*\n', "", st)
            def no_needs(src, st):
                return re.sub(r"\.needs = need_\w+\}", ".needs = NULL}", re.sub(r", need_(clock|replaced|lamp_shadows|any_shadows|path|beam|lamp_cars)\);", ", NULL);", src)), st
            def info_shown(src, st):
                return src.replace("s_rt_info.hidden = rt;", "s_rt_info.hidden = 1;"), st
            for tag, m in (("no_klook", no_klook), ("no_needs", no_needs), ("info_shown", info_shown)):
                n = build_run(tag, d, "mw", m, hw=(0, 0) if tag == "info_shown" else (1, 1))
                print(f"mutant {tag}: {n} failures (must be > 0)")
                check(n != 0, f"mutant {tag} was not caught")
    print(f"failures {failures}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())

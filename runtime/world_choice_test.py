"""Offline app bootstrap using the real bundle, manifest and Carbon feature selectors.

Retail opens 0/2 redirected files (forced overlay 2/2). Combined opens 2/2
and enables 4/4 coast features (omitted hook 0/2 and 0/4). Carbon keeps 2/2
profile files byte-identical (shared-profile mutation changes 1/2). Missing
and mismatched halves and a cross-profile manifest return 2 (unchecked
mutations return 0 and reach the boot fixture).
Coast left edge -0.485379 versus crossing control 1.089224.
The old Carbon export lacks the fog provider. A legacy prepared world still
launches with 3/4 features. A damaged new fog record returns 2.
"""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / "runtime"
CARBON = ROOT / "recomp/private_runtime"
TOKEN = "1234567890abcdef" * 2
TRACKS = ("TRACKS/L5RA.BUN", "TRACKS/STREAML5RA.BUN")
HUD = ("TRACKS/L5RA/MINI_MAP_CASINOTOWN_LOCKED.bin", "TRACKS/L5RA/MINI_MAP_CASINOTOWN_UNLOCKED.bin")

HARNESS = r'''
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "game_select.h"
#include "roots.h"
#include "world_choice.h"

const char *game_dir;
int carbon_gin_path(char *path, size_t size, uint32_t access, uint32_t disp) {
    (void)path; (void)size; (void)access; (void)disp;
    return 0;
}
static int file_flags(uint32_t a, uint32_t d) { (void)a; (void)d; return O_RDONLY; }
static void file_error(void) {}
#include "file_overlay.h"

static int carbon_minimap_mode(void) { MINIMAP }
static int carbon_c3fog_on(void) { C3_FOG }
typedef int Cpu;
static float route_scale = .25f;
static int carbon_route_initialized, diag_on;
#define MF32(addr) route_scale
#define diag_event(...) ((void)0)
static void no_op(Cpu *c) { (void)c; }
static void carbon_route_construct(Cpu *c, void (*original)(Cpu *)) { ROUTE_SCALE }

const char *userdata_dir(void) { USERDATA }
static void startup(void) { STARTUP }
int main(int argc, char **argv) {
    if (argc != 2) return 10;
    startup();
    game_dir = roots_exported() ? roots_get("pc_root") : argv[1];
    if (!game_dir) return 13;
    private_track_overlay_init();
    CarbonMapRect r = world_choice_map_rect();
    printf("rect=%.6f,%.6f,%.6f,%.6f\n", r.left, r.top, r.right, r.bottom);
    char profile_file[PATH_MAX];
    snprintf(profile_file, sizeof profile_file, "%s/registry.txt", userdata_dir());
    FILE *profile = fopen(profile_file, "wb");
    if (!profile) return 11;
    fputs("fixture settings", profile);
    fclose(profile);
    const char *names[] = {"TRACKS/L5RA.BUN", "TRACKS/STREAML5RA.BUN"};
    unsigned redirects = 0;
    for (unsigned i = 0; i < 2; ++i) {
        char path[PATH_MAX], bytes[64] = "";
        snprintf(path, sizeof path, "%s/%s", game_dir, names[i]);
        int result = private_track_overlay_path(path, sizeof path, 0x80000000u, 3);
        if (result < 0) return 12;
        FILE *file = fopen(path, "rb");
        if (!file) {
            printf("file%u=missing\n", i);
            continue;
        }
        fread(bytes, 1, sizeof bytes - 1, file);
        fclose(file);
        redirects += result > 0;
        printf("file%u=%s\n", i, bytes);
    }
    Cpu c = 0;
    carbon_route_construct(&c, no_op);
    printf("redirects=%u\nuserdata=%s\npc=%s\nfeatures=%d%d%d%d\n",
           redirects, userdata_dir(), roots_get("pc_root") ?: "", redirects == 2,
           route_scale == 1.f, carbon_minimap_mode() == 2, carbon_c3fog_on());
    return 0;
}
'''


def body(source, name):
    match = re.search(r"(?:^|\n)[^\n;]*\b" + name + r"\([^;]*?\)\s*\{", source)
    start = end = match.end()
    depth = 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end - 1]


def changed(source, original, replacement):
    assert source.count(original) == 1, original
    return source.replace(original, replacement)


def compile_fixture(tmp, variant):
    boot = (RUNTIME / "boot.c").read_text()
    hook = "if (world_choice_init() < 0) exit(2);"
    app = body((RUNTIME / "app.m").read_text(), "app_start")
    assert app.index("pub_update_launch(&argc") < app.index("profile_lock();") < app.index(hook) < app.index("roots_exported()")
    startup = next(line for line in app.splitlines(keepends=True) if hook in line)
    userdata = body(boot, "userdata_dir")
    choice = (RUNTIME / "world_choice.m").read_text()
    if variant == "no-hook":
        startup = changed(startup, hook, "")
    elif variant == "shared-profile":
        userdata = changed(userdata, "if (!profile) profile = \"Carbon\";", 'profile = "Carbon";')
    elif variant == "unchecked-digest":
        choice = changed(choice, "file && matches_digest(file, files[@(names[i])])", "1")
    elif variant == "unchecked-profile":
        choice = changed(choice, ' || strcmp(profile, "Combined")', "")
    src = tmp / (variant + ".c")
    source = HARNESS.replace("USERDATA", userdata).replace("STARTUP", startup)
    for marker, name, header in (
        ("MINIMAP", "carbon_minimap_mode", "carbon_minimap.h"),
        ("C3_FOG", "carbon_c3fog_on", "carbon_c3fog.h"),
        ("ROUTE_SCALE", "carbon_route_construct", "carbon_route.h"),
    ):
        part = body((CARBON / header).read_text(), name)
        if marker == "ROUTE_SCALE":
            part = part.split('    const char *probe =', 1)[0]
        source = changed(source, "{ " + marker + " }", "{" + part + "}")
    src.write_text(source)
    launcher = tmp / (variant + ".m")
    launcher.write_text(choice)
    binary = tmp / variant
    subprocess.run(["clang", "-Wall", "-Wextra", "-Werror", "-Wno-unused-function",
                    "-Wno-deprecated-declarations", "-DNFS_GAME=2", "-DNFS_PUBLIC=1", "-fobjc-arc",
                    "-include", str(RUNTIME / "game_select.h"),
                    "-I", str(RUNTIME), "-I", str(CARBON), str(src), str(launcher),
                    "-framework", "Foundation", "-o", str(binary)], check=True)
    return binary


def bundle(tmp, binary, name, combined=True):
    app = tmp / (name + ".app")
    exe = app / "Contents/MacOS/Launch"
    exe.parent.mkdir(parents=True)
    shutil.copy2(binary, exe)
    info = dict(CFBundleExecutable="Launch", CFBundleIdentifier="org.example.world-launch",
                CFBundlePackageType="APPL")
    if combined:
        info.update(NFSInstanceID=TOKEN, NFSProfile="Combined")
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True)
    subprocess.run(["codesign", "--verify", "--strict", str(app)], check=True)
    return exe


def launch(exe, game, home, **overrides):
    env = dict(PATH=os.environ["PATH"], HOME=str(home), **overrides)
    result = subprocess.run([str(exe), str(game)], env=env, capture_output=True, text=True, timeout=20)
    values = dict(line.split("=", 1) for line in result.stdout.splitlines())
    return result, values


def main():
    if not (CARBON / "file_overlay.h").is_file():
        print("SKIP: Carbon runtime sources absent")
        return 3
    assert (CARBON / "carbon_c3fog.h").is_file(), "Combined Carbon export is missing the coast fog provider"
    with tempfile.TemporaryDirectory(prefix="combp2_") as scratch:
        tmp = Path(scratch).resolve()
        good = compile_fixture(tmp, "good")
        retail = bundle(tmp, good, "Retail", combined=False)
        combined = bundle(tmp, good, "Combined")
        mutants = {name: bundle(tmp, compile_fixture(tmp, name), name) for name in
                   ("no-hook", "shared-profile", "unchecked-digest", "unchecked-profile")}
        home = tmp / "home"
        data = home / "Library/Application Support/NFSMW-port"
        standalone = data / "Carbon"
        profile = data / "Combined"
        standalone.mkdir(parents=True)
        profile.mkdir()
        (standalone / "roots.txt").write_text("pc_root=/standalone/carbon\n")
        (standalone / "registry.txt").write_bytes(b"fixture settings")
        game, world = tmp / "retail", tmp / "generation/combined"
        for root, names, label in ((game, TRACKS, "retail"), (world, TRACKS + HUD, "combined")):
            for i, name in enumerate(names):
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(f"{label}-{i}")
        marker = world / ".setup-combined.json"
        record = {
            "key": "1" * 64,
            "files": {name: hashlib.sha256((world / name).read_bytes()).hexdigest() for name in TRACKS + HUD},
        }
        profile_values = [.125, .25, .375, .5, .625, .75, 2., .25, .5, 1., -.25]
        fog = {"profiles": [profile_values] * 4, "optics": [.015625, .125, .0625, .125, 1024.]}
        prepared = {**record, "schema": 2, "c3_fog": fog}
        marker.write_text(json.dumps(prepared))
        manifest = profile / "roots.txt"
        content = f"pc_root={game}\ninstance_id={TOKEN}\nprofile=Combined\ncombined_root={world}\n"
        manifest.write_text(content)

        def start(exe, **env):
            result, values = launch(exe, game, home, **env)
            assert result.returncode == 0, (result.returncode, result.stderr, values)
            return values

        old = start(retail)
        assert (old["redirects"], old["file0"], old["file1"]) == ("0", "retail-0", "retail-1"), old
        assert old["pc"] == "/standalone/carbon" and old["userdata"] == str(standalone), old
        forced = start(retail, NFS_CARBON_TRACK_OVERLAY=str(world))
        assert forced["redirects"] == "2" and forced["features"] == "1001", forced

        (standalone / "registry.txt").write_bytes(b"standalone settings")
        snapshot = {p.name: p.read_bytes() for p in standalone.iterdir()}
        value = start(combined)
        assert value["rect"] == "1.089224,-0.145744,2.146261,0.911293"
        calibration = world / "calibration.json"
        for shift, rect in (([5056, -1728], "-0.485379,0.656796,0.571658,1.713833"),
                            ([0, 8192], value["rect"])):
            calibration.write_text(json.dumps({"layout": "shared", "shift_physics_xz": shift}))
            assert start(combined)["rect"] == rect
        calibration.unlink()
        assert (value["redirects"], value["file0"], value["file1"]) == ("2", "combined-0", "combined-1"), value
        assert value["features"] == "1111" and value["pc"] == str(game) and value["userdata"] == str(profile), value
        assert (profile / "registry.txt").read_bytes() == b"fixture settings"
        assert snapshot == {p.name: p.read_bytes() for p in standalone.iterdir()}
        forced_off = start(combined, NFS_CARBON_TRACK_OVERLAY=str(game), NFS_CARBON_ROUTE_SCALE="0",
                           NFS_CARBON_MINIMAP="off", NFS_CARBON_C3_FOG="off")
        assert forced_off["file0"] == "combined-0" and forced_off["features"] == "1111", forced_off
        omitted = start(mutants["no-hook"])
        assert omitted["redirects"] == "0" and omitted["features"] == "0000", omitted
        start(mutants["shared-profile"])
        assert sum((standalone / file).read_bytes() == original for file, original in snapshot.items()) == 1

        def refused(reason, **env):
            result, values = launch(combined, game, home, **env)
            assert result.returncode == 2 and not values and reason in result.stderr, (result.stderr, values)

        marker.write_text(json.dumps(record))
        assert start(combined)["features"] == "1110"
        assert start(retail, NFS_CARBON_TRACK_OVERLAY=str(world))["features"] == "1000"
        marker.write_text(json.dumps({**record, "schema": 2}))
        refused("invalid Combined fog inputs")
        for invalid in ([], [False, *profile_values[1:]], [*profile_values[:6], 0, *profile_values[7:]]):
            invalid_fog = {**fog, "profiles": [invalid, *fog["profiles"][1:]]}
            marker.write_text(json.dumps({**prepared, "c3_fog": invalid_fog}))
            refused("invalid Combined fog inputs")
        marker.write_text(json.dumps(prepared))

        for name in TRACKS + HUD:
            path = world / name
            original = path.read_bytes()
            path.write_bytes(original[::-1])  # Wrong content with the correct size.
            refused(name)
            if name in TRACKS:
                assert start(mutants["unchecked-digest"])["redirects"] == "2"
            path.unlink()
            refused(name)
            path.write_bytes(original)
        # Use a complete retail pair to show that a missing prepared pair can
        # fall through to retail when both admission and activation are absent.
        missing = world / TRACKS[1]
        missing.unlink()
        assert start(mutants["no-hook"])["file1"] == "retail-1"
        missing.write_text("combined-1")

        carbon_manifest = standalone / "roots.txt"
        original = carbon_manifest.read_text()
        carbon_manifest.write_text(content.replace("profile=Combined", "profile=Carbon"))
        refused("does not match", NFS_ROOTS=str(carbon_manifest))
        assert start(mutants["unchecked-profile"], NFS_ROOTS=str(carbon_manifest))["features"] == "1111"
        carbon_manifest.write_text(original)
        manifest.write_text(content.replace(TOKEN, "f" * 32))
        refused("does not match")
        manifest.write_text(content)
        user = tmp / "userdata"
        (user / "Combined").mkdir(parents=True)
        (user / "Combined/roots.txt").write_text(content)
        assert start(combined, BOOT_USERDATA=str(user))["userdata"] == str(user / "Combined")
        fifo = tmp / "roots.fifo"
        os.mkfifo(fifo)
        refused("manifest missing or unreadable", NFS_ROOTS=str(fifo))
        exported = bundle(tmp, good, "Export")
        resources = exported.parents[1] / "Resources/AllInOne"
        resources.mkdir(parents=True)
        shutil.copytree(world, resources / "combined")
        shutil.copytree(game, resources / "pc")
        (resources / "roots.txt").write_text(content.replace(str(world), "combined").replace(str(game), "pc"))
        moved = tmp / "Moved.app"
        exported.parents[2].rename(moved)
        exported = moved / "Contents/MacOS/Launch"
        assert start(exported, NFS_ROOTS=str(fifo))["features"] == "1111"
        profile.rename(data / "saved-combined")
        profile.symlink_to(standalone, target_is_directory=True)
        refused("own directory", NFS_ROOTS=str(data / "saved-combined/roots.txt"))
        print("WORLD CHOICE retail=0/2 forced=2/2 combined=2/2 omitted=0/2 features=4/4 omitted=0/4")
        print("WORLD CHOICE standalone=2/2 shared=1/2 missing=4/4 mismatch=4/4 cross-profile=exit2 controls=exit0")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

"""Prepare the crossing world, shared atlas and gameplay as one checked unit.

Converters run in isolated Python processes. Their output and retained cache
must be outside every checkout and both read-only PC folders. Publication only
follows the serialized checks; this module does not install or launch an app.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile

MODE = {"schema": 2, "zones": False, "shift": (5056, -1728),
        "street_lamps": True, "layout": "shared"}
# Full Combined install reference: wall time, then installed profile plus app.
REFERENCE_INSTALL_SECONDS = 720
REFERENCE_INSTALL_BYTES = 6_500_000_000 + 33_255_424
MARKER = ".setup-combined.json"
ROUTES = {"coast": (5056, -1728), "old-bridge": (0, 8192)}


def _mode():
    # Do not relocate existing careers on an ordinary setup run.
    route = os.environ.get("NFS_COMBINED_ROUTE", "coast")
    if route not in ROUTES:
        raise _error("NFS_COMBINED_ROUTE must be coast or old-bridge")
    return dict(MODE, shift=ROUTES[route])

REQUIRED = ("TRACKS/L5RA.BUN", "TRACKS/STREAML5RA.BUN",
            "TRACKS/L5RA/MINI_MAP_CASINOTOWN_LOCKED.bin",
            "TRACKS/L5RA/MINI_MAP_CASINOTOWN_UNLOCKED.bin",
            "TRACKS/L5RA/TrackMaps.bin", "TRACKS/L2RA/TrackMaps.bin",
            "GLOBAL/ATTRIBUTES.BIN", "GLOBAL/gameplay.bin", "GLOBAL/gameplay.LZC",
            "proof.json", "calibration.json")
# The world tools also reach these Setup modules through car_convert, x360_tex
# and texture_compare. Setup release versions and update code are independent.
SETUP_CONVERTER_INPUTS = ("combined_world.py", "input_paths.py", "car_texture_namespace.py",
                          "car_convert.py", "xdvdfs.py", "huff.py")

# Use the converters' parsers, without leaking their absolute imports into Setup.
INPUT_CHECK = """
import sys
from pathlib import Path
sys.dont_write_bytecode = True
sys.path[:0] = [sys.argv[1], str(Path(sys.argv[1]).parent), str(Path(sys.argv[1]).parents[1]/'tools')]
from formats import TrackIndex
for root, base in zip(sys.argv[2:], ('L2RA', 'L5RA')):
    paths = {p.name.upper(): p for p in Path(root).iterdir()}
    assert paths[base+'.BUN'].stat().st_size <= 8 << 20, 'track index exceeds size budget'
    raw = paths[base+'.BUN'].read_bytes()
    index = TrackIndex(raw)
    index.validate(paths['STREAM'+base+'.BUN'].stat().st_size)
    assert index.encode() == raw, 'index round trip differs'
    assert index.sections, 'empty world index'
"""

OUTPUT_CHECK = """
import sys, struct
from pathlib import Path
sys.dont_write_bytecode = True
sys.path[:0] = [sys.argv[1], str(Path(sys.argv[1]).parent), str(Path(sys.argv[1]).parents[1]/'tools')]
import c1_world, minimap, gameplay, worldmap_pack
from formats import FormatError
out, mw, carbon = map(Path, sys.argv[2:5])
physics = tuple(map(float, sys.argv[5:]))
path = out/'GLOBAL/gameplay.bin'
try:
    c1_world.require_current(out)
    shift = gameplay.world_shift(path)
    assert shift == (physics[1], -physics[0]), 'world proof does not describe the selected shift'
    c1_world.check(out, mw/'TRACKS', carbon/'TRACKS', shift=physics, street_lamps=True)
except (FormatError, AssertionError) as error:
    sys.exit(str(error))
assert minimap.check(out)['layout'] == 'shared'
worldmap_pack.check(mw, carbon, out)
raw = path.read_bytes()
assert path.with_suffix('.LZC').read_bytes() == gameplay.startup_companion(raw)
source = gameplay.Pack((mw/'GLOBAL/gameplay.bin').read_bytes()).core(False)
actual = gameplay.Pack(raw).core(True)
records = source.triggers()
assert len(records) == 54
for _, before in records:
    after = actual.collections[before.key]
    old = next(f[3] for f in before.fields if f[0] == gameplay.POSITION)
    new = next(f[3] for f in after.fields if f[0] == gameplay.POSITION)
    x, y, z = struct.unpack('<3f', old)
    assert new == struct.pack('<3f', x+shift[0], y+shift[1], z), 'trigger position shift missing'
print('combined serialized proof: 54/54 shifted triggers; world, shared atlas and world-map textures checked')
"""


def _error(message):
    from .backend import SetupError
    return SetupError("COMBINED_PREPARATION: " + message)


def _run(argv):
    # Keep converter output bounded even when no Setup runner/log is supplied.
    with tempfile.TemporaryFile() as log:
        result = subprocess.run([str(a) for a in argv], stdout=log, stderr=log)
        if result.returncode:
            log.seek(0, os.SEEK_END)
            log.seek(max(0, log.tell()-4000))
            raise _error(log.read().decode(errors="replace"))


STEPS = 5  # build, gameplay, map, verify, copy; a cache hit starts at the last one


def _step(events, stage_id, title, done):
    """Name the running step and where it sits in the five; no-op without an events sink."""
    if events is not None:
        events.current = stage_id
        events.emit("stage", id=stage_id, title=title)
        events.progress(done, STEPS)


def _python(code, converter, *args):
    return [sys.executable, "-I", "-B", "-c", code, converter, *args]


def _safe(path, inputs, source):
    from . import backend as b
    path = Path(path).absolute()
    if any(b.overlaps(path, root) for root in (*inputs, source)):
        raise _error("output/cache overlaps a checkout or PC folder")
    if any((p / ".git").exists() for p in (path, *path.parents)):
        raise _error("output/cache must be outside every checkout")
    # Refuse symlink parents rather than resolving an output into another tree.
    if any(p.is_symlink() for p in (path, *path.parents)):
        raise _error("output/cache must not use symbolic links")
    return path


def _canonical_root(root):
    """Converters use canonical nested names; validate before creating output."""
    from .backend import case_child
    if not root or not Path(root).is_dir():
        raise _error("both installed PC folders are required")
    root = Path(root).resolve()
    tracks, global_ = (case_child(root, name) for name in ("TRACKS", "GLOBAL"))
    if not tracks.is_dir() or not global_.is_dir():
        raise _error("both TRACKS and GLOBAL directories are required")
    for name in ("gameplay.bin", "attributes.bin"):
        if not case_child(global_, name).is_file():
            raise _error(f"missing input file {name}")
    return root


def _fog_inputs(mw, source):
    """Read the treatment-on lighting records and WORLD optics from MW PC v1.3."""
    from .backend import case_child

    def floats(stream, offset, count):
        stream.seek(offset)
        return list(struct.unpack(f"<{count}f", stream.read(4 * count)))

    # Sunny high/low, then overcast high/low: layout, scatter and falloff offsets.
    records = ((0x16560, 0x5DF74, 0x5DF5C), (0x16760, 0x5E0B4, 0x5E09C),
               (0x16460, 0x5DED4, 0x5DEBC), (0x165E0, 0x5DFC4, 0x5DFAC))
    attributes = case_child(case_child(mw, "GLOBAL"), "ATTRIBUTES.BIN")
    try:
        profiles = []
        with attributes.open("rb") as stream:
            for layout, scatter, falloff in records:
                haze = floats(stream, layout + 0x30, 3)
                sky = floats(stream, layout + 0x70, 3)
                distance, haze_scale, sky_scale = floats(stream, layout + 0x50, 3)
                [light] = floats(stream, scatter, 1)
                [phase] = floats(stream, falloff, 1)
                if (not all(0 <= v <= 1 for v in haze + sky)
                        or any(h + s < 1e-6 for h, s in zip(haze, sky))
                        or not 1e-4 <= distance <= 1e4
                        or not all(0 <= v <= 100 for v in (haze_scale, sky_scale, light))
                        or not -1 <= phase <= 1):
                    raise _error("invalid fog profile in Most Wanted GLOBAL/ATTRIBUTES.BIN")
                profiles.append(haze + sky + [distance, haze_scale, sky_scale, light, phase])
    except (OSError, struct.error) as error:
        raise _error("cannot read fog profiles from Most Wanted GLOBAL/ATTRIBUTES.BIN") from error

    # The verified executable's scattering coefficients and vertex shader distance cap.
    exe = case_child(mw, "speed.exe")
    if not exe.is_file():
        raise _error("missing Most Wanted speed.exe for fog optics")
    spec = importlib.util.spec_from_file_location("_combined_exe_fingerprint", source / "recomp/exe_fingerprint.py")
    pe = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(pe)
    try:
        data = exe.read_bytes()
        _, sections = pe._parse(data)

        def values(rva, count):
            blob = pe._region(data, sections, rva, 4 * count)
            if blob is None:
                raise ValueError("fog optics outside the executable image")
            return struct.unpack(f"<{count}f", blob)

        beta_min, beta_max = values(0x501938, 2)
        mie_phase, rayleigh_phase = values(0x4AFB58, 2)
        [distance_cap] = values(0x5CC9BC, 1)  # WORLD vertex shader in the PE resources
    except (OSError, ValueError, struct.error) as error:
        raise _error("cannot read fog optics from Most Wanted speed.exe") from error
    if (not 1e-8 <= beta_min <= beta_max <= 1
            or not all(0 < v <= 1 for v in (mie_phase, rayleigh_phase))
            or not 1 <= distance_cap <= 1e6):
        raise _error("invalid fog optics in Most Wanted speed.exe")
    return {"profiles": profiles, "optics": [beta_min, beta_max, mie_phase, rayleigh_phase, distance_cap]}


def preflight(mw, carbon, source):
    """Validate both indexes against their streams before claiming any folders."""
    from . import backend as b
    mw, carbon = _canonical_root(mw), _canonical_root(carbon)
    _run(_python(INPUT_CHECK, source / "tools_snapshot/worldmerge",
                 b.case_child(mw, "TRACKS"), b.case_child(carbon, "TRACKS")))
    return mw, carbon


def required_bytes(mw, carbon):
    """Conservative space per complete output, including atlas/check witnesses.

    Three times the input track/global bytes covers prepared world copies and
    intermediate worlds used by the serialized checks; allow atlas space too.
    """
    from .backend import case_child
    total = 0
    for root in (mw, carbon):
        for name in ("TRACKS", "GLOBAL"):
            total += sum(p.stat().st_size for p in case_child(root, name).rglob("*") if p.is_file())
    return total * 3 + 256 * 1024**2


def _identity(mw, carbon, source, mode=None):
    from . import backend as b
    # Include transitive converter helpers too; no mtime/size-only shortcuts.
    files = {}
    helpers = source / "tools/setup_kit"
    for p in (*sorted((source / "tools_snapshot").rglob("*.py")),
              *(helpers / name for name in SETUP_CONVERTER_INPUTS)):
        if p.is_symlink():
            raise _error("converter source is a symbolic link")
        if p.is_file():
            files[str(p.relative_to(source))] = b.sha_file(p)
    for name in ("runtime/huff.h", "recomp/exe_fingerprint.py"):
        path = source / name
        if path.is_file():
            if path.is_symlink():
                raise _error("converter source is a symbolic link")
            files[name] = b.sha_file(path)
    # The converter also uses the authored tunnel lights when this archive is present.
    aux = source.parent / "x360/files/TRACKS/STREAML2RA_PERM.BUN"
    return {"mode": dict(MODE if mode is None else mode), "mw": b.digest_tree(mw), "carbon": b.digest_tree(carbon),
            "sources": files, "tunnel_lights": b.sha_file(aux) if aux.is_file() else None}


def _snapshot(root):
    from . import backend as b
    if root.is_symlink() or any(p.is_symlink() for p in root.rglob("*")):
        raise _error("prepared output contains a symbolic link")
    if any(not (root / p).is_file() or not (root / p).stat().st_size for p in REQUIRED):
        raise _error("converter did not produce the complete world/atlas/gameplay set")
    return {str(p.relative_to(root)): b.sha_file(p) for p in sorted(root.rglob("*"))
            if p.is_file() and p != root / MARKER}


def _matches(root, key, fog):
    from .backend import SetupError
    try:
        record = json.loads((root / MARKER).read_text())
        return (record["key"] == key and record["schema"] == MODE["schema"]
                and json.dumps(record["c3_fog"], sort_keys=True) == json.dumps(fog, sort_keys=True)
                and record["files"] == _snapshot(root))
    except (OSError, ValueError, KeyError, TypeError, SetupError):
        return False


def _input_view(root, view):
    """Canonical read-only aliases, outside the input, for Windows spellings."""
    from .backend import case_child
    view.mkdir()
    for directory in ("TRACKS", "GLOBAL"):
        target = view / directory
        target.mkdir()
        actual = case_child(root, directory)
        for p in actual.iterdir():
            name = p.name
            if directory == "GLOBAL" and name.lower() in ("gameplay.bin", "attributes.bin"):
                name = name.lower()
            if directory == "TRACKS" and p.name.upper() in ("L2RA.BUN", "STREAML2RA.BUN", "L5RA.BUN", "STREAML5RA.BUN"):
                name = p.name.upper()
            (target / name).symlink_to(p)


def prepare(mw, carbon, output, cache, source, run=None, retained=None, events=None, stage_id="pc"):
    """Return {key, reused, root}; a cache hit invokes zero converters.

    Both folders have already passed Setup's executable validation. Index/stream
    extents are checked before any staging. Cache entries carry byte digests and
    are published atomically only after all three serialized checks pass. A
    previously installed world can supply the same verified bytes if the cache
    was cleared.

    events (backend.Events) gets a named step with done/5 progress under stage_id, so the window shows movement.
    """
    from . import backend as b
    from .install import exchange, rename_new
    source = Path(source).resolve()
    mw, carbon = preflight(mw, carbon, source)
    output, cache = (_safe(p, (mw, carbon), source) for p in (output, cache))
    if b.overlaps(output, cache):
        raise _error("staging and retained output overlap")
    converter = source / "tools_snapshot/worldmerge"
    mode = _mode()
    identity = _identity(mw, carbon, source, mode)
    key = hashlib.sha256(json.dumps(identity, sort_keys=True).encode()).hexdigest()
    fog = _fog_inputs(mw, source)
    run = run or _run
    cache.mkdir(parents=True, exist_ok=True)
    if (cache / "prepare.lock").is_symlink():
        raise _error("cache lock must not be a symbolic link")
    with b.exclusive(cache / "prepare.lock"):
        entry = cache / key
        reused = _matches(entry, key, fog)
        if not reused and retained is not None and _matches(retained, key, fog):
            entry, reused = retained, True
        if not reused:
            b.remove(entry)
            with tempfile.TemporaryDirectory(prefix=".combined-", dir=cache) as temporary:
                scratch = Path(temporary)
                smw, sc = scratch / "mw", scratch / "carbon"
                _input_view(mw, smw)
                _input_view(carbon, sc)
                world = scratch / "world"
                def convert(name, *args):
                    _step(events, stage_id, titles[name], steps[name])
                    run([sys.executable, "-I", "-B", converter / name, *args])
                titles = {"c1_world.py": "Building the joined world", "gameplay.py": "Joining gameplay",
                          "minimap.py": "Drawing the map"}
                steps = {name: i for i, name in enumerate(titles)}
                shift = tuple(map(str, mode["shift"]))
                convert("c1_world.py", "--mw-root", smw / "TRACKS", "--carbon-root", sc / "TRACKS",
                        "--shift", *shift, "--street-lamps", "--out", world)
                convert("gameplay.py", "--mw", smw / "GLOBAL/gameplay.bin", "--carbon", sc / "GLOBAL/gameplay.bin",
                        "--out", world / "GLOBAL/gameplay.bin")
                convert("minimap.py", "--mw", smw, "--carbon", sc, "--layout", mode["layout"],
                        "--world", world / "TRACKS", "--out", world)
                run([sys.executable, "-I", "-B", converter / "worldmap_pack.py",
                     "--mw", smw, "--carbon", sc, "--out", world])
                _step(events, stage_id, "Verifying the world", 3)
                run(_python(OUTPUT_CHECK, converter, world, smw, sc, *shift))
                files = _snapshot(world)
                if _identity(mw, carbon, source, mode) != identity:
                    raise _error("PC inputs or converter sources changed during preparation")
                record = {"key": key, "schema": MODE["schema"], "files": files, "c3_fog": fog}
                (world / MARKER).write_text(json.dumps(record, sort_keys=True)+"\n")
                world.rename(entry)
        _step(events, stage_id, "Using the saved world" if reused else "Copying game files", 4)
        if output.exists():
            if _matches(output, key, fog):
                if reused and _identity(mw, carbon, source, mode) != identity:
                    raise _error("PC inputs or converter sources changed during reuse")
                return {"key": key, "reused": reused, "root": output}
            if (output / MARKER).is_symlink() or not (output / MARKER).is_file():
                raise _error("staging output already exists and is not a prepared world")
        output.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=".combined-stage-", dir=output.parent) as temporary:
            pending = Path(temporary)
            shutil.copytree(entry, pending, dirs_exist_ok=True)
            if not _matches(pending, key, fog):
                raise _error("retained output changed while staging")
            if reused and _identity(mw, carbon, source, mode) != identity:
                raise _error("PC inputs or converter sources changed during reuse")
            if output.exists():
                exchange(pending, output)
            else:
                rename_new(pending, output)
        return {"key": key, "reused": reused, "root": output}

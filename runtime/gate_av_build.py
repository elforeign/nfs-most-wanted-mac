"""Build and restore the gate's host audio and media artifacts."""

import fcntl
from functools import lru_cache
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'recomp'))
from build_inputs import digest, fingerprint, quoted_inputs

AUDIO = Path('host/audio/build')
MEDIA = Path('media/mediatest')
FFMPEG = Path('third_party/ffmpeg')
SCRIPTS = (Path('host/audio/build.sh'), Path('media/build.sh'))
MODE = 'host-audio-tests and mediatest'
REQUIRED = (AUDIO / 'libhostaudio.a', AUDIO / 'libmedia.a', AUDIO / 'dstest', MEDIA)
SOURCE_SUFFIXES = {'.c', '.cc', '.cpp', '.h', '.hpp', '.inc', '.m', '.mm', '.sh'}
SEARCH_ENV = ('CPATH', 'C_INCLUDE_PATH', 'CPLUS_INCLUDE_PATH', 'LIBRARY_PATH', 'COMPILER_PATH')


def source_files(root):
    sources = [root / 'runtime/audio_limiter.c']
    for folder in (AUDIO.parent, MEDIA.parent):
        sources.extend(p for p in (root / folder).rglob('*')
                       if p.suffix in SOURCE_SUFFIXES and not p.is_relative_to(root / AUDIO))
    sources = quoted_inputs(root, sources, (root / 'recomp', root / AUDIO.parent, root / MEDIA.parent))
    sources.append(root / 'recomp/out/speed_55.c')  # The guest limiter fixture extracts a function from it.
    sources.extend((root / FFMPEG / 'include').rglob('*'))
    sources.extend((root / FFMPEG / 'lib').glob('*.a'))
    return {p.relative_to(root): digest(p) for p in sorted(set(sources)) if p.is_file()}


def tree_key(directory):
    """Hash search paths, following directory aliases only once."""
    pending = [os.path.realpath(directory)]
    seen = set()
    records = []
    while pending:
        path = pending.pop()
        if path in seen:
            continue
        seen.add(path)
        if os.path.isdir(path):
            with os.scandir(path) as files:
                for f in files:
                    if f.is_symlink():
                        records.append((f.path, os.readlink(f.path)))
                        pending.append(os.path.realpath(f.path))
                    else:
                        pending.append(f.path)
        elif os.path.isfile(path):
            records.append((path, digest(path)))
    return fingerprint(sorted(records))


def toolchain_key(root):
    def query(*args):
        return subprocess.check_output(args, cwd=root, text=True).strip()

    file_digest = lru_cache(maxsize=None)(digest)
    tools = {}
    for name in ('clang', 'clang++', 'ar', 'ld'):
        invoked = shutil.which(name)
        selected = query('xcrun', '--find', name)
        paths = [os.path.realpath(path) for path in (invoked, selected) if path]
        tools[name] = [(path, file_digest(path)) for path in paths]
    sdk = os.environ.get('SDKROOT')
    if not sdk or sdk == '/' or not Path(sdk).is_absolute() or not Path(sdk).is_dir():
        sdk = query('xcrun', '--show-sdk-path')
    settings = ('DEVELOPER_DIR', 'TOOLCHAINS', 'SDKROOT', 'MACOSX_DEPLOYMENT_TARGET',
                'CCC_OVERRIDE_OPTIONS', 'RC_DEBUG_OPTIONS', 'SOURCE_DATE_EPOCH',
                'BOOT_DIAG', 'NFS_DSOUND_LOG', *SEARCH_ENV)
    env = {name: value for name, value in os.environ.items()
           if name in settings or name.startswith(('NFS_AUDIO', 'DSTEST_'))}
    # Header and library bytes also cover repairs made in place to an SDK or toolchain.
    search = [sdk, query('clang', '-print-resource-dir'), query('clang++', '-print-resource-dir'),
              str(Path(query('xcrun', '--find', 'clang')).parent.parent / 'include'),
              '/usr/local/include', '/usr/local/lib']
    for name in SEARCH_ENV:
        if name in env:
            search.extend(filter(None, env[name].split(os.pathsep)))
    # Clang runs from host/audio and media. Relative search paths have two bases.
    search_dirs = {root / folder / path for path in search for folder in (AUDIO.parent, MEDIA.parent)}
    trees = {str(path): tree_key(path) for path in sorted(search_dirs) if path.is_dir()}
    return [tools, query('clang', '--version'), query('clang++', '--version'), sdk, trees, env, sys.version]


def file_record(path):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode):
        raise ValueError(f'expected regular artifact: {path}')
    return [stat.S_IMODE(info.st_mode), digest(path)]


def artifacts(directory):
    for name in REQUIRED:
        path = directory / name
        if path.stat().st_size == 0 or (name in (AUDIO / 'dstest', MEDIA) and not os.access(path, os.X_OK)):
            raise ValueError(f'incomplete build output: {path}')
    output = {}
    for path in sorted((directory / AUDIO).rglob('*')) + [directory / MEDIA]:
        if path.is_symlink() or not path.is_dir():
            output[str(path.relative_to(directory))] = file_record(path)
    return output


def verified(entry):
    try:
        if entry.is_symlink() or (entry / AUDIO).is_symlink():
            return None
        manifest = json.loads((entry / 'manifest.json').read_text())
        expected = manifest['artifacts']
        return expected if manifest['key'] == entry.name and expected == artifacts(entry) else None
    except (OSError, ValueError, TypeError, KeyError):
        return None


def rebuild(root, store, entry, inputs, tools):
    # A fresh build tree cannot inherit old outputs from a failed or different build.
    with tempfile.TemporaryDirectory(prefix='.pending-', dir=store) as pending:
        pending = Path(pending)
        work = pending / 'work'
        for name, expected in inputs.items():
            path = work / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(root / name, path)
            if digest(path) != expected:
                raise ValueError(f'build input changed while copying: {name}')
        for script in SCRIPTS:
            env = dict(os.environ, TOOLS_PY=sys.executable)
            for name in SEARCH_ENV:
                if name in env:
                    env[name] = os.pathsep.join(str(root / script.parent / path) if path else ''
                                                for path in env[name].split(os.pathsep))
            subprocess.run(['/bin/sh', script], cwd=work, env=env, check=True)
        output = artifacts(work)
        if toolchain_key(root) != tools:
            raise ValueError('toolchain inputs changed during build')
        ready = pending / 'ready'
        for name in (AUDIO, MEDIA):
            (ready / name).parent.mkdir(parents=True, exist_ok=True)
            (work / name).rename(ready / name)
        (ready / 'manifest.json').write_text(json.dumps({'key': entry.name, 'artifacts': output}) + '\n')
        ready.rename(entry)
    return output


def install(root, entry, output):
    restored = 0
    for name, expected in output.items():
        dest = root / name
        if dest.is_file() and not dest.is_symlink() and file_record(dest) == expected:
            continue
        dest.parent.mkdir(parents=True, exist_ok=True)
        # Leave equal archives in place so an unchanged Carbon link stays current.
        # Give replaced archives a fresh mtime even when the cached copy is older.
        with tempfile.TemporaryDirectory(prefix='.gate-av-', dir=dest.parent) as staging:
            path = Path(staging) / dest.name
            shutil.copy(entry / name, path)
            if file_record(path) != expected:
                raise ValueError(f'cached artifact changed while restoring: {name}')
            path.replace(dest)
        restored += 1
    return restored


def build(root, store):
    inputs = source_files(root)
    tools = toolchain_key(root)
    key = fingerprint([MODE, [(str(name), checksum) for name, checksum in inputs.items()], tools, digest(__file__)])
    store.mkdir(parents=True, exist_ok=True)
    entry = store / key
    with (store / (key + '.lock')).open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        output = verified(entry)
        if output is None:
            print(f'host/media cache miss {key}', flush=True)
            if entry.is_symlink() or entry.is_file():
                entry.unlink()
            elif entry.is_dir():
                shutil.rmtree(entry)
            output = rebuild(root, store, entry, inputs, tools)
            action = 'built'
        else:
            action = 'verified'
        local = root / '.metal-cache'
        local.mkdir(exist_ok=True)
        with (local / 'gate-av.lock').open('a') as worktree_lock:
            fcntl.flock(worktree_lock, fcntl.LOCK_EX)
            if source_files(root) != inputs:
                raise ValueError('host/media inputs changed during build or restore')
            restored = install(root, entry, output)
        print(f'host/media cache {action} {key}: {len(output)} artifacts, {restored} installed', flush=True)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: gate_av_build.py CACHE_DIRECTORY')
    try:
        build(Path.cwd(), Path(sys.argv[1]).resolve())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f'host/media build: {error}')

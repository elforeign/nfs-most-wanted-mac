"""Compile and audit private runtime units, with checkout-independent cache keys."""
from functools import cache
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

from layers import audit_unit


def dependency_paths(depfile):
    """Parse Clang's Make dependencies, including paths with spaces or dollars."""
    target, separator, body = depfile.read_text().partition(':')
    if target != 'unit' or not separator:
        raise ValueError(f'invalid runtime dependency file: {depfile}')
    tokens = re.findall(r'(?:\\.|[^\s\\])+', body.replace('\\\n', ' '))
    return [re.sub(r'\\([ #\\])', r'\1', token).replace('$$', '$') for token in tokens]


def audit_paths(audit, convert_origin, convert_source):
    return {**audit, 'origins': sorted(convert_origin(p) for p in audit['origins']),
            'declarations': [{**row, 'source': convert_source(row['source'])}
                             for row in audit['declarations']]}


class RuntimeObjects:
    def __init__(self, root, out, image_sha256, ranges, reuse=None):
        self.root = root
        self.dst = out / 'runtime'
        self.store = out / 'runtime-objects'
        self.store.mkdir(exist_ok=True)
        self.reuse = reuse / 'runtime-objects' if reuse is not None and reuse != out else None
        self.ranges = ranges
        self.linemarkers = re.compile(rb'(?m)(^# [0-9]+ ")' + re.escape(os.fsencode(root)) + rb'/')
        self.third_party = (root / 'third_party').resolve()
        self.prefix_flags = [f'-ffile-prefix-map={root}=.', '-fdebug-compilation-dir=.']
        version = subprocess.check_output(['clang', '--version'], cwd=root, text=True)
        clang = Path(shutil.which('clang')).resolve()
        installed = Path(version.split('InstalledDir: ')[-1].strip()) / 'clang'
        tool_stats = [(str(p), p.stat().st_mtime_ns, p.stat().st_size)
                      for p in (clang, installed) if p.is_file()]
        env = {name: os.environ.get(name) for name in (
            'SDKROOT', 'DEVELOPER_DIR', 'MACOSX_DEPLOYMENT_TARGET', 'SOURCE_DATE_EPOCH',
            'CCC_OVERRIDE_OPTIONS', 'CPATH', 'C_INCLUDE_PATH', 'CPLUS_INCLUDE_PATH',
            'OBJC_INCLUDE_PATH', 'OBJCPLUS_INCLUDE_PATH')}
        drivers = [Path(__file__), Path(__file__).with_name('layers.py'),
                   Path(__file__).with_name('quarantine.py')]
        self.context = json.dumps([image_sha256, ranges, version, tool_stats, env,
                                   [sha256(p.read_bytes()).hexdigest() for p in drivers]]).encode()
        # Keep shared header digests for the duration of this build.
        self.file_input = cache(self.file_input)
        self.local_origin = cache(lambda p: str((root / p).resolve()))

    def relative(self, name):
        path = Path(name)
        return str(path.relative_to(self.root)) if path.is_relative_to(self.root) else name

    def relative_origin(self, name):
        path = Path(name)
        if path.is_relative_to(self.third_party):
            return str(Path('third_party') / path.relative_to(self.third_party))
        return self.relative(name)

    def file_input(self, path):
        stat = path.stat()
        return sha256(path.read_bytes()).hexdigest(), stat.st_mtime_ns

    def saved(self, store, source, key, mtimes):
        try:
            record = json.loads((store / f'{source}.json').read_text())
            if record['key'] != key:
                return None
            same_checkout = record['checkout'] == str(self.root)
            if store == self.store and same_checkout and record['mtimes'] != mtimes:
                return None
            obj = store.parent / 'runtime' / f'{source}.o'
            data = obj.read_bytes()
            if record['object'] != sha256(data).hexdigest():
                return None
            audit = audit_paths(record['audit'], self.local_origin, lambda p: str(self.root / p))
            return data, audit, same_checkout
        except (OSError, KeyError, TypeError, ValueError):
            return None

    def record(self, source, key, mtimes, data, audit):
        packed = audit_paths(audit, self.relative_origin, self.relative)
        record = {'key': key, 'checkout': str(self.root), 'mtimes': mtimes,
                  'object': sha256(data).hexdigest(), 'audit': packed}
        path = self.store / f'{source}.json'
        temporary = path.with_suffix('.tmp')
        temporary.write_text(json.dumps(record) + '\n')
        temporary.replace(path)

    def build(self, source, flags):
        path = self.dst / source
        expanded = self.dst / f'{source}.preprocessed'
        depfile = self.store / f'{source}.d'
        clang = ['clang', *flags, *self.prefix_flags]
        pp = subprocess.run([*clang, '-E', '-MMD', '-MF', str(depfile), '-MT', 'unit',
                             str(path), '-o', str(expanded)], cwd=self.root, capture_output=True, text=True)
        if pp.returncode:
            raise RuntimeError(f'{source}: {pp.stderr[-2000:]}')

        # Re-run preprocessing so added/removed optional includes and changes
        # in include search are visible, even when the old dependency set matches.
        deps, mtimes = {}, {}
        for name in dependency_paths(depfile):
            path_in = self.root / name
            identity = self.relative(str(path_in))
            deps[identity], mtimes[identity] = self.file_input(path_in)
        stable_flags = [flag.replace(f'{self.root}/', './') for flag in flags]
        digest = sha256(self.context)
        digest.update(json.dumps([stable_flags, deps], sort_keys=True).encode())
        digest.update(self.linemarkers.sub(rb'\1./', expanded.read_bytes()))
        key = digest.hexdigest()

        obj = self.dst / f'{source}.o'
        temporary = self.store / f'{source}.o.tmp'
        saved = self.saved(self.store, source, key, mtimes)
        if saved is not None:
            data, audit, same_checkout = saved
            if not same_checkout:
                self.record(source, key, mtimes, data, audit)
            return obj, audit, 'local'
        saved = self.saved(self.reuse, source, key, mtimes) if self.reuse else None
        if saved is not None:
            data, audit, _ = saved
            temporary.write_bytes(data)
            result = 'gate'
        else:
            audit = audit_unit(path, flags, self.ranges, expanded=expanded)
            # Compile the original TU to preserve clang's debug information,
            # pragmas and source locations. Audit and compile use the same inputs.
            compiled = subprocess.run([*clang, '-c', str(path), '-o', str(temporary)],
                                      cwd=self.root, capture_output=True, text=True)
            (self.dst / f'{source}.log').write_text(compiled.stdout + compiled.stderr)
            if compiled.returncode:
                raise RuntimeError(f'{source}: {compiled.stderr[-2000:]}')
            data = temporary.read_bytes()
            result = 'compiled'
        temporary.replace(obj)
        self.record(source, key, mtimes, data, audit)
        return obj, audit, result

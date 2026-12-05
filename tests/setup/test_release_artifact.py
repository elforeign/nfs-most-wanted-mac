#!/usr/bin/env python3
"""Build the shipped Setup source with its shipped Python, offline and without launching it.

Usage: python -I tests/setup/test_release_artifact.py --expected-version VERSION [--setup Setup.app] [--pc GAME] [--proof]
                                                       [--game mw|carbon]
--game carbon audits the Carbon-only Setup (its own bundle id and SetupProduct=carbon): its payload builds and installs
NFS Carbon Native.app from the Carbon PC folder alone (--pc, default inputs/NFSC beside the checkout, with NFSC.exe)
under the same payload, toolchain, app, build-cache, profile and input checks. The Most Wanted car commands, native
car-save proof, legacy replacement and --proof do not apply to it and are refused.
Carbon runs the exported table-free controller and production settings-selector
proofs with the bundled Python after building. With --x360 it audits both PC-only
and optional-Xbox installations; neither may depend on redistributed console tables.
Export regression: fixed PC-only/optional-Xbox PASS (exit 0); omitted settings
registration and either forced-PC fallback FAIL (exit 1, 3/3 in each input mode).
No Setup artifact or PC input: SKIP/exit 3 (also in offline_tests.sh). Release
preparation requires a pass, so a skip cannot authorize uploading an untested app.
The optional --proof repacks three broken source payloads and runs this same audit.
Proof numbers: good exit 0; missing server_functions.tsv exit 1; restored Metal
compiler requirement exit 1; leaked Testing.md exit 1 (3/3 broken runs rejected).
Car extension: requires the shipped 12-command PC/X360 proof and 26 pin refusals,
nonempty reviewed policy, and the exported build's native save proof. Missing
Setup/input still exits 3. Offline guard proof: 4 checks pass; failed driver,
incomplete receipt, wrong public-code pin, empty policy and changed trust artifact reject 5/5.

Shipped update verifier: missing audit fails 1/1 new guard test; fixed accepts 1/1
and rejects 3/3 missing-code/pin-mismatch/signature-bypass payloads. The artifact
audit uses shipped Python for native/Python pin parity and signed admission.

Only real tools/builds/signatures are used. The driver selects Command Line Tools
in the backend's child environment: production deliberately filters inherited
DEVELOPER_DIR. It does not replace preflight, compilation, bundling or installation.
The install uses an empty process snapshot: its destination/profile are entirely
scratch, and the offline sandbox cannot enumerate live processes. The production
running-game matcher and install transaction still run. The GUI picker is separate.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
APP_NAME = 'NFS Most Wanted Native Setup.app'
CARBON_APP_NAME = 'NFS Carbon Native Setup.app'
CLT = Path('/Library/Developer/CommandLineTools')
TABLES = ('recomp/functions_v13.tsv', 'recomp/server_functions.tsv', 'recomp/hooks.txt')
GENERATED = ('attrib_x360', 'x360audio_attrib', 'attrib_light_data', 'trees_params',
             'controltype_buttons', 'auxlights_data', 'glass_uv1')
# What each product's Setup must install, written here rather than read from the backend under test.
# Carbon's program includes two generated tables, both made without any game folder.
PRODUCTS = {
    'mw': dict(app='NFS Most Wanted Native.app', bundle_id='io.github.nfsmw-native-mac', exec='NFSMostWanted',
               exe='speed.exe', guide='runtime/docs/guide.md', profile='Library/Application Support/NFSMW-port',
               generated=GENERATED),
    'carbon': dict(app='NFS Carbon Native.app', bundle_id='io.github.nfs-carbon-native-mac', exec='NFSCarbon',
                   exe='NFSC.exe', guide='runtime/docs/guide_carbon.md',
                   profile='Library/Application Support/NFSMW-port/Carbon',
                   generated=('x360_shader_lits', 'x360_engine')),
}

# Keep the normal CLI and source intact; select the CLT for every build child,
# including preflight (the app normally uses the system-selected developer tools).
DRIVER = '''
import runpy, sys, shlex, time, json, atexit
from pathlib import Path
source = Path(sys.argv.pop(1))
sys.path.insert(0, str(source / 'tools'))
from setup_kit import backend, install
command_seconds = {}
stage_seconds = {}
active_stage = None
stage_started = time.monotonic()
def finish_stage():
    global stage_started
    now = time.monotonic()
    if active_stage is not None:
        stage_seconds[active_stage] = stage_seconds.get(active_stage, 0) + now - stage_started
    stage_started = now
original_stage = backend.Events.stage
def measured_stage(self, name):
    global active_stage
    finish_stage()
    active_stage = name
    return original_stage(self, name)
backend.Events.stage = measured_stage
original_run = backend.Runner.run
def measured_run(self, argv, *args, **kwargs):
    stages = {'recomp/build_all.py': 'recompile', 'media/build_ffmpeg.sh': 'ffmpeg',
              'host/audio/build.sh': 'audio', 'host/shaders/build.sh': 'shaders',
              'runtime/build.sh': 'runtime', 'runtime/bundle.sh': 'bundle'}
    stage = next((stages[str(arg)] for arg in argv if str(arg) in stages), None)
    started = time.monotonic()
    try:
        return original_run(self, argv, *args, **kwargs)
    finally:
        if stage:
            command_seconds[stage] = command_seconds.get(stage, 0) + time.monotonic() - started
backend.Runner.run = measured_run
original_prebuilt = backend.prebuilt.install
def measured_prebuilt(*args, **kwargs):
    started = time.monotonic()
    try:
        return original_prebuilt(*args, **kwargs)
    finally:
        command_seconds['prebuilt'] = time.monotonic() - started
backend.prebuilt.install = measured_prebuilt
def save_timings():
    finish_stage()
    (source / 'stage-seconds.json').write_text(json.dumps(dict(stages=stage_seconds, commands=command_seconds)))
atexit.register(save_timings)
link_tools = source / '.link-tools'
link_tools.mkdir()
wrapper = link_tools / 'clang'
# The runtime links to a temporary <dir>/boot as its last argument, then renames it.
wrapper.write_text('#!/bin/sh\\ncase " $* " in *" -o boot "*|*" -o "*"/boot ") exec /usr/bin/clang "$@" ' +
                   shlex.quote('-Wl,-map,' + str(source / 'libraries-link.map')) +
                   ' ;; *) exec /usr/bin/clang "$@" ;; esac\\n')
wrapper.chmod(0o755)
original = backend.child_environment
def clt_environment(*args, **kwargs):
    env = original(*args, **kwargs)
    env['CFFIXED_USER_HOME'] = env['HOME']
    env['DEVELOPER_DIR'] = '/Library/Developer/CommandLineTools'
    env['PATH'] = str(link_tools) + ':' + env['PATH']
    return env
backend.child_environment = clt_environment
transaction = backend.transactional_install
def scratch_install(*args, **kwargs):
    kwargs['running'] = lambda: install.assert_not_running(processes='')
    return transaction(*args, **kwargs)
backend.transactional_install = scratch_install
sys.argv[0] = str(source / 'tools/setup.py')
runpy.run_path(sys.argv[0], run_name='__main__')
'''


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def nonempty(path):
    return path.is_file() and path.stat().st_size > 0


def check_scratch(path, home=None):
    home = Path.home() if home is None else home
    personal = [home / 'Applications', home / 'Documents/NFS Most Wanted']
    personal += [home / 'Library' / area / name for area, name in (
        ('Application Support', 'NFSMW-port'), ('Application Support', 'NFSMW-Setup'),
        ('Application Support', 'NFS Most Wanted Native'), ('Caches', 'NFSMW-Setup'), ('Logs', 'NFSMW-Setup'))]
    require(all(not path.is_relative_to(p.resolve()) and not p.resolve().is_relative_to(path) for p in personal),
            'scratch overlaps personal Applications, saves or Setup state')


def bundle_version(app, expected):
    with (app / 'Contents/Info.plist').open('rb') as f:
        info = plistlib.load(f)
    for key in ('CFBundleShortVersionString', 'CFBundleVersion'):
        require(info.get(key) == expected, f'{app.name}: {key} must equal {expected}, got {info.get(key)!r}')
    return info


def verify_setup(app, expected, game='mw'):
    info = bundle_version(app, expected)
    bundle_id = 'org.nfscarbon-native.setup' if game == 'carbon' else 'org.nfsmw-native.setup'
    require(info.get('CFBundleIdentifier') == bundle_id and
            info.get('CFBundleExecutable') == 'Setup' and info.get('CFBundlePackageType') == 'APPL' and
            info.get('SetupProduct') == ('carbon' if game == 'carbon' else None),
            'wrong Setup bundle identity')
    executable = app / 'Contents/MacOS/Setup'
    require(nonempty(executable) and not executable.is_symlink() and os.access(executable, os.X_OK),
            'missing or non-executable Setup binary')
    signature = subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(app)],
                               capture_output=True)
    require(signature.returncode == 0, 'invalid Setup code signature')


def snapshot(tree):
    """Hash all file bytes; refuse links that could escape the scratch copy."""
    result = {}
    for path in sorted(tree.rglob('*')):
        require(not path.is_symlink(), 'snapshot contains a link: ' + str(path))
        if path.is_file():
            h = hashlib.sha256()
            with path.open('rb') as f:
                for block in iter(lambda: f.read(1024 * 1024), b''):
                    h.update(block)
            result[path.relative_to(tree).as_posix()] = h.hexdigest()
    return result


def preferences(path):
    return [line for line in path.read_bytes().splitlines(keepends=True)
            if line.partition(b'=')[0].strip() != b'game_dir']


def read_roots(profile):
    roots = {}
    for line in (profile / 'roots.txt').read_text().splitlines():
        if line and not line.startswith('#'):
            key, sep, value = line.partition('=')
            require(sep and key in ('pc_root', 'x360_root', 'assets_root', 'movies', 'caches', 'tmp') and
                    key not in roots and Path(value).is_absolute() and Path(value).is_dir(),
                    'invalid configured root: ' + line)
            roots[key] = Path(value).resolve()
    require('pc_root' in roots, 'profile has no PC root')
    return roots


def legacy_copy(app, profile, scratch):
    info = bundle_version(app, '4.2.0')
    require(info.get('CFBundleIdentifier') == 'io.github.nfsmw-native-mac' and
            info.get('CFBundleExecutable') == 'NFSMostWanted', 'wrong legacy app identity')
    signed = subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(app)], capture_output=True)
    require(signed.returncode == 0, 'legacy app signature is invalid')
    original = (snapshot(app), snapshot(profile))
    dest = scratch / 'Applications'
    dest.mkdir()
    shutil.copytree(app, dest / 'NFS Most Wanted Native.app')
    target = scratch / 'home/Library/Application Support/NFSMW-port'
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(profile, target)
    roots = read_roots(profile)
    root_hashes = {key: snapshot(path) for key, path in roots.items()}
    relocated = {}
    for key, path in roots.items():
        if path.is_relative_to(profile):
            relocated[key] = target / path.relative_to(profile)
        else:
            relocated[key] = scratch / 'legacy-roots' / key
            shutil.copytree(path, relocated[key])
    (target / 'roots.txt').write_text(''.join(f'{key}={path}\n' for key, path in sorted(relocated.items())))
    require((target / 'app.txt').is_file() and (target / 'registry.txt').is_file(),
            'legacy profile must include preferences and registry')
    # Only the configured game directory is allowed to change during replacement.
    protected = {k: v for k, v in snapshot(target).items()
                 if k not in ('app.txt', 'roots.txt', '.profile.lock') and
                 not k.startswith(('installs/', '.setup-owned/'))}
    require(any(k.startswith(('NFS Most Wanted/', 'saves/', 'Saves/')) for k in protected),
            'legacy profile must include at least one save file')
    return target, original, roots, root_hashes, protected, preferences(target / 'app.txt')


def extract(archive, target):
    # Payloads come from git archive; refuse escaping links/paths even in proofs.
    with tarfile.open(archive) as tar:
        for member in tar.getmembers():
            p = Path(member.name)
            require(not p.is_absolute() and '..' not in p.parts and
                    (member.isfile() or member.isdir()), 'unsafe source payload member: ' + member.name)
    # Match Setup's actual unpack command after validating every member.
    subprocess.run(['/usr/bin/tar', '-xzf', str(archive), '-C', str(target)], check=True, capture_output=True)


def audit_car_commands(source, python, scratch, env):
    """Run shipped commands with shipped Python and disposable synthetic policy."""
    driver = source / 'tests/setup/test_car_release.py'
    require(nonempty(driver), 'missing shipped car lifecycle proof')
    policy_path = source / 'tools/setup_kit/car_approvals.json'
    require(nonempty(policy_path), 'missing shipped car approval policy')
    before = {p: p.read_bytes() for p in (policy_path, source / 'runtime/car_approvals_public.h',
                                        source / 'tools/setup_kit/car_catalog.py',
                                        source / 'tools/setup_kit/car_sources.json')}
    for flag in ('--verify-policy', '--synthetic'):
        result = subprocess.run([str(python), '-I', str(driver), flag], cwd=scratch, env=env,
                                capture_output=True, text=True, timeout=240)
        require(result.returncode == 0, 'shipped car command proof failed: ' + flag + '\n' +
                result.stdout[-1000:] + result.stderr[-2000:])
    try:
        proof = json.loads(result.stdout.splitlines()[-1])
    except (ValueError, IndexError) as exc:
        raise RuntimeError('missing shipped car command receipt') from exc
    require(proof.get('synthetic') is True and proof.get('commands') == 12 and
            proof.get('source_unchanged') is True and proof.get('saves_unchanged') is True,
            'incomplete shipped car lifecycle receipt')
    require({row['platform'] for row in proof['reports']} == {'pc', 'x360'} and
            all(row['id'] == 95 and row['outputs'] == 7 and row['rejected_pin_mutants'] == 13
                for row in proof['reports']), 'incomplete platform/pin proof')
    codec_sha = hashlib.sha256((source / 'tools/setup_kit/huff.py').read_bytes()).hexdigest()
    require(all(row.get('public_huff_sha256') == codec_sha for row in proof['reports']),
            'car approvals do not pin the shipped decoder bytes')
    require(all(p.read_bytes() == data for p, data in before.items()), 'synthetic policy escaped scratch proof')
    doc = json.loads(before[policy_path])
    accepted = sum(bool(row['variants']) for row in doc['slots'])
    require(accepted > 0, 'no reviewed real-car approvals: synthetic success cannot establish player delivery')
    print(f'shipped car commands: PASS (12 commands, PC/X360, 26 pin controls; {accepted} approved identities)')
    return proof


def relocate_image(source, exe):
    """Point the built image record at the PC executable this audit built from.

    build_private.py records the executable path it translated, which for an installed
    Setup is the staging copy that the install transaction renames away; the record then
    names a file that no longer exists and the binding proof skips. The proof still checks
    the executable's pinned SHA-256, so only a missing or different file fails.
    """
    require(exe is not None and Path(exe).is_file(), 'Carbon PC executable missing for the capability proofs')
    record = source / 'recomp/out/carbon-base/image.json'
    image = json.loads(record.read_text())
    image['exe'] = str(Path(exe).resolve())
    record.unlink()  # a replacement, never an in-place write through a hard link
    record.write_text(json.dumps(image, indent=2) + '\n')


def audit_carbon_capabilities(source, python, scratch, env, exe=None):
    """Use the built payload's tests and sources, never the checkout's providers.

    A missing test or its exit-3 skip fails the release, including prebuilt installs
    without the translated PC evaluator needed by the table-free binding proof.
    exe: the PC NFSC.exe the audit built from, when the build's own image record no longer names a file.
    """
    if exe is not None:
        relocate_image(source, exe)
    for name in ('private_pad_layout_test', 'private_padbind_public_test', 'private_port_settings_test'):
        driver = source / 'recomp' / (name + '.py')
        require(nonempty(driver), 'missing exported Carbon capability check: ' + name)
        result = subprocess.run([str(python), '-I', str(driver)], cwd=scratch, env=env,
                                capture_output=True, text=True, timeout=240)
        (scratch / (name + '.log')).write_text(result.stdout + result.stderr)
        require(result.returncode == 0, 'exported Carbon capability failed or skipped: ' + name + '\n' +
                result.stdout[-1500:] + result.stderr[-2000:])
    print('exported Carbon capabilities: PASS (table-free layout, native bindings, settings selectors)')


def audit_update_verifier(source, python, scratch, env):
    """Exercise the shipped verifier and native/Python pins with shipped Python."""
    paths = ('runtime/pub_update_manifest_test.py', 'runtime/pub_update_manifest.h',
             'runtime/pub_update_keys.h', 'runtime/pub_update_trust.h',
             'runtime/pub_update_write.h', 'tools/setup_kit/update_manifest.py')
    for rel in paths:
        require(nonempty(source / rel), 'missing shipped update verifier: ' + rel)
    result = subprocess.run([str(python), '-I', str(source / paths[0])], cwd=scratch,
                            env=env, capture_output=True, text=True, timeout=120)
    (scratch / 'update-verifier.log').write_text(result.stdout + result.stderr)
    require(result.returncode == 0 and 'pub_update_manifest_test PASS' in result.stdout,
            'shipped update verifier audit failed; inspect update-verifier.log')


def audit(resources, pc, scratch, expected_version, legacy=None, x360=None, game='mw'):
    product = PRODUCTS[game]
    require(game == 'mw' or not legacy, 'legacy replacement is a Most Wanted audit part')
    require(re.fullmatch(r'[A-Za-z0-9/._+,:@%=-]+', str(scratch)), 'scratch path must be shell-safe for the build cache')
    scratch.mkdir(parents=True)
    # Relocate the complete payload, including Python and its wheels. Any .pyc
    # generated by -I children stays here rather than changing the Setup app.
    resources = Path(shutil.copytree(resources, scratch / 'Setup Resources'))
    unpack_started = time.monotonic()
    source = scratch / 'extracted source'
    source.mkdir()
    extract(resources / 'source.tar.gz', source)
    for rel in TABLES:
        require(nonempty(source / rel), 'missing payload table: ' + rel)
    leaked = [str(p.relative_to(source)) for p in source.rglob('*')
              if p.name == 'Testing.md' or p.relative_to(source).as_posix() == 'runtime/docs/testing.md']
    require(not leaked, 'testing document in payload: ' + ', '.join(leaked))
    require(nonempty(source / 'runtime/docs/guide.md'), 'missing payload Guide source')
    dl = resources / 'third_party/dl'
    require(dl.is_dir(), 'missing bundled FFmpeg source')
    shutil.copytree(dl, source / 'third_party/dl')
    if (resources / 'prebuilt').is_dir():
        shutil.copytree(resources / 'prebuilt', source / 'prebuilt')
    unpack_seconds = time.monotonic() - unpack_started
    pin = resources / 'prebuilt-manifest.sha256'
    trusted_prebuilt = ['--prebuilt-manifest-sha256', pin.read_text().strip()] if pin.is_file() else []
    home = scratch / 'home'
    home.mkdir()
    work = scratch / 'work'
    dest = scratch / 'Applications'
    tmp = scratch / 'tmp'
    tmp.mkdir()
    preservation = legacy_copy(*legacy, scratch) if legacy else None
    python = resources / 'python/bin/python3'
    require(python.is_file() and os.access(python, os.X_OK), 'missing bundled Python')
    env = dict(PATH='/usr/bin:/bin:/usr/sbin:/sbin', HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(tmp),
               LANG='en_US.UTF-8', PYTHONDONTWRITEBYTECODE='1',
               DEVELOPER_DIR=str(CLT))
    audit_update_verifier(source, python, scratch, env)
    if game == 'mw':  # the added-car commands belong to Most Wanted's app
        audit_car_commands(source, python, scratch, env)
    # Prove this toolchain has no offline Metal compiler; never change xcode-select.
    probe = subprocess.run(['/usr/bin/xcrun', '--find', 'metal'], env=env, capture_output=True)
    require(probe.returncode != 0, 'CLT fixture unexpectedly supplies a Metal compiler')
    events_file = scratch / 'events.jsonl'
    started = time.monotonic()
    with events_file.open('w') as events, (scratch / 'stderr.log').open('w') as errors:
        game_input = ['--game', 'carbon', '--carbon', str(pc)] if game == 'carbon' else ['--pc', str(pc)]
        child = subprocess.Popen([str(python), '-I', '-c', DRIVER, str(source), '--build',
                                  *game_input, '--dest', str(dest), '--work', str(work),
                                  *trusted_prebuilt,
                                  *(['--x360', str(x360)] if x360 else []), '--events'],
                                 cwd=scratch, env=env, stdout=events, stderr=errors)
        try:
            status = child.wait(timeout=1500)
        except BaseException:
            # Give the backend's cancellation handler time to stop its current
            # compiler process group and roll back, before removing scratch.
            child.terminate()
            try:
                child.wait(timeout=15)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
            raise
    install_seconds = time.monotonic() - started
    try:
        events = [json.loads(line) for line in events_file.read_text().splitlines()]
    except ValueError as e:
        raise RuntimeError('backend stdout is not JSON events') from e
    failures = [e for e in events if e.get('ev') == 'error']
    if status or failures:
        # Preserve only a small error tail in the report; full logs stay in scratch
        # until the enclosing TemporaryDirectory is removed.
        detail = json.dumps(failures[-1] if failures else {})
        pointer = work / 'run-log.txt'
        if pointer.is_file():
            log = Path(pointer.read_text().strip())
            if log.is_file():
                detail += '\n' + log.read_text(errors='replace')[-2500:]
        raise RuntimeError(f'headless build exit {status}: {detail}')
    done = [e for e in events if e.get('ev') == 'done']
    require(len(done) == 1 and events[-1] == done[0], 'missing terminal done event')
    app = dest / product['app']
    require(done[0].get('app') == str(app), 'done points outside scratch destination')
    info = bundle_version(app, expected_version)
    require(info['CFBundleIdentifier'] == product['bundle_id'], 'wrong app identity')
    require(info['CFBundleExecutable'] == product['exec'], 'wrong app executable')
    for name in (info['CFBundleExecutable'], 'pub_update_helper', 'pub_update_worker'):
        binary = app / 'Contents/MacOS' / name
        require(nonempty(binary) and os.access(binary, os.X_OK), 'missing app binary: ' + name)
        signature = subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(binary)],
                                   capture_output=True)
        require(signature.returncode == 0, 'invalid app binary signature: ' + name)
    guide = app / 'Contents/Resources/Guide.md'
    require(nonempty(guide) and guide.read_bytes() == (source / product['guide']).read_bytes(),
            'Guide.md missing or different')
    licences = app / 'Contents/Resources/Licences.md'
    require(nonempty(licences), 'missing in-app licence texts')
    for name in ('NOTICE', 'LICENSE', 'media/PREBUILT.md', 'media/licenses/LGPL-2.1.txt',
                 'media/licenses/FFmpeg-notices.txt'):
        require((source / name).read_text() in licences.read_text(), 'missing in-app text: ' + name)
    require(not list(app.rglob('Testing.md')), 'Testing.md leaked into app')
    require(nonempty(app / 'Contents/Resources/AppIcon.icns'), 'missing app icon')
    signature = subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(app)],
                               capture_output=True)
    require(signature.returncode == 0, 'invalid installed app signature')
    # Tables are build inputs/compiled data, not loose app resources. Check both
    # the extracted payload and the backend's independent build copy.
    caches = list(home.glob('Library/Caches/NFSMW-Setup/builds/*/source'))
    require(len(caches) == 1, 'missing isolated build source')
    cached = caches[0]
    for rel in TABLES:
        require((cached / rel).read_bytes() == (source / rel).read_bytes(), 'build table differs: ' + rel)
    for name in product['generated']:
        require(nonempty(cached / f'runtime/gen/{name}.inc'), 'missing generated table: ' + name)
    if game == 'mw':  # the native save proof covers Most Wanted's added cars
        save_proof = subprocess.run([str(python), '-I', str(cached / 'runtime/carsave_public_test.py')],
                                    cwd=scratch, env=env, capture_output=True, text=True, timeout=240)
        require(save_proof.returncode == 0, 'shipped native save proof failed or skipped:\n' +
                save_proof.stdout[-1500:] + save_proof.stderr[-2000:])
    else:  # Carbon installs alone: no Most Wanted profile beside its own
        require(not (home / PRODUCTS['mw']['profile'] / 'roots.txt').exists(), 'Carbon install wrote a Most Wanted profile')
    profile = home / product['profile']
    roots = read_roots(profile)
    if game == 'carbon':
        audit_carbon_capabilities(cached, python, scratch,
                                  dict(env, NFS_PUBLIC='1', NFS_ROOTS=str(profile / 'roots.txt')),
                                  exe=pc / product['exe'])
    require(all(path.is_relative_to(scratch) for path in roots.values()), 'installed root escaped scratch')
    game_dirs = [line.partition(b'=')[2].strip() for line in (profile / 'app.txt').read_bytes().splitlines()
                 if line.partition(b'=')[0].strip() == b'game_dir']
    require(game_dirs and all(value == os.fsencode(roots['pc_root']) for value in game_dirs),
            'installed preferences do not point at the configured PC root')
    if preservation:
        target, original, old_roots, root_hashes, protected, prefs = preservation
        after = snapshot(target)
        require(all(after.get(k) == v for k, v in protected.items()), 'legacy saves/registry bytes changed')
        require(preferences(target / 'app.txt') == prefs, 'legacy preferences changed')
        require(set(roots) == set(old_roots), 'configured roots were lost during replacement')
        require((snapshot(legacy[0]), snapshot(legacy[1])) == original, 'legacy input changed')
        require({k: snapshot(p) for k, p in old_roots.items()} == root_hashes, 'legacy input roots changed')
        print(f'legacy replacement: PASS ({len(protected)} protected files, preferences, {len(roots)} valid roots; inputs unchanged)')
    label = '' if game == 'mw' else app.stem + ': '  # Most Wanted's line stays as it was
    print(f'release artifact: PASS ({label}3 binaries, Guide, 3 source tables, {len(product["generated"])} generated tables; '
          f'{len(events)} events; CLT only)')
    timing = json.loads((source / 'stage-seconds.json').read_text())
    stages = timing['stages']
    stages['unpack'] = unpack_seconds
    return dict(seconds=unpack_seconds + install_seconds, backend_seconds=install_seconds,
                source=source, cached=cached, app=app, resources=resources, stage_seconds=stages,
                command_seconds=timing['commands'])


def prove(resources, pc, scratch, expected_version):
    for fault in ('server-table', 'clt-only', 'testing-leak'):
        case = scratch / fault
        mutated = case / 'Broken Setup.app/Contents/Resources'
        mutated.mkdir(parents=True)
        # Only source.tar.gz changes; dependencies remain the shipped bytes.
        for name in ('python', 'third_party'):
            (mutated / name).symlink_to(resources / name, target_is_directory=True)
        shutil.copy2(resources.parent / 'Info.plist', mutated.parent / 'Info.plist')
        tree = case / 'source'
        tree.mkdir()
        extract(resources / 'source.tar.gz', tree)
        expected = {'server-table': 'missing payload table: recomp/server_functions.tsv',
                    'clt-only': 'headless build exit 1',
                    'testing-leak': 'testing document in payload: Testing.md'}[fault]
        if fault == 'server-table':
            (tree / 'recomp/server_functions.tsv').unlink()
        elif fault == 'testing-leak':
            (tree / 'Testing.md').write_text('Private checklist fixture\n')
        else:
            path = tree / 'tools/setup_kit/backend.py'
            text = path.read_text()
            needle = '        # No `metal` probe:'
            require(needle in text, 'CLT mutation target missing')
            text = text.replace(needle, '        runner.run(["xcrun", "--sdk", "macosx", "metal", "--version"])\n' + needle, 1)
            path.write_text(text)
        with tarfile.open(mutated / 'source.tar.gz', 'w:gz') as tar:
            tar.add(tree, arcname='.')
        # Source mutations intentionally invalidate the shipped bundle seal.
        # Exercise the payload audit directly, after the original Setup passed
        # verify_setup; entry-guard proofs use independently signed tiny apps.
        driver = '''import runpy, sys
from pathlib import Path
audit = runpy.run_path(sys.argv[1])['audit']
try:
    audit(Path(sys.argv[2]), Path(sys.argv[3]), Path(sys.argv[4]), sys.argv[5])
except (RuntimeError, OSError) as error:
    print(error, file=sys.stderr); sys.exit(1)
'''
        result = subprocess.run([sys.executable, '-I', '-c', driver, str(Path(__file__).resolve()),
                                 str(mutated), str(pc), str(case / 'audit'), expected_version],
                                capture_output=True, text=True, timeout=90)
        detail = result.stdout + result.stderr
        require(result.returncode == 1 and expected in detail,
                f'{fault} failed for the wrong reason (exit {result.returncode}): {detail[-3000:]}')
        if fault == 'clt-only':
            require('metal' in detail and 'preflight' in detail, 'CLT mutant did not reach the toolchain check')
        print(f'release artifact: broken {fault} rejected (exit {result.returncode})')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--game', choices=('mw', 'carbon'), default='mw', help='Setup product (default mw)')
    parser.add_argument('--setup', type=Path, help='default: the build folder app for --game')
    parser.add_argument('--pc', type=Path, help='the PC game folder (default: Most Wanted NFS_GAME; Carbon inputs/NFSC)')
    parser.add_argument('--x360', type=Path, help='optional authentic Xbox 360 source for root/hash preservation coverage')
    parser.add_argument('--proof', action='store_true')
    parser.add_argument('--expected-version',
                        help='independent release version; both Setup and installed bundle versions must match')
    parser.add_argument('--legacy-app', type=Path, help='signed scratch 4.2.0 app (copied, never modified)')
    parser.add_argument('--legacy-profile', type=Path, help='scratch 4.2.0 profile with saves, registry, preferences and roots')
    parser.add_argument('--output', type=Path, help='new empty scratch output directory to retain the installation')
    args = parser.parse_args()
    if args.setup is None:
        args.setup = ROOT / 'build/installer/dmg' / (CARBON_APP_NAME if args.game == 'carbon' else APP_NAME)
    if args.pc is None:
        args.pc = (ROOT.parent / 'inputs/NFSC' if args.game == 'carbon' else
                   Path(os.environ.get('NFS_GAME', ROOT.parent / 'Need For Speed Most Wanted Black Edition')))
    resources = args.setup.resolve() / 'Contents/Resources'
    if not args.setup.exists() or not (args.pc / PRODUCTS[args.game]['exe']).is_file():
        print('SKIP: needs packaged Setup.app (--setup) and PC v1.3 input (--pc)')
        return 3
    try:
        require(args.expected_version, '--expected-version is required for an artifact audit')
        require(bool(args.legacy_app) == bool(args.legacy_profile), 'supply both legacy app and profile')
        verify_setup(args.setup.resolve(), args.expected_version, args.game)
        require(nonempty(resources / 'source.tar.gz'), 'missing Setup source payload')
        require(args.game == 'mw' or not (args.legacy_app or args.proof),
                '--legacy-app and --proof are Most Wanted audit parts')
        require((CLT / 'usr/bin/clang').is_file(), 'Command Line Tools required for release artifact audit')
        def run(scratch):
            legacy = (args.legacy_app.resolve(), args.legacy_profile.resolve()) if args.legacy_app else None
            pc_before = snapshot(args.pc.resolve())
            x360 = args.x360.resolve() if args.x360 else None
            x360_before = snapshot(x360) if x360 else None
            if args.game == 'carbon' and x360:
                audit(resources, args.pc.resolve(), scratch / 'pc-only', args.expected_version, game='carbon')
            audit(resources, args.pc.resolve(), scratch / 'good', args.expected_version, legacy, x360, game=args.game)
            require(snapshot(args.pc.resolve()) == pc_before, 'original PC input changed')
            require(not x360 or snapshot(x360) == x360_before, 'original Xbox 360 input changed')
            if args.proof:
                prove(resources, args.pc.resolve(), scratch / 'proof', args.expected_version)
        if args.output:
            scratch = args.output.absolute().resolve()
            check_scratch(scratch)
            inputs = [args.pc.resolve(), args.setup.resolve()]
            if args.x360:
                inputs.append(args.x360.resolve())
            if args.legacy_app:
                inputs += [args.legacy_app.resolve(), args.legacy_profile.resolve()]
            require(all(not scratch.is_relative_to(p) and not p.is_relative_to(scratch) for p in inputs),
                    'output overlaps an input')
            scratch.mkdir()  # An existing directory is never reused or removed.
            run(scratch)
        else:
            with tempfile.TemporaryDirectory(prefix='release-artifact-') as directory:
                run(Path(directory).resolve())
        return 0
    except (RuntimeError, OSError, subprocess.TimeoutExpired, KeyError) as e:
        print('release artifact: FAIL: ' + str(e), file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())

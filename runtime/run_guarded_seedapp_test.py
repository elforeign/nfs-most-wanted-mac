#!/usr/bin/env python3
"""No game: BOOT_SEED_APP=<file> seeds the selected game's app.txt path, and is not passed to the game.

Proof (fake game, production launcher): ORIGINAL Carbon destination 1 failure (missing Carbon/app.txt), fixed 0;
MW writes the profile-root app.txt; a missing file exits 2 before any game starts.
"""
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_guarded_parked_test as base

SEED = 'controls.pads = 2\n'


def run(root, original):
    base.setup(root)
    if original:
        sh = root / 'runtime/run_guarded.sh'
        text = sh.read_text()
        text = text.replace('seed_app_dest="$diag.user/Carbon/app.txt"', 'seed_app_dest="$diag.user/app.txt"')
        sh.write_text(text)
    seed = root / 'seed_app.txt'
    seed.write_text(SEED)
    rc, _, values, capture, log = base.launch(root, 'seeded', args=['BOOT_SEED_APP=' + str(seed)],
                                               inherited={'NFS_GAME': '/game/NFS Carbon'})
    app = Path(str(root / 'seeded') + '.user/Carbon/app.txt')
    failures = (not app.exists() or app.read_text() != SEED) + ('BOOT_SEED_APP' in values)
    return failures, rc, log


def missing(root):
    base.setup(root)
    import subprocess, os
    env = {k: v for k, v in os.environ.items() if not k.startswith(('BOOT_', 'NFS_'))}
    p = subprocess.run(['sh', str(root / 'runtime/run_guarded.sh'), '5', str(root / 'm'), 'BOOT_SEED_APP=' + str(root / 'nope')],
                       env=env, capture_output=True, text=True, timeout=20)
    assert p.returncode == 2 and not (root / 'm').exists() and 'missing' in p.stderr, (p.returncode, p.stderr)


def main():
    with tempfile.TemporaryDirectory(prefix='guarded-seedapp-') as t:
        root = Path(t)
        old, _, _ = run(root / 'old', True)
        new, rc, log = run(root / 'new', False)
        assert old == 1 and new == 0 and rc == 0, (old, new, rc, log)
        mw_root = root / 'mw'
        base.setup(mw_root)
        seed = mw_root / 'seed_app.txt'; seed.write_text(SEED)
        rc, _, _, _, log = base.launch(mw_root, 'seeded', args=['BOOT_SEED_APP=' + str(seed)], carbon=False)
        mw_app = Path(str(mw_root / 'seeded') + '.user/app.txt')
        assert rc == 0 and mw_app.read_text() == SEED and not (mw_app.parent / 'Carbon/app.txt').exists(), log
        missing(root / 'miss')
    print(f'ORIGINAL: {old}/1 Carbon-path failure; fixed: {new}/1; MW root path PASS; missing file exit 2\nrun_guarded_seedapp_test PASS')


if __name__ == '__main__':
    main()

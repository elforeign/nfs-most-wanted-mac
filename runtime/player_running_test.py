#!/usr/bin/env python3
"""




















"""
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SCRIPT = (ROOT / 'player_running.sh').read_text()
SUFFIX = '/qwfake/NFSMW.app/Contents/MacOS/NFSMW'
CSUFFIX = '/qwfake/NFS Carbon Native.app/Contents/MacOS/NFSCarbon'
COMBINED_SUFFIX = '/qwfake/NFS Most Wanted + Carbon Native.app/Contents/MacOS/NFSCombined'


def make_app(d, suffix):
    g = Path(d + suffix)
    g.parent.mkdir(parents=True)
    shutil.copy('/bin/sleep', g)
    subprocess.run(['codesign', '-f', '-s', '-', str(g)], capture_output=True)
    return g


def spawn(cmd, orphan):
    """Start cmd; orphan=True reparents it to launchd. Returns its pid."""
    if orphan:
        out = subprocess.run(['sh', '-c', cmd + ' >/dev/null 2>&1 & echo $!'], capture_output=True, text=True).stdout
        return int(out.split()[-1])
    return subprocess.Popen(['sh', '-c', 'exec ' + cmd]).pid


def reported(d, script_text):
    return run_script(d, script_text).returncode == 0


def run_script(d, script_text):
    sp = Path(d) / 'port/runtime/player_running.sh'
    sp.parent.mkdir(parents=True, exist_ok=True)
    sp.write_text(script_text)
    env = dict(os.environ, NFS_RUNS=f'{d}/runs', PLAYER_RUNNING_GAME=SUFFIX, PLAYER_RUNNING_CARBON=CSUFFIX,
               PLAYER_RUNNING_COMBINED=COMBINED_SUFFIX)
    return subprocess.run(['sh', str(sp)], capture_output=True, text=True, env=env)


def stop(pid):
    try:
        os.kill(pid, signal.SIGKILL)
    except OSError:
        pass


def cases(script_text, *, combined=False):
    bad = []
    with tempfile.TemporaryDirectory() as d:
        game = make_app(d, SUFFIX)
        (Path(d) / 'runs/slots').mkdir(parents=True)
        pids = []
        try:
            # argv-only: a long sleep whose command line names the bundle path
            p = spawn("sh -c 'sleep 60; :' x/NFSMW.app/Contents/MacOS/NFSMW", True)
            pids.append(p); time.sleep(0.3)
            if reported(d, script_text):
                bad.append('argv-only')
            stop(p)
            # started from a terminal: a child of a shell, in no launcher slot
            p = spawn(f'{game} 60', False); pids.append(p); time.sleep(0.3)
            if not reported(d, script_text):
                bad.append('terminal game')
            (Path(d) / 'runs/slots' / '999998').write_text(f'run {p}\n')
            if reported(d, script_text):
                bad.append('launcher slot child')
            (Path(d) / 'runs/slots/999998').unlink()
            stop(p)
            # orphaned game
            p = spawn(f'{game} 60', True); pids.append(p); time.sleep(0.5)
            if not reported(d, script_text):
                bad.append('orphaned game')
            (Path(d) / 'runs/slots' / '999999').write_text(f'run {p}\n')
            if reported(d, script_text):
                bad.append('launcher slot')
            (Path(d) / 'runs/slots/999999').unlink()
            stop(p)
            time.sleep(0.3)
            if reported(d, script_text):
                bad.append('stopped game')
            # Carbon app (installed or Desktop copy): a process named NFSCarbon inside an .app bundle
            cg = make_app(d, CSUFFIX)
            p = spawn(f"'{cg}' 60", True); pids.append(p); time.sleep(0.5)
            if not reported(d, script_text):
                bad.append('carbon game')
            (Path(d) / 'runs/slots/999997').write_text(f'run {p}\n')
            if reported(d, script_text):
                bad.append('carbon launcher slot')
            (Path(d) / 'runs/slots/999997').unlink()
            stop(p)
            time.sleep(0.3)
            p = spawn("sh -c 'sleep 60; :' x/NFS_Carbon.app/Contents/MacOS/NFSCarbon", True)
            pids.append(p); time.sleep(0.3)
            if reported(d, script_text):
                bad.append('carbon argv-only')
            stop(p)
            if combined:
                g = make_app(d, COMBINED_SUFFIX)
                p = spawn(f"'{g}' 60", False); pids.append(p); time.sleep(0.3)
                r = run_script(d, script_text)
                reported_pid, _, reported_path = r.stdout.rstrip().partition(' ')
                if r.returncode != 0 or reported_pid != str(p) or not reported_path.endswith(COMBINED_SUFFIX):
                    bad.append('combined game')
                slot = Path(d) / 'runs/slots/999996'
                slot.write_text(f'run {p}\n')
                if reported(d, script_text):
                    bad.append('combined launcher slot')
                stop(p); os.waitpid(p, 0)
                pids.remove(p)
                slot.unlink()
                quoting = subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(60)', str(g)])
                p = quoting.pid
                pids.append(p); time.sleep(0.3)
                if reported(d, script_text):
                    bad.append('combined argv-only')
                stop(p)
                quoting.wait()
                pids.remove(p)
            # marker folder of the player's own launcher
            mk = Path(d) / 'runs/player'
            mk.mkdir()
            p = spawn('/bin/sleep 60', False); pids.append(p); time.sleep(0.3)
            (mk / str(p)).write_text('')
            r = run_script(d, script_text)
            if r.returncode != 0 or r.stdout.strip() != f'{p} marker':
                bad.append('marker live')
            stop(p); os.waitpid(p, 0)
            if reported(d, script_text):
                bad.append('marker dead')
            (mk / str(p)).unlink()
            (mk / 'abc').write_text('')
            (mk / f'{os.getpid()}x').write_text('')
            if reported(d, script_text):
                bad.append('marker name')
        finally:
            for p in pids:
                stop(p)
    return bad


good = cases(SCRIPT, combined=True)
OLD = '#!/bin/sh\n[ -n "$(pgrep -fl NFSMW.app/Contents/MacOS 2>/dev/null)" ]\n'
obad = cases(OLD)
nofilter = SCRIPT.replace('case "$ours" in *" $p "*) continue;; esac', ':')
assert nofilter != SCRIPT
fbad = cases(nofilter)
# the rule before this change: the game's parent had to be launchd
PPID_LINE = '        path=$(ps -p "$p" -o comm= 2>/dev/null) || continue\n'
assert PPID_LINE in SCRIPT
launchd = SCRIPT.replace(PPID_LINE, '        [ "$(ps -p "$p" -o ppid= 2>/dev/null | tr -d " ")" = 1 ] || continue\n' + PPID_LINE)
lbad = cases(launchd)
# the script before the Carbon rule: only NFSMW is looked for
nocarbon = SCRIPT.replace("pgrep -x 'NFSMW|NFSCarbon|NFSCombined'", 'pgrep -x NFSMW')
assert nocarbon != SCRIPT
cbad = cases(nocarbon)
print(f'player_running no-Carbon copy: {len(cbad)} failed cases {cbad}')
print(f'player_running good script: {15 - len(good)}/15 cases' + (f' FAILED {good}' if good else ''))
print(f'player_running old-pattern copy: {len(obad)} failed cases {obad}')
print(f'player_running launchd-parent copy: {len(lbad)} failed cases {lbad}')
print(f'player_running filter-removed copy: {len(fbad)} failed cases {fbad}')
ok = (not good and 'argv-only' in obad and lbad == ['terminal game']
      and cbad == ['carbon game']
      and set(fbad) == {'launcher slot', 'launcher slot child', 'carbon launcher slot'})
print('player_running_test: PASS' if ok else 'player_running_test: FAIL')
sys.exit(0 if ok else 1)

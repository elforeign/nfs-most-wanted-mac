#!/usr/bin/env python3
"""Run the production suite scheduler on scratch pass/skip/fail fixtures.
Proof: production 0 failures / 10 scenarios, old runner fails both missing-input cases.
Permissive default fails 1 case; disabling strict or allowing every required
skip fails 2; hiding skip reasons fails 3.
Timeout cases compare invocation order, attempt counts and final results against broken controls.
No real feature tests, assets, game, GPU or sockets are invoked by this fixture.
"""
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile

RT=Path(__file__).resolve().parent

def exercise(script):
    with tempfile.TemporaryDirectory(prefix='offline-noskip-') as d:
        root=Path(d);rt=root/'runtime';rt.mkdir();(root/'tools').mkdir()
        (rt/'offline_tests.sh').write_text(script)
        (rt/'env.sh').write_text('nfs_need_py() { :; }\n')
        (rt/'owner_hold.sh').write_text('')
        (root/'tools/gen_tables.py').write_text('')
        # Use actual release names so the real release list participates in the proof.
        (rt/'fsauto_test.py').write_text('print("SKIP: fixture input missing"); raise SystemExit(3)\n')
        (rt/'maxperf_career_test.py').write_text('print("fixture passed")\n')
        (rt/'optional_test.py').write_text('print("SKIP: optional fixture"); raise SystemExit(3)\n')
        (rt/'private_input_test.py').write_text('print("SKIP: input missing: inputs/private fixture"); raise SystemExit(3)\n')
        (rt/'broken_test.py').write_text('print("fixture failure"); raise SystemExit(1)\n')
        cases=[('default skip',None,['fsauto_test'],1,'OFFLINE FAIL: fsauto_test'),
               ('strict skip','1',['fsauto_test'],1,'OFFLINE FAIL: fsauto_test'),
               ('zero skip','0',['fsauto_test'],0,'OFFLINE PASS'),
               ('strict optional','1',['optional_test'],0,'SKIPPED: optional_test'),
               ('strict pass','1',['maxperf_career_test'],0,'OFFLINE PASS (1 tests'),
               ('strict failure','1',['broken_test'],1,'OFFLINE FAIL: broken_test'),
               ('required input missing','1',['maxperf_career_test','private_input_test'],0,'; INPUT-MISSING: private_input_test)'),
               ('required skip','0',['maxperf_career_test','optional_test'],3,'OFFLINE BLOCKED: required checks skipped: optional_test'),
               ('required mixed skips','1',['maxperf_career_test','private_input_test','optional_test'],3,
                'OFFLINE BLOCKED: required checks skipped: optional_test'),
               ('required omitted','0',['maxperf_career_test'],3,'OFFLINE BLOCKED: required check not scheduled: optional_test')]
        failures=0
        for label,strict,names,rc,line in cases:
            env=dict(os.environ,TOOLS_PY=sys.executable,OFFLINE_FAIL_LOGS=str(root/'fail-logs'),TMPDIR=str(root),OFFLINE_JOBS='1')
            for key in ('NFS_TESTS_NOSKIP','OFFLINE_TESTS_PLAN','OFFLINE_SERIAL_TESTS','OFFLINE_REQUIRED_TESTS'):
                env.pop(key,None)
            if strict is not None:env['NFS_TESTS_NOSKIP']=strict
            if label.startswith('required '):
                env['OFFLINE_REQUIRED_TESTS'] = {
                    'required input missing': 'maxperf_career_test private_input_test',
                    'required mixed skips': 'private_input_test optional_test',
                }.get(label, 'optional_test')
            p=subprocess.run(['sh',str(rt/'offline_tests.sh'),*names],cwd=root,env=env,capture_output=True,text=True,timeout=30)
            ok=p.returncode==rc and line in p.stdout
            if label=='strict optional' and ok:
                ok='SKIP: optional fixture' in p.stdout
            if 'private_input_test' in names and ok:
                ok=('private_input_test INPUT-MISSING ' in ' '.join(p.stdout.split())
                    and 'SKIP: input missing: inputs/private fixture' in p.stdout
                    and (rc != 0 or 'OFFLINE PASS (1 tests ' in p.stdout)
                    and (rc != 3 or p.stdout.splitlines()[-1] == line))
            if label in ('default skip','strict skip') and ok:
                logs=list((root/'fail-logs').glob('fsauto_test.*.log'))
                ok=bool(logs) and 'release-critical test fsauto_test skipped' in logs[0].read_text()
            if not ok:print(label+': '+p.stdout[-1500:]+p.stderr[-500:])
            failures+=not ok
        return failures


def timeout_case(script, case):
    with tempfile.TemporaryDirectory(prefix='offline-timeout-') as tmp:
        root = Path(tmp)
        rt = root / 'runtime'
        rt.mkdir()
        (root / 'tools').mkdir()
        (root / 'tools/gen_tables.py').touch()
        (rt / 'env.sh').write_text('nfs_need_py() { :; }\n')
        (rt / 'owner_hold.sh').touch()
        (rt / 'offline_serial.txt').write_text('last_test\n')
        runner = rt / 'offline_tests.sh'
        runner.write_text(script)
        size = {'four': 4, 'three': 3}.get(case, 1)
        tests = [f't{i}_test' for i in range(size)]
        for name in tests + ['last_test']:
            (rt / (name + '.py')).write_text("""from pathlib import Path
import os, time
name = Path(__file__).stem
case = os.environ['CASE']
attempt = 1 + len(list(Path('.').glob(name + '.attempt-*')))
Path(f'{name}.attempt-{attempt}').touch()
def record(event):
    with open('events', 'a') as f:
        print(name, attempt, event, file=f)
record('start')
if name != 'last_test' and (attempt == 1 or case == 'twice'):
    if case == 'watchdog':
        time.sleep(20)
    print('subprocess.TimeoutExpired: fixture timed out after 240 seconds')
    if case == 'assertion':
        print('AssertionError')
    raise SystemExit(1)
record('end')
""")
        env = dict(os.environ, TOOLS_PY=sys.executable, NFS_RUNS=tmp, OT_DIR=tmp, OT_TIMES='',
                   OFFLINE_JOBS='3', OFFLINE_TIMES='-', OFFLINE_TEST_LIMIT='5' if case == 'watchdog' else '30',
                   OFFLINE_FAIL_LOGS=str(root / 'logs'), TMPDIR=tmp, CASE=case)
        for key in ('OFFLINE_TESTS_PLAN', 'OFFLINE_SERIAL_TESTS', 'OFFLINE_REQUIRED_TESTS', 'OT_BATCH_DIR'):
            env.pop(key, None)
        args = ['--one', tests[0]] if case == 'direct' else tests + ['last_test']
        run = subprocess.run(['sh', str(runner), *args], cwd=root, env=env, text=True,
                             capture_output=True, timeout=45)
        events = (root / 'events').read_text().splitlines()
        if case == 'direct':
            verdict = (root / 't0_test.result').read_text().strip()
            ok = run.returncode == 0 and verdict == 'PASS'
        else:
            fail = case in ('four', 'assertion', 'twice')
            verdict = run.stdout.splitlines()[-1]
            ok = run.returncode == int(fail) and verdict.startswith('OFFLINE FAIL:' if fail else 'OFFLINE PASS (')
        retry = case not in ('four', 'assertion')
        tail = []
        if retry:
            for name in tests:
                tail.append(name + ' 2 start')
                if case != 'twice':
                    tail.append(name + ' 2 end')
        first = sorted(name + ' 1 start' for name in tests)
        if sorted(events[:size]) != first:
            return False
        if case != 'direct':
            tail = ['last_test 1 start', 'last_test 1 end'] + tail
        result = 'TIMEOUT' if case == 'twice' else 'PASS'
        pairs = re.findall(r'^(\w+) +TIMEOUT \d+s, alone: ' + result + r' \d+s$', run.stdout, re.M)
        return ok and events[size:] == tail and pairs == (tests if retry else [])


def timeout_controls(script):
    controls = [
        ('three', '-le 3', '-le 2'),
        ('four', '-le 3', '-le 4'),
        ('watchdog', 'touch "$OT_DIR/$job.expired"', ':'),
        ('twice', 'then r=FAIL; echo "$r"', 'then r=PASS; echo "$r"'),
        ('assertion', '{ timeout=0 }', '{ next }'),
        ('direct', 'exec sh "$self" --one "$n" --alone', 'exit 0'),
        ('three', 'export OT_BATCH_DIR=$OT_DIR', 'unset OT_BATCH_DIR'),
        ('three', 'alone: %s', 'retry: %s'),
    ]
    for case, old, new in controls:
        assert timeout_case(script, case), case
        assert not timeout_case(script.replace(old, new), case), (case, old)
    print(f'timeout: {len(controls)} checks passed, all broken controls rejected')


def main():
    script=(RT/'offline_tests.sh').read_text()
    timeout_controls(script)
    line='[ "${NFS_TESTS_NOSKIP:-1}" = 1 ]'
    assert script.count(line)==1
    reason='echo "${reason:-SKIP: exit 3 without a reported reason}"'
    assert script.count(reason)==1
    required='[ -n "$required_skips" ]'
    assert script.count(required)==1
    for label,body,want in [('production',script,0),
                            ('permissive-default',script.replace(line,'[ "${NFS_TESTS_NOSKIP:-0}" = 1 ]'),1),
                            ('strict-disabled',script.replace(line,'[ 0 = 1 ]'),2),
                            ('reason-hidden',script.replace(reason,'echo "reason hidden"'),3),
                            ('all-skips-allowed',script.replace(required,'[ 0 = 1 ]'),2)]:
        failures=exercise(body)
        print('%s: %d failures / 10 scenarios'%(label,failures))
        assert failures==want,(label,failures)

if __name__=='__main__':main()

#!/usr/bin/env python3
"""Run the production suite scheduler on scratch pass/skip/fail fixtures.
Proof: production 0 failures / 10 scenarios, old runner fails both missing-input cases.
Permissive default fails 1 case; disabling strict or allowing every required
skip fails 2; hiding skip reasons fails 3.
No real feature tests, assets, game, GPU or sockets are invoked by this fixture.
"""
from pathlib import Path
import os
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

def main():
    script=(RT/'offline_tests.sh').read_text()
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

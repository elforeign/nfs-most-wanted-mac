#!/usr/bin/env python3
"""Acceptance reader and passive qrsplit.c probe, no private assets or game.
The compiled x360.m frame hook and qrsplit.c probe generate both finish orders;
unrelated water/shadow callbacks are stubs. Each missing-stage prefix must
fail at that stage. Broken slot mapping must fail split-race; diagnostics off
must make zero clock calls and preserve all guest bytes. Live proof is recorded
in splitflow_check.py's header, separately from these synthetic lifecycle inputs.
The streaming probe must retain an exclusively needed road through a 25 m
drive. Its section-drop control must preserve P1's section and fail the replay.
"""
import importlib.util
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('splitflow_check', ROOT/'runtime/splitflow_check.py')
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

STREAM_PROBE = r'''
#include "streaming.c"

#define REQUIRE(x) do { if (!(x)) { fprintf(stderr, "streaming probe: %s\n", #x); exit(1); } } while (0)

volatile uint64_t perf_nframes;
uint32_t galloc(uint32_t n) {
    static uint32_t next = 0x400000;
    uint32_t address = next;
    next += n;
    return address;
}

uint32_t call_guest(Cpu *c, uint32_t fn, int n, const uint32_t *args) {
    if (fn == 0x00686AD0u) return c->ecx == 0x340000 ? 0x341000 : 0x351000;
    if (fn == 0x007236E0u) {
        REQUIRE(n == 1 && args[0] == 1210 && c->ecx == TS);
        return 1250;
    }
    REQUIRE(fn == FN_FIND_DRIVABLE && n == 1 && args[0] && c->ecx == VSM);
    return 0x360000;
}

void f_007310B0_orig(Cpu *c) { }
void f_0072DD70_orig(Cpu *c) { }
void f_007317A0_orig(Cpu *c) { }
void f_0072D9C0_orig(Cpu *c) { }
void f_00730460_orig(Cpu *c) { }

int main(int argc, char **argv) {
    int control = argc > 2;
    G = calloc(1, 16 * 1024 * 1024);
    M32(0x00925E90) = 6;
    M32(0x009885E0) = 0x305000;
    M32(0x30502C) = 3;
    M32(0x0092D884) = 2;
    M32(0x0092D87C) = 0x300000;
    M32(0x300000) = 0x310000;
    M32(0x300004) = 0x320000;
    M32(0x32001c) = 1;
    M32(0x30fff8) = 0x340000;
    M32(0x31fff8) = 0x350000;
    M32(0x34004c) = M32(0x35004c) = 1;
    M32(0x3500c4) = 0x35204c;
    M32(0x35204c) = 0x008ABAC8;
    M32(0x3520fc) = 4;
    M32(0x009203B0) = 0x306000;
    M8(ENTRY0 + 0x1C) = M8(ENTRY1 + 0x1C) = 1;
    M16(ENTRY0 + 0x1E) = 511;
    M16(ENTRY1 + 0x1E) = M16(0x36000C) = 1210;
    uint32_t p1 = 0x370000, p2 = p1 + 0x5C;
    M32(TS) = p1;
    M32(TS + 4) = M32(TS + 0x2C0) = 2;
    M32(TS + 0x2C4) = p2;
    M32(TS + 0x2C8) = p1;
    M32(TS + 0x848) = 0xA8C;
    M32(TS + 0x84C) = 0x380000;
    M16(p1 + 8) = 511;
    M16(p2 + 8) = 1250;
    M8(p1 + 0xB) = 1;
    M8(p2 + 0xB) = 2;
    M32(p1 + 0xC) = M32(p2 + 0xC) = 4;
    M8(0x380000 + 1250 / 8) = 1 << (1250 % 8);
    M32(VSM + 0x60 + 4 * 1210) = 0x361000;
    M32(0x361004) = 1;
    M32(0x009B38A0) = 0x390000;
    M32(0x390000 + 4 * 1210) = 1;

    Cpu c = {.ecx = TS};
    f_007310B0(&c);
    f_0072DD70(&c);
    REQUIRE(!events && M8(p2 + 0xB) == 2);
    diag_on = 1;
    f_007310B0(&c);
    f_0072DD70(&c);
    REQUIRE(M8(p2 + 0xB) == 2); // both players still at the grid
    MF32(ENTRY0) = MF32(0x341008) = 550;
    split_stream_drop(511);
    REQUIRE(M8(p1 + 0xB) == 1); // the control cannot remove a P1 section
    f_0072DD70(&c);
    if (control) {
        REQUIRE(M32(TS + 0x2C0) == 1 && M32(TS + 0x2C4) == p1 && M8(p1 + 0xB) == 1);
        REQUIRE(M8(p2 + 0xB) == 0 && M8(0x380000 + 1250 / 8) == 0);
        // SwitchZones unloads this no-longer-needed entry.
        M32(p2 + 0xC) = M32(0x361004) = M32(0x390000 + 4 * 1210) = M32(0x3520fc) = 0;
    } else {
        REQUIRE(M32(TS + 0x2C0) == 2 && M8(p2 + 0xB) == 2);
    }
    M32(0x306028) = 1;
    f_007310B0(&c);
    diag_event("scripted %s down", argv[1]);
    for (unsigned tick = 2; tick <= 27; ++tick) {
        M32(0x306028) = tick;
        MF32(0x351008) = (float)(tick - 1);
        f_007310B0(&c);
    }
    free(G);
    return 0;
}
'''


def stream_regression(tmp, command, log):
    source, binary = tmp/'stream_probe.c', tmp/'stream_probe'
    source.write_text(PROBE + STREAM_PROBE)
    build = subprocess.run([*command[:-3], str(source), '-o', str(binary)], capture_output=True, text=True)
    assert build.returncode == 0, build.stderr[-3000:]
    watch, control = check.distant_settings(), check.distant_settings(1250)
    assert len(watch) == len(control)
    assert [(a, b) for a, b in zip(watch, control) if a != b] == [
        ('BOOT_DIAG_SPLIT_STREAM=watch', 'BOOT_DIAG_SPLIT_STREAM=1250')]
    for plan in (watch, control):
        assert 'BOOT_PAD2=sim:xbox' in plan and 'BOOT_AUTODRIVE=1' in plan
        assert all(len(t) <= 31 for t in plan[-1].removeprefix('BOOT_KEYS=seq:').split(','))
    for args, value in (([], 'watch'), (['drop'], '1250')):
        env = dict(os.environ, BOOT_DIAG_SPLIT_STREAM=value, NFS_WORLD_STREAMING='ahead')
        run = subprocess.run([str(binary), check.DISTANT_THROTTLE, *args], env=env, capture_output=True, text=True)
        assert run.returncode == 0, run.stderr[-3000:]
        events = run.stdout
        log.write_text(events)
        result = []
        assert check.check_distant(log, result.append) == (not args), result
        if args:
            assert 'drop section=1250 need=2 state=4' in events
            assert 'section 1250 need=0 state=0 scenery=0 collision=0' in result[-1], result
        else:
            assert 'P2 moved 25.00 m' in result[-1], result
            for edge, reason in (
                (events.replace('tick=7 ', 'tick=8 ', 1), 'missing simulation tick'),
                (re.sub(r'(tick=7 [^\n]*)wheels=4', r'\g<1>wheels=3', events), '3 grounded wheels'),
                (events.replace('need=2 state=4', 'need=3 state=4'), 'need=3'),
                (events.replace('p1=550.000,', 'p1=499.000,'), 'P1 only 499.0 m away'),
            ):
                log.write_text(edge)
                result = []
                assert not check.check_distant(log, result.append) and reason in result[-1], result

PROBE = r'''
#include "host.h"
#include <stdarg.h>
#include <stdlib.h>
uint8_t *G; int diag_on, pads=2, views; unsigned captures, handles=12, clocks, events;
uint64_t host_ticks(void){++clocks;return (uint64_t)clocks*1000000000ull;}
int pad_count(void){return pads;}
unsigned threads_handle_count(void){return handles;}
unsigned split_capture_resources(void){return captures;}
int split_view_rect(uint32_t view,uint32_t *r){(void)view;(void)r;return views==2;}
void diag_event(const char *fmt,...){if(!strncmp(fmt,"x360:",5))return;printf("f%u t1 ",++events);va_list a;va_start(a,fmt);vprintf(fmt,a);va_end(a);puts("");}
static int sequence_failed,stopped,step;static uint64_t step_start;
'''
FRAME = r'''
#define F32(a) MF32(a)
#define TIME_OF_DAY_PTR 0x500000u
#define GAMEFLOW_STATE 0x925E90u
#define SHADOW_FOCUS_FAR 0x500010u
#define SHADOW_FOCUS_ANGLE 0x500014u
#define SHADOW_WIDTH 0x500018u
#define X360E_SHADOW_FOCUS_FE 0.0f
#define X360E_SHADOW_FOCUS_RACE 0.0f
static int fit;
static void mat_water_frame(void){}
static void shadow_options(void){}
static void test_sun(void){}
static void test_shadow_switch(void){}
static void put_float(uint32_t p,float v){(void)p;(void)v;}
'''
POST = r'''
#define REQUIRE(x) do{if(!(x)){fprintf(stderr,"probe failed: %s\n",#x);exit(1);}}while(0)
static void snapshot(void){
 uint8_t *before=malloc(16*1024*1024);memcpy(before,G,16*1024*1024);
 x360_frame();REQUIRE(!memcmp(before,G,16*1024*1024));free(before);
}
static void package(const char *name){strcpy((char*)G+0x112000,name);M8(0x111028)=1;}
static void fe(void){
 M32(0x925E90)=3;M32(0x988600+0x2c)=0;M32(0x92D884)=0;views=captures=0;
 M32(0x111020)=1;
 package("MainMenu.fng");snapshot();REQUIRE(!qrsplit_accept_ready("split")&&!qrsplit_accept_ready("finished")&&!qrsplit_accept_ready("solo"));REQUIRE(qrsplit_accept_ready("quit"));
 captures=1;REQUIRE(!qrsplit_accept_ready("quit"));captures=0;
}
static void p2_menu(unsigned old, unsigned port, const char *name){
 diag_event("padguest: ownership player=1 old=%u port=%u queue=00320000",old,port);
 M8(0x100000)=2;M8(0x10012c)=4;M32(0x111020)=port==1?2:255;package(name);snapshot();
}
static void race(int split){
 M32(0x925E90)=6;M32(0x988600+0x2c)=3;M8(0x100000)=2;M8(0x10012c)=split?4:0;
 M32(0x92D884)=split?2:1;views=split?2:0;captures=split?36:0;
 M32(0x300000)=split?0x320000:0x310000;M32(0x300004)=0x310000;
 M8(0x200018+0x21)=M8(0x2001ac+0x21)=0;MF32(0x200018+0x18)=MF32(0x2001ac+0x18)=0;package("none");snapshot();
 REQUIRE(qrsplit_accept_ready(split?"split":"solo"));REQUIRE(!qrsplit_accept_ready("finished"));
 M32(0x9885c8)=1;REQUIRE(!qrsplit_accept_ready(split?"split":"solo"));M32(0x9885c8)=0;
 M32(0x98862c)=4;REQUIRE(!qrsplit_accept_ready(split?"split":"solo"));M32(0x98862c)=3;
}
int main(int argc,char **argv){
 unsigned winner=argc>1?atoi(argv[1]):1;
 G=calloc(1,16*1024*1024);
 // Off path is cheaper than a clock read, including single-pad diagnostic runs.
 snapshot();REQUIRE(clocks==0&&events==0);diag_on=1;pads=1;snapshot();REQUIRE(clocks==0&&events==0);pads=2;
 M32(0x91CF90)=0x100000;M32(0x91CADC)=0x110000;M32(0x110000)=0x110100;
 M32(0x1101e4)=0x111000;M32(0x111020)=1;M32(0x11100c)=0x112000;
 M32(0x9885e0)=0x988600;M32(0x91E000)=0x200000;
 M32(0x92D87c)=0x300000;M32(0x300000)=0x310000;M32(0x300004)=0x320000;
 M32(0x31001c)=0;M32(0x32001c)=1;M32(0x30fff8)=0x340000;M32(0x31fff8)=0x350000;
 // IPlayer's +18 is deliberately poisoned: the actual GetSimable thunk reads -8.
 M32(0x310018)=M32(0x320018)=0xdeadbeef;
 M32(0x92FEB4)=0x330000;M32(0x92FEBC)=2;
 M32(0x330000)=17;M32(0x330004)=0x340000;M32(0x330008)=29;M32(0x33000c)=0x350000;
 M32(0x201958)=2;M32(0x200018)=17;M32(0x2001ac)=29;
 M32(0x200028)=winner==1?1:2;M32(0x2001bc)=winner==2?1:2;
 M32(0x8EF998)=2;M32(0x9142D0)=0x400000;M32(0x9142D4)=0x410000;
 M32(0x400024)=0x420000;M32(0x410024)=0x430000;
 M32(0x420000)=0x8995c8;M32(0x430000)=0x899610;M8(0x42004c)=M8(0x43004c)=1;
 M32(0x420058)=0x440000;M32(0x420068)=0;M32(0x420080)=~0u;
 M32(0x430058)=0x450000;M32(0x430068)=1;M32(0x430070)=0x460000;M32(0x430080)=2;
 unsigned e,v;qs_audio(0,&e,&v);REQUIRE(e==1&&v==1);qs_audio(1,&e,&v);REQUIRE(e==1&&v==2);
 REQUIRE(qs_racer(0x310000)==0x200018&&qs_racer(0x320000)==0x2001ac);
 // Reversing list order does not reverse either diagnostic identity.
 M32(0x300000)=0x320000;M32(0x300004)=0x310000;
 fe();
 p2_menu(255,1,"Car_Select.fng");p2_menu(1,255,"PressStart.fng");p2_menu(255,1,"Car_Select.fng");
 race(1);snapshot();
 step_start=10;wait_step("pad2wait:split",20);REQUIRE(step==1&&!stopped);
 step=0;step_start=10;wait_step("pad2wait:finished",20);REQUIRE(!step&&!stopped);
 wait_step("pad2wait:finished",12009);REQUIRE(!step&&!stopped);
 wait_step("pad2wait:finished",12010);REQUIRE(!step&&stopped==1&&sequence_failed);
 sequence_failed=stopped=0;wait_step("pad2wait:solo",1810);REQUIRE(!step&&stopped==1&&sequence_failed);
 sequence_failed=stopped=0;
 diag_event("scripted pad2:128 down (car 10.0 m/s)");
 package("Pause_Main.fng");M32(0x98862c)=4;snapshot();
 package("none");M32(0x98862c)=3;snapshot();
 M8((winner==1?0x200018:0x2001ac)+0x21)=1;MF32((winner==1?0x200018:0x2001ac)+0x18)=100;snapshot();REQUIRE(!qrsplit_accept_ready("finished"));
 M8((winner==2?0x200018:0x2001ac)+0x21)=1;MF32((winner==2?0x200018:0x2001ac)+0x18)=100;snapshot();REQUIRE(qrsplit_accept_ready("finished"));
 package("PostRace_Results.fng");snapshot();REQUIRE(qrsplit_accept_ready("results"));
 M8(0x111028)=0;REQUIRE(!qrsplit_accept_ready("results"));M8(0x111028)=1;
 diag_event("split lifecycle: restart invalidated both capture and post banks (006308E0)");
 race(1);fe();race(0);fe();p2_menu(255,1,"Car_Select.fng");race(1);fe();
 step=stopped=sequence_failed=0;wait_step("pad2wait:quit",20);REQUIRE(step==1&&stopped==1);
 free(G);return 0;
}
'''


def main():
    source = '// Passive acceptance evidence.' + (ROOT/'runtime/qrsplit.c').read_text().split('// Passive acceptance evidence.', 1)[1].split('typedef void (*QsFn)', 1)[0]
    frame = re.search(r'void x360_frame\(void\) \{.*?\n\}', (ROOT/'runtime/x360.m').read_text(), re.S)[0]
    user = (ROOT/'runtime/user32.m').read_text()
    branch = user.split('    } else if (!strncmp(tok, "pad2wait:", 9)) {', 1)[1].split('    } else if (!strncmp(tok, "pad:", 4)', 1)[0]
    terminate = '[NSApp performSelector:@selector(terminate:) withObject:nil];'
    assert branch.count(terminate) == 2
    wait = 'static void wait_step(const char *tok,uint64_t frame){if(sequence_failed)return;\n' + branch.replace(terminate, '++stopped;') + '\n}\n'
    with tempfile.TemporaryDirectory(prefix='splitflow-test-') as tmp:
        tmp = Path(tmp)
        c = tmp/'probe.c'; exe = tmp/'probe'; log = tmp/'events.log'
        c.write_text(PROBE + source + FRAME + frame + wait + POST)
        command = ['clang', '-std=c11', '-O1', '-g', '-fsanitize=address,undefined', '-fno-sanitize-recover=all',
                   '-I'+str(ROOT/'runtime'), '-I'+str(ROOT/'recomp'), str(c), '-o', str(exe)]
        build = subprocess.run(command, capture_output=True, text=True)
        assert build.returncode == 0, build.stderr[-3000:]
        for winner in (1, 2):
            run = subprocess.run([str(exe), str(winner)], capture_output=True, text=True)
            assert run.returncode == 0, run.stderr[-3000:]
            log.write_text(run.stdout)
            output = []
            assert check.check(log, winner, output.append), output
            assert output[-1].startswith('SPLITFLOW PASS 18/18'), output[-1]
            assert 'engines=1 voices=2' in next(s for s in output if s.startswith('p2-audio='))
            # Truncate each arrival: every stage must fail closed at its own name.
            for arrival in output[:-1]:
                stage = arrival.split('=', 1)[0]
                if stage == 'p2-audio':
                    log.write_text(run.stdout.replace('voices=2', 'voices=0'))
                    failed = []
                    assert not check.check(log, winner, failed.append)
                    assert 'first missing: p2-audio' in failed[-1], failed[-1]
                    continue
                line = int(re.search(r'events\.log:(\d+)', arrival)[1])
                log.write_text('\n'.join(run.stdout.splitlines()[:line-1])+'\n')
                failed = []
                assert not check.check(log, winner, failed.append), stage
                assert f'first missing: {stage}' in failed[-1], failed[-1]
            log.write_text(run.stdout)
            assert not check.check(log, 3-winner, lambda _: None), 'wrong finish order passed'
            log.write_text(run.stdout.replace('flags=00/00/00/00', 'flags=00/01/00/00'))
            assert not check.check(log, winner, lambda _: None), 'DNF counted as a finish'
            # Keep all menus and races, including the join before the later split.
            events = run.stdout.splitlines()
            joins = [i for i, event in enumerate(events) if 'ownership player=1 old=255 port=1' in event]
            assert len(joins) == 3
            rejoin = joins[1]
            log.write_text('\n'.join(events[:rejoin] + events[rejoin+1:])+'\n')
            failed = []
            assert not check.check(log, winner, failed.append)
            assert failed[-1] == 'SPLITFLOW FAIL 3/18 first missing: p2-rejoin', failed[-1]
            # A later FE, one-player race or split race cannot fill an earlier gap.
            for old, new, stage in [('package=MainMenu.fng', 'package=Missing.fng', 'fe'),
                                     ('captures=0 locals=0', 'captures=1 locals=0', 'fe'),
                                     ('restart invalidated', 'restart omitted', 'restart'),
                                     ('handles=12 captures=0 locals=0 views=0', 'handles=13 captures=0 locals=0 views=0', 'quit-fe')]:
                changed = run.stdout.replace(old, new, 1)
                log.write_text(changed); failed = []
                assert not check.check(log, winner, failed.append), old
                assert f'first missing: {stage}' in failed[-1], failed[-1]
        for winner in (1, 2):
            for broken in (False, True):
                plan = check.settings(winner, broken)
                assert 'BOOT_RACE=0' in plan and 'BOOT_AUTODRIVE=2' in plan and 'BOOT_KEYS_STRICT=1' in plan
                assert 'BOOT_PAD=sim:xbox' in plan and 'BOOT_PAD2=sim:xbox,ry=0.8,rt=1' in plan
                assert all(len(t) <= 31 for t in plan[-1].removeprefix('BOOT_KEYS=seq:').split(','))
            normal = check.settings(winner)[-1].removeprefix('BOOT_KEYS=seq:').split(',')
            broken = check.settings(winner, True)[-1].removeprefix('BOOT_KEYS=seq:').split(',')
            assert normal.index('pad2:128') < normal.index('pad2:2') < normal.index('pad2:1')
            assert normal[normal.index('pad2:2'):normal.index('pad2:1')].count('pad2:128') == 1
            index = max(i for i, token in enumerate(normal) if token == 'RETURN')
            assert normal[:index] + normal[index+1:] == broken, 'control changes more than the final quit key'
        for name, old, replacement in [('wrong-simable', 'M32(player - 8)', 'M32(player + 0x18)'),
                                        ('one-finisher', 'return done == 3;', 'return done != 0;')]:
            assert source.count(old) == 1
            c.write_text(PROBE + source.replace(old, replacement) + FRAME + frame + wait + POST)
            build = subprocess.run(command, capture_output=True, text=True)
            assert build.returncode == 0, build.stderr[-2000:]
            broken = subprocess.run([str(exe), '1'], capture_output=True, text=True)
            assert broken.returncode != 0 and 'probe failed' in broken.stderr, name
        old = 'if (diag_on) qrsplit_diag_frame();'
        assert frame.count(old) == 1
        c.write_text(PROBE + source + FRAME + frame.replace(old, '(void)0;') + wait + POST)
        build = subprocess.run(command, capture_output=True, text=True)
        assert build.returncode == 0, build.stderr[-2000:]
        broken = subprocess.run([str(exe), '1'], capture_output=True, text=True)
        assert broken.returncode == 0, broken.stderr[-2000:]
        log.write_text(broken.stdout); failed = []
        assert not check.check(log, 1, failed.append) and 'first missing: fe' in failed[-1], failed
        stream_regression(tmp, command, log)
        print('SPLITFLOW OFFLINE PASS: 2 finish orders at 18/18, 36 missing-stage controls, omitted rejoin 3/18, 3 native mutants, pad2wait timeouts, 16 MiB passive snapshots')
        print('SPLITSTREAM OFFLINE PASS: 25 m, section drop and 4 missing-evidence controls rejected')


if __name__ == '__main__':
    main()

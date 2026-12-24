#!/usr/bin/env python3
"""Car lamps by hour: daynight_carlamps.c's flare scale and _OFF texture swap, without a game launch.

The core fixture checks submitted alpha and width in both views. Normal 0 failures,
unchanged retail polygon 10 failures, disabled grid override 3 failures. Display brightness needs held game captures.
Fixture: lamp level 1 / .5 / 0 on headlight, unbraked/braked brake, reverse and non-car flares, and the
shot-frame diagnostic sum. Normal: 0 failures; broken control (level
fixed at 1, as retail) 5 failures (headlight .5 -> 1, drawn at level 0, ...).
--proof NOON_EVENTS NOON_FRAME MIDNIGHT_EVENTS MIDNIGHT_FRAME reads each run's shot-frame BOOT_DIAG line (sum
of headlight flare strengths): noon head_out must be 0 with head_in > 0; midnight head_out must equal head_in.
Game, race 15.1.1, mustanggt in look-back (front to the camera), shot key+240: noon frame 2946 head_in 4.0000
head_out 0.0000; midnight frame 2947 4.0000/4.0000; broken control (level fixed at 1) noon frame 2946 head_out
4.0000 (exit 1).
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / 'runtime'
SOURCE = RUNTIME / 'daynight_carlamps.c'

HARNESS = r'''
#include "host.h"
#include <stdarg.h>
#include <stdlib.h>
uint8_t *G;
static float scale=1;
float daynight_headlight_scale(void) { return scale; }
static int held;
int postfx_look_variant(const char *s) { return held && !strcmp(s,"headglowoff"); }
int diag_on=1;
static uint64_t frame_now=59;
uint64_t diag_current_frame(void) { return frame_now; }
static float level=1;
float daynight_lamp_level(void) { return level; }
static char last[512];
void diag_event(const char *f,...) { va_list ap; va_start(ap,f); vsnprintf(last,sizeof last,f,ap); va_end(ap); }
int diag_shot_due(uint64_t f) { return f==60 ? 2 : 0; }
static int failures;
#include TEST_SOURCE
#define CHECK(x) do { if(!(x)) { ++failures; printf("FAIL line %d: %s\n",__LINE__,#x); } } while(0)
static int flare(uint32_t ret,uint32_t hash,float s,float *out) {
    Cpu c={.esp=0x1000};
    M32(0x1000)=ret; M32(0x1008)=0x3000; M32(0x3008)=hash; MF32(0x1010)=s;
    int skip=daynight_carlamps_flare(&c); *out=MF32(0x1010); return skip;
}
// A type-zero core as submitted by the game, zero alpha before correction.
static uint32_t bulb(int view,float distance,float facing,float *width) {
    Cpu c={.esp=0x1000,.ebp=0x2000,.ecx=0x4000};
    M32(0x925e90)=6; M32(0x1004)=0x7000;
    M32(0x200c)=0x3000; M32(0x2010)=0x5000; MF32(0x2014)=1;
    M32(0x3008)=LEFT_HEAD; MF32(0x3028)=-facing;
    M32(0x4004)=view; MF32(0x400c)=1700; M32(0x4040)=0x6000;
    MF32(0x5000)=MF32(0x5014)=MF32(0x5028)=MF32(0x6028)=1;
    MF32(0x5038)=distance;
    for(int i=0;i<4;i++){
        MF32(0x7000+16*i)=i&1?.5f:-.5f;
        MF32(0x7004+16*i)=i&2?.5f:-.5f;
        MF32(0x7008+16*i)=distance-1.5f;
        M32(0x7080+4*i)=0x0098633a;
    }
    daynight_head_poly(&c);
    *width=(MF32(0x7010)-MF32(0x7000))*1700/distance;
    return M32(0x7080);
}
int main(void) {
    G=calloc(1,0xa00000); float s;
    const uint32_t ret=0x0074323Au, LH=0x9DB90133u, RH=0xD09091C6u, LB=0x31A66786u, RB=0xBF700A79u, REV=0x7A5B2F25u;
    level=1;
    CHECK(!flare(ret,LH,1,&s) && s==1); CHECK(!flare(ret,LB,.5f,&s) && s==.5f);
    level=.5f;
    CHECK(!flare(ret,RH,1,&s) && s==.5f); CHECK(!flare(ret,RB,.5f,&s) && s==.25f);
    CHECK(!flare(ret,LB,1,&s) && s==1); CHECK(!flare(ret,REV,1,&s) && s==1);
    CHECK(!flare(0x00505F3Du,LH,1,&s) && s==1);
    level=0;
    CHECK(flare(ret,LH,1,&s)); CHECK(flare(ret,LB,.5f,&s)); CHECK(!flare(ret,RB,1,&s) && s==1);
    frame_now=60; flare(ret,LH,1,&s);
    CHECK(strstr(last,"frame=60 ") && strstr(last,"head_in=3.0000 head_out=1.5000"));
    float w;
    CHECK(bulb(1,30,1,&w)==0x0098633a);
    scale=8192;
    held=1; CHECK(bulb(1,30,1,&w)==0x0098633a); held=0;
    CHECK(bulb(1,30,-1,&w)==0x0098633a);
    CHECK((bulb(1,30,.5f,&w)>>24)==0);
    for(int view=1;view<=3;view+=2) {
        CHECK((bulb(view,10,1,&w)>>24)==255 && fabsf(w-25.5f)<.01f);
        CHECK((bulb(view,30,1,&w)>>24)==255 && fabsf(w-8.5f)<.01f);
        CHECK((bulb(view,60,1,&w)>>24)==255 && fabsf(w-4.25f)<.01f);
        CHECK((bulb(view,180,1,&w)>>24)==255 && fabsf(w-2.6f)<.01f);
    }
    // An IntroNis07 frame, with retail's two headlamp bits clear.
    M32(0x9885c8)=0x8000;
    M32(0x834c)=M32(0x913f84)=0x0d0e57fc;
    CHECK(daynight_grid_lamps(1) && M32(0x9b092c)==1);
    CHECK((bulb(1,3,.707107f,&w)>>24)==255);
    CHECK((bulb(1,3,.34202f,&w)>>24)>=100);
    CHECK(bulb(1,3,-.1f,&w)==0x0098633a);
    CHECK((bulb(3,3,.34202f,&w)>>24)==0);
    daynight_grid_lamps(0);
    CHECK(!M32(0x9b092c));
    M32(0x9b092c)=7;
    daynight_grid_lamps(1); daynight_grid_lamps(0);
    CHECK(M32(0x9b092c)==7);
    M32(0x9b092c)=0;
    held=1; CHECK(!daynight_grid_lamps(1) && !M32(0x9b092c)); held=0;
    scale=1; CHECK(!daynight_grid_lamps(1) && !M32(0x9b092c)); scale=8192;
    M32(0x834c)++;
    CHECK(!daynight_grid_lamps(1) && !M32(0x9b092c));
    M32(0x9885c8)=0;
    CHECK(!daynight_grid_lamps(1) && !M32(0x9b092c));
    printf("checks failures=%d\n",failures);
    return failures!=0;
}
'''


def game_proof(noon, noon_frame, midnight, midnight_frame):
    rows = []
    for path, frame in ((noon, noon_frame), (midnight, midnight_frame)):
        with Path(path).open() as stream:
            matches = [line for line in stream if f'daynight_carlamps: frame={frame} ' in line]
        assert len(matches) == 1, 'missing/duplicate shot-frame diagnostic: ' + str(path)
        rows.append({k: float(v) for k, v in re.findall(r'(\w+)=([0-9.]+)', matches[0])})
    day, night = rows
    print('noon head_in=%.4f head_out=%.4f; midnight head_in=%.4f head_out=%.4f' %
          (day['head_in'], day['head_out'], night['head_in'], night['head_out']))
    assert day['head_in'] > 0 and day['head_out'] == 0, 'noon headlights drawn'
    assert night['head_in'] > 0 and night['head_out'] == night['head_in'], 'midnight differs from retail'
    print('PASS daynight_carlamps game frames %d/%d' % (noon_frame, midnight_frame))


def run():
    with tempfile.TemporaryDirectory(prefix='carlamps-') as tmp:
        temp = Path(tmp)
        (temp / 'harness.c').write_text(HARNESS)
        broken = temp / 'broken.c'
        text = SOURCE.read_text()
        broken.write_text(text.replace('float level = daynight_lamp_level(), in', 'float level = 1, in'))
        assert broken.read_text() != text
        cmd = ['clang', '-w', '-std=c11', '-I' + str(RUNTIME), '-I' + str(ROOT / 'recomp'), str(temp / 'harness.c')]
        old = temp / 'old.c'
        old.write_text(text.replace('void daynight_head_poly(Cpu *c) {', 'void daynight_head_poly(Cpu *c) { return;'))
        no_grid = temp / 'no_grid.c'
        no_grid.write_text(text.replace('static int grid_view(void) {', 'static int grid_view(void) { return 0;'))
        results = {}
        for label, source in (('normal', SOURCE), ('broken', broken), ('old', old), ('no_grid', no_grid)):
            binary = temp / label
            subprocess.run(cmd + ['-DTEST_SOURCE="' + str(source) + '"', '-o', str(binary)], check=True)
            results[label] = subprocess.run([str(binary)], capture_output=True, text=True)
            print(label, results[label].stdout.strip().splitlines()[-1])
        if results['normal'].returncode:
            raise AssertionError(results['normal'].stdout)
        assert results['broken'].returncode, 'level fixed at 1 passed'
        assert results['no_grid'].returncode, 'dark grid passed'
        assert results['old'].returncode, 'unchanged type-zero core passed'
    print('PASS daynight_carlamps: flare scale, day skip, shot-frame sum; broken control fails')
    return 0


if __name__ == '__main__':
    if len(sys.argv) == 6 and sys.argv[1] == '--proof':
        game_proof(sys.argv[2], int(sys.argv[3]), sys.argv[4], int(sys.argv[5]))
    else:
        raise SystemExit(run())

#!/usr/bin/env python3
"""Night road quad ahead of the other cars: traffic_headlights.c without a game launch.

Fixture: a player car, a traffic car, a traffic car with both headlights broken and an undrawn entry, at lamp
level .5. Default On (switch unset): one quad (the traffic car), alpha 0x40 -> 0x20, on the road plane,
moved forward by a long nose,
retail colour restored; none in the reflection view, another view, by day, at level 0, outside racing or in the
held `trafficoff` variant. NFS_TRAFFIC_HEADLIGHTS=0: no quad and no guest call. Normal: 0 failures; broken control (night gate
removed, as if retail's day drew it) 1 failure (a quad by day).
"""
from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / 'runtime'
SOURCE = RUNTIME / 'traffic_headlights.c'

HARNESS = r'''
#include "host.h"
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
uint8_t *G;
int diag_on=1;
uint64_t diag_current_frame(void) { return 60; }
void diag_event(const char *f,...) { (void)f; }
static float level=.5f, scale=4096;
float daynight_lamp_level(void) { return level; }
float daynight_headlight_scale(void) { return scale; }
static int held;
int postfx_look_variant(const char *v) { return held && !strcmp(v,"trafficoff"); }
uint32_t galloc(uint32_t n) { (void)n; return 0x8000; }
enum { PLAYER=0x1000, SIM=0x1100, CARS=0x2000, VIEW=0x3000, CAR0=0x4000, INFO0=0x5000,
       GET_SIM=0x700000, GET_ID=0x700010, GET_MATRIX=0x700020 };
static unsigned quads, guest_calls, last_alpha, last_info;
static float last_z, last_x;
uint32_t call_guest(Cpu *c, uint32_t fn, int n, const uint32_t *a) {
    (void)n; ++guest_calls;
    if (fn==GET_SIM) return SIM;
    if (fn==GET_ID) return 77;
    if (fn==GET_MATRIX) { memset(G+a[0],0,0x40); MF32(a[0])=1; MF32(a[0]+0x28)=1; MF32(a[0]+0x38)=10.4f; return 0; }
    if (fn==0x00738180u) { ++quads; last_info=c->ecx; last_alpha=M32(0x00903524u)>>24; last_z=MF32(a[1]+0x38); last_x=MF32(a[1]+0x30); return 0; }
    return 0;
}
static int failures;
#include TEST_SOURCE
#define CHECK(x) do { if(!(x)) { ++failures; printf("FAIL line %d: %s\n",__LINE__,#x); } } while(0)
static void car(unsigned i, uint32_t id, uint32_t state, uint32_t broken) {
    uint32_t c=CAR0+0x100*i, info=INFO0+0x2000*i;
    M32(CARS+4*i)=c; M32(c)=c+0x80; M32(c+0x80+0x18)=GET_MATRIX; M32(c+0x28)=state; M32(c+0x30)=id; M32(c+0x44)=info;
    M32(info+0x1624)=broken; MF32(info+0x1178)=10; MF32(info+0xA0)=i==1?4.f:2.4f;
}
static unsigned draw(uint32_t reflexion, uint32_t type) {
    Cpu c={.esp=0x9000}; quads=0; traffic_headlights_draw(&c,VIEW,reflexion,type); return quads;
}
int main(int argc, char **argv) {
    G=calloc(1,0xA00000);
    M32(0x00925E90u)=6; M32(VIEW+4)=1; M32(0x00903524u)=0x40CCCCCCu;
    M32(0x0092D87Cu)=0x900; M32(0x0092D884u)=1; M32(0x900)=PLAYER; M32(PLAYER)=PLAYER+0x40; M32(PLAYER+0x44)=GET_SIM;
    M32(SIM)=SIM+0x40; M32(SIM+0x40+0x70)=GET_ID;
    M32(0x009B37CCu)=CARS; M32(0x009B37D4u)=4;
    car(0,77,3,0); car(1,5,3,0); car(2,6,3,3); car(3,7,1,0);
    if (argc>1 && !strcmp(argv[1],"off")) {
        CHECK(draw(0,0)==0 && guest_calls==0);
    } else {
        CHECK(draw(0,0)==1 && last_info==INFO0+0x2000 && last_alpha==0x20);
        CHECK(last_z>10.02f && last_z<10.04f);
        CHECK(last_x>1.49f && last_x<1.51f);   // a 4 m nose moves the quad 1.5 m forward
        CHECK(M32(0x00903524u)==0x40CCCCCCu);
        CHECK(draw(1,0)==0); CHECK(draw(0,2)==0);
        M32(VIEW+4)=2; CHECK(draw(0,0)==0); M32(VIEW+4)=1;
        M32(0x00925E90u)=3; CHECK(draw(0,0)==0); M32(0x00925E90u)=6;
        level=0; CHECK(draw(0,0)==0); level=1; CHECK(draw(0,0)==1 && last_alpha==0x40);
        held=1; CHECK(draw(0,0)==0); held=0;
        scale=1; CHECK(draw(0,0)==0);
    }
    printf("checks failures=%d\n",failures);
    return failures!=0;
}
'''


def run():
    with tempfile.TemporaryDirectory(prefix='traffichead-') as tmp:
        temp = Path(tmp)
        (temp / 'harness.c').write_text(HARNESS)
        broken = temp / 'broken.c'
        text = SOURCE.read_text()
        broken.write_text(text.replace('    if (!(daynight_headlight_scale() > 1)) return;', ''))
        assert broken.read_text() != text
        cmd = ['clang', '-w', '-std=c11', '-I' + str(RUNTIME), '-I' + str(ROOT / 'recomp'), str(temp / 'harness.c')]
        on = {k: v for k, v in os.environ.items() if k != 'NFS_TRAFFIC_HEADLIGHTS'}
        off = dict(os.environ, NFS_TRAFFIC_HEADLIGHTS='0')
        results = {}
        for label, source in (('normal', SOURCE), ('broken', broken)):
            binary = temp / label
            subprocess.run(cmd + ['-DTEST_SOURCE="' + str(source) + '"', '-o', str(binary)], check=True)
            results[label] = subprocess.run([str(binary)], capture_output=True, text=True, env=on)
            print(label, results[label].stdout.strip().splitlines()[-1])
        unset = subprocess.run([str(temp / 'normal'), 'off'], capture_output=True, text=True, env=off)
        print('off', unset.stdout.strip().splitlines()[-1])
        if results['normal'].returncode or unset.returncode:
            raise AssertionError(results['normal'].stdout + unset.stdout)
        assert results['broken'].returncode, 'a quad by day passed'
    print('PASS traffic_headlights: one quad at night for the other car, alpha by lamp level; =0 draws none; '
          'broken control fails')
    return 0


if __name__ == '__main__':
    raise SystemExit(run())

#!/usr/bin/env python3
"""Other cars at night. A 6% descent 12 m ahead left a 75.0 cm gap
with the level quad. Depth lighting emits no separate geometry (0.0 cm).
Check pitch, long nose, dusk, player and broken-light exclusions.
A cached road height crossing the rejection threshold must not switch a beam in one frame.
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
int daynight_grid_lamps(int begin) { (void)begin; return 0; }
uint64_t frame_serial;
const char *diag_dir;
int postfx_look_listed(const char *v) { return 0; }
void diag_shot_request(uint64_t f) {}
int diag_on=1;
uint64_t diag_current_frame(void) { return 60; }
void diag_event(const char *f,...) { (void)f; }
static float level=.5f, scale=4096;
float daynight_lamp_level(void) { return level; }
float daynight_headlight_scale(void) { return scale; }
static int hold_off;
int postfx_look_variant(const char *v) { return hold_off && !strcmp(v,"trafficoff"); }
uint32_t galloc(uint32_t n) { (void)n; return 0x8000; }
enum { PLAYER=0x1000, SIM=0x1100, CARS=0x2000, VIEW=0x3000, CAR0=0x4000, INFO0=0x5000,
       GET_SIM=0x700000, GET_ID=0x700010, GET_MATRIX=0x700020 };
static unsigned quads, guest_calls, last_alpha;
static float last_z12, pitch;
uint32_t call_guest(Cpu *c, uint32_t fn, int n, const uint32_t *a) {
    (void)n; ++guest_calls;
    if (fn==GET_SIM) return SIM;
    if (fn==GET_ID) return 77;
    if (fn==GET_MATRIX) {
        uint32_t m=a[0];
        memset(G+m,0,0x40);
        MF32(m)=MF32(m+0x28)=pitch ? .99862953f : 1;
        MF32(m+8)=pitch; MF32(m+0x20)=-pitch;
        MF32(m+0x14)=MF32(m+0x3c)=1; MF32(m+0x38)=10.4f;
        return 0;
    }
    if (fn==0x00738180u) {
        ++quads;
        last_z12=MF32(a[1]+0x38) + 12*MF32(a[1]+8);
        return 0;
    }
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
    MF32(0x009885D8u)+=1.f/60;
    Cpu c={.esp=0x9000}; quads=0; ++frame_serial;
    traffic_headlights_draw(&c,VIEW,reflexion,type);
    unsigned n;
    const float (*lights)[8]=traffic_headlights_current(&n);
    if(n) last_alpha=(unsigned)(lights[0][3]*64);
    return n+quads;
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
        CHECK(draw(0,0)==1 && !quads && last_alpha==0x20);
        CHECK(beams[0][0]==4.f && fabsf(beams[0][2]-10.65f)<.001f);
        CHECK(M32(0x00903524u)==0x40CCCCCCu);
        CHECK(draw(1,0)==0); CHECK(draw(0,2)==0);
        M32(VIEW+4)=2; CHECK(draw(0,0)==0); M32(VIEW+4)=1;
        M32(0x00925E90u)=3; CHECK(draw(0,0)==0); M32(0x00925E90u)=6;
        level=0; CHECK(draw(0,0)==0); level=1; CHECK(draw(0,0)==1 && last_alpha==0x40);
        hold_off=1; CHECK(draw(0,0)==0); hold_off=0;
        pitch=.05233596f;  // sin(3 degrees)
        unsigned count=draw(0,0);
        CHECK(fabsf(beams[0][6]-pitch)<.001f);
        // Road falls 6% from the car. Only a separate polygon can light empty space.
        float gap=quads ? 100*(last_z12 - (10 - .06f*12)) : 0;
        printf("6%% descent at 12 m: %.1f cm above surface\n",gap);
        CHECK(count==1 && gap<=10 && !quads);
        // Off-camera cached road height expires, then refreshes. At
        // maximum cone weight .75*g/(1+.5*g) bounds every receiver.
        float previous_light=.5f, peak_step=0;
        for(int j=0;j<60;++j) {
            MF32(INFO0+0x2000+0x1178)=j<30?8:10;
            float gain=draw(0,0)?beams[0][3]:0;
            float light=.75f*gain/(1+.5f*gain);
            peak_step=fmaxf(peak_step,255*fabsf(light-previous_light));
            previous_light=light;
            if(j==29) CHECK(!gain);
            if(j==59) CHECK(gain==1);
        }
        printf("peak light step %.3f/255\n",peak_step);
        CHECK(peak_step<=10 && peak_step>0);
        float old_z=beams[0][2];
        MF32(INFO0+0x2000+0x1178)=11;
        CHECK(draw(0,0)==1 && fabsf(beams[0][2]-old_z)<.03f);
        M32(INFO0+0x2000+0x1624)=3;
        CHECK(draw(0,0)==0);
        M32(INFO0+0x2000+0x1624)=0;
        CHECK(draw(0,0)==1 && beams[0][3]<=.04f);
        for(int j=0;j<30;++j) draw(0,0);
        CHECK(beams[0][3]==1 && fabsf(beams[0][2]-(11.65f+4*pitch))<.001f);
        // A new ID in the same connection must not inherit the old gain.
        M32(CAR0+0x100+0x30)=8;
        CHECK(draw(0,0)==2 && beams[0][3]<=.04f && beams[1][3]>=.96f);
        for(int j=0;j<30;++j) draw(0,0);
        CHECK(draw(0,0)==1 && beams[0][3]==1);
        M32(CONNECTION_COUNT)=0;
        CHECK(draw(0,0)==1 && beams[0][3]>=.96f);
        for(int j=0;j<30;++j) draw(0,0);
        CHECK(draw(0,0)==0);
        M32(CONNECTION_COUNT)=4;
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
            print(label, results[label].stdout.strip())
        unset = subprocess.run([str(temp / 'normal'), 'off'], capture_output=True, text=True, env=off)
        print('off', unset.stdout.strip().splitlines()[-1])
        if results['normal'].returncode or unset.returncode:
            raise AssertionError(results['normal'].stdout + unset.stdout)
        assert results['broken'].returncode, 'a beam by day passed'
    print('PASS traffic_headlights: one beam at night for the other car, alpha by lamp level; =0 draws none; '
          'broken control fails')
    return 0


if __name__ == '__main__':
    raise SystemExit(run())

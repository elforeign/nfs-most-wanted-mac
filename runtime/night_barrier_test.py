#!/usr/bin/env python3
"""Race route barrier at night: night_barrier.h / night_barrier.m without a game launch.

Fixture: the midnight light of race 15.1.1 (DiffuseColour .1125 .1008 .0956, AmbientColour .0479 .0539 .0709 x 4,
night change of sun + sky .225) and three textures named SFX_TRACKBARRIER, SFX_TRACKBARRIER_2 and RD_ASPHALT.
Normal: both barrier textures are tagged and their draws get the two light constants x 1/.225 (luminance back at the
authored level, every other register and the ambient scale untouched); the road texture, a shader without the two
constants, daylight (level 1) and the held `barrierold` variant leave the draw alone. 0 failures.
Broken control (the light restore removed, the night blend as it reached the barrier before): 2 failures.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / 'runtime'

HARNESS = r'''
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include TEST_HEADER
uint8_t *G;
int diag_on;
void diag_event(const char *f,...) { (void)f; }
static float level=.225f;
float daynight_rain_level(void) { return level; }
static int held;
int postfx_look_variant(const char *v) { return held && !strcmp(v,"barrierold"); }
static Obj objects[4];
Obj *obj(uint32_t g) { return g>=1 && g<=3 ? &objects[g] : NULL; }
#include TEST_SOURCE
static int failures;
#define CHECK(x) do { if(!(x)) { ++failures; printf("FAIL line %d: %s\n",__LINE__,#x); } } while(0)
static void texture(uint32_t i, const char *name) {
    uint32_t ti=0x1000*i, pi=ti+0x800;
    strcpy((char *)G+ti+0x0C,name); M32(pi+0x18)=i; objects[i].guest=i;
    night_barrier_texture(ti,pi);
}
static float luma(const float *c) { return .2126f*c[0]+.7152f*c[1]+.0722f*c[2]; }
int main(void) {
    G=calloc(1,0x10000);
    texture(1,"SFX_TRACKBARRIER"); texture(2,"SFX_TRACKBARRIER_2"); texture(3,"RD_ASPHALT");
    CHECK(objects[1].night_barrier && objects[2].night_barrier && !objects[3].night_barrier);
    static float vsc[256][4];
    for (int i=0;i<256;++i) for (int j=0;j<4;++j) vsc[i][j]=i+.25f*j;
    float diffuse[4]={.112549f,.100841f,.0956275f,1}, ambient[4]={.0479036f,.0539036f,.0709036f,4};
    memcpy(vsc[4],diffuse,16); memcpy(vsc[5],ambient,16);
    SmConstant world[3]={{"WorldViewProj",2,0,0,4},{"DiffuseColour",2,0,4,1},{"AmbientColour",2,0,5,1}};
    SmConstant nofog[1]={{"WorldViewProj",2,0,0,4}};
    const float *lit=night_barrier_constants(1,world,3,vsc);
    CHECK(lit);                                                   // a barrier draw at night is relit
    CHECK(lit && fabsf(luma(lit+16)/luma(diffuse)-1/.225f)<1e-3f); // sun back at its authored luminance
    CHECK(lit && fabsf(luma(lit+20)/luma(ambient)-1/.225f)<1e-3f); // sky too
    if (lit) {
        CHECK(lit[19]==1 && lit[23]==4);                          // alpha and the ambient scale stay
        for (int i=0;i<256;++i) if (i!=4 && i!=5) CHECK(!memcmp(lit+4*i,vsc[i],16));
    }
    CHECK(night_barrier_constants(2,world,3,vsc));
    CHECK(!night_barrier_constants(3,world,3,vsc));               // the road keeps the night
    CHECK(!night_barrier_constants(0,world,3,vsc));
    CHECK(!night_barrier_constants(1,nofog,1,vsc));               // unlit reflection shader: nothing to restore
    level=1; CHECK(!night_barrier_constants(1,world,3,vsc)); level=.225f;   // by day the draw is retail's
    held=1; CHECK(!night_barrier_constants(1,world,3,vsc)); held=0;
    printf("checks failures=%d\n",failures);
    return failures!=0;
}
'''


def run():
    header = RUNTIME / 'night_barrier.h'
    with tempfile.TemporaryDirectory(prefix='nightbarrier-') as tmp:
        temp = Path(tmp)
        (temp / 'harness.m').write_text(HARNESS)
        text = header.read_text()
        broken = temp / 'night_barrier_broken.h'
        broken.write_text(text.replace('vsc[k[i].reg][j] * gain', 'vsc[k[i].reg][j]')
                          .replace('#include "d3d9_internal.h"', '#include "%s"' % (RUNTIME / 'd3d9_internal.h'))
                          .replace('#include "../host/shaders/sm_translate.h"', '#include "%s"' % (ROOT / 'host/shaders/sm_translate.h'))
                          .replace('#include "daynight.h"', '#include "%s"' % (RUNTIME / 'daynight.h')))
        assert 'vsc[k[i].reg][j] * gain' in text
        source = temp / 'unit.m'
        source.write_text((RUNTIME / 'night_barrier.m').read_text().replace('#include "night_barrier.h"\n', ''))
        cmd = ['clang', '-w', '-fobjc-arc', '-I' + str(RUNTIME), '-I' + str(ROOT / 'recomp'), str(temp / 'harness.m'),
               '-DTEST_SOURCE="' + str(source) + '"', '-framework', 'Foundation', '-framework', 'Metal']
        results = {}
        for label, h in (('normal', header), ('broken', broken)):
            binary = temp / label
            subprocess.run(cmd + ['-DTEST_HEADER="' + str(h) + '"', '-o', str(binary)], check=True)
            results[label] = subprocess.run([str(binary)], capture_output=True, text=True)
            print(label, results[label].stdout.strip().splitlines()[-1])
        if results['normal'].returncode:
            raise AssertionError(results['normal'].stdout)
        assert results['broken'].stdout.strip().endswith('failures=2'), results['broken'].stdout
    print('PASS night_barrier: barrier draws relit to the authored level at night, others untouched; '
          'broken control fails 2')
    return 0


if __name__ == '__main__':
    raise SystemExit(run())

"""Production aerosol phase, mode, transform and lamp contracts.

Wet drop at 8 m/s across the view, 1/80 s exposure: width/length
6.5/106.5 mm, vertex alpha 16. The original round control gives
65/65 mm and alpha 255, failing both geometry and coverage limits.
Sky water controls (white texel on black): thin day .988 of original
vs .279 with the previous sky shader. Dense dusk 2.640 of sky vs 14.652
with original light. Thin sunless sprite: .87, .99 with cover unbounded.
Birth/cover/detach/reuse alpha 25/25/25/0 vs
25/0/100/0 with the old frame rule.
160 mph sky, 2 live mist slots: 6 quads / summed alpha 378 throughout.
Wheel-based reservation drops to 2/126, detached fallback to 2/64.
An unseen shorter-lived dry replacement gives 2/0 vs stale 6/378.
Mixed wet/dry gives 2/63 vs 6/63 with unconditional copies. Holding
position leaves the lateral offset at 9500 instead of 10096 (1/10000 m).
Unset: all 576 vertex bytes match the main fixture (SHA256 7e101ad1
vs f4e20984 with the opacity boost removed).
160 mph wet tyre fixture: Off 2 quads, Speed 6. Forcing the selector
to return zero gives 2 in Speed and fails the count check.
Controls: missing-normalization and backward-phase mutants must fail; the old
renderer lacks the Physical selector/shader and fails the integration checks.
The companion soft_smoke_test compiles all six production Metal variants and
executes the actual draw selector and 90 depth-fade cases.
Native Metal controls below replay the second-version road card at dusk
and original unbounded RGB in the forest. 64 white sprites at 25% alpha
give .0799 vs .0337 in .085 dusk sky and .1152 vs 3.4596 in the forest
(float target, before display clipping). Low sun ahead/behind gives
1.44/1.00 sky. The previous .0882 behind exceeded the .085 ceiling.
Half/full smoke lighting on a 5x5 grid: 25/25 mismatches before, 0/25 after.
"""
import ctypes
import hashlib
import math
import os
from pathlib import Path
import re
import subprocess
import tempfile

import sys as _source_sys
_source_sys.path.insert(0, str(Path(__file__).resolve().parent))
from save_file_fixture import mw_source

ROOT = Path(__file__).resolve().parents[1]
RT = ROOT / 'runtime'


def run(args, **kw):
    result = subprocess.run(list(map(str, args)), capture_output=True, text=True, **kw)
    assert result.returncode == 0, result.stdout[-1000:] + result.stderr[-3000:]
    return result.stdout


def wet_spray():
    # Exercise the real switch, guest batch reservation and output vertices.
    material = (RT / 'materials.m').read_text()
    assert 'spray_car(c);' in material and 'spray_start(c);' in material
    assert 'spray_quad(particle, before);' in material
    assert 'spray_drop(particle, before);' in material
    src = r"""
#include <stdint.h>
#include <math.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
typedef struct { unsigned esp, ecx, edi, ebx; } Cpu;
static unsigned char G[0xA00000];
#define M32(x) (*(uint32_t *)(G+(x)))
#define MF32(x) (*(float *)(G+(x)))
#define PARTICLE_CURSOR 0x93cb1c
static struct { uint64_t frames; unsigned viewport[4]; } dev;
#define diag_event(...) ((void)0)
static int particle_ndc(const float *m,const float *p,float *x,float *y) {return 0;}
static int particle_vid=1, diag_on;
static int postfx_look_variant(const char *v) {return !strcmp(v,getenv("ROUND")?"skydots":"spraynew");}
static int rt_paint_car(Cpu *c) {return 1;}
static int rain_cover_wheel(float x,float y,float z) {return z==9;}
static int particles_physical_enabled(void) {return !getenv("RETAIL_PARTICLES");}
#include "tyre_spray.h"
// Render two native mist slots in guest list order. Track all emitted
// alpha (one corner per quad), reservation, and the player's lateral offset.
static void wake(Cpu *c, int frame, int missing, float wet, float film, int bytes) {
    dev.frames = 1+frame;
    MF32(0x9885d8)=frame/60.f;
    spray_frame=dev.frames;
    spray_count=!missing;
    spray_used=0;
    spray_wheels[0]=(SprayWheel){.group=42,.player=1,.outward={0,1},.wet=wet,.film=film,
        .speed=71.5264f,.pos={71.5264f*frame/60.f,0,0}};
    spray_wheels[0].velocity[0]=71.5264f;
    M32(c->edi+0x80)=1000; M32(1000)=1112; M32(1112)=c->edi+0x80;
    M32(c->esp+12)=2;
    for (int i=0;i<2;++i) {
        unsigned p=1000+112*i;
        MF32(p+12)=.5f; MF32(p+0x50)=-4+2*i;
        M32(p+0x68)=500-17*frame;
        if (frame && !strcmp(getenv("WAKE"),"short")) M32(p+0x68)=100;
        // New spin in the second slot with the same remaining lifetime.
        M32(p+0x6c)=(frame && i && !strcmp(getenv("WAKE"),"mixed")) ? 1u<<16 : 0;
    }
    spray_start(c);
    M32(PARTICLE_CURSOR)=2000;
    M32(PARTICLE_CURSOR+4)=2000+96*M32(c->esp+12);
    M32(0x93cb08)=8;
    for (int i=0;i<2;++i) {
        unsigned p=1000+112*i, before=M32(PARTICLE_CURSOR);
        for (int v=0;v<4;v++) {
            unsigned q=before+24*v;
            MF32(q)=MF32(p+0x50)+(v&1); MF32(q+4)=v>>1; MF32(q+8)=.25f;
            M32(q+12)=0x20112233; MF32(q+16)=v&1; MF32(q+20)=v>>1;
        }
        M32(PARTICLE_CURSOR)+=96;
        if (spray_active) spray_quad(p,before);
    }
    if (M32(PARTICLE_CURSOR)>M32(PARTICLE_CURSOR+4) ||
        M32(PARTICLE_CURSOR)!=2000+24*M32(0x93cb08)) exit(20);
    if (bytes) {
        for (unsigned q=2000;q<M32(PARTICLE_CURSOR);q++) printf("%02x",G[q]);
        return;
    }
    unsigned sum=0;
    for (unsigned q=2000;q<M32(PARTICLE_CURSOR);q+=96) sum+=M32(q+12)>>24;
    printf("%u %u %u %d\n",M32(0x93cb08)/4,sum,M32(c->esp+12), (int)(MF32(2004)*10000));
}
int main(int argc,char **argv) {
    // One covered frame hardly dims the trail, a real roof dries it within 0.4 s, a new or lost wheel starts right.
    if (spray_shelter(5,0,1) != 0 || spray_shelter(5,1,1+1/60.f) > .05f || spray_shelter(5,0,1+2/60.f) > .001f) return 2;
    float dry=0; for (int i=3;i<=30;i++) dry=spray_shelter(5,1,1+i/60.f);
    if (dry != 1 || spray_shelter(5,0,3) != 0 || spray_shelter(6,1,3) != 1) return 3;
    Cpu c={.esp=100,.edi=300,.ebx=500};
    M32(c.esp)=0x503dfc; M32(c.esp+12)=2;
    M32(c.edi+0x8c)=42; M32(c.ebx)=atoi(argv[1]);
    // An already detached slip group still identifies its water, independent of speed.
    M32(42+0x70)=600;M32(604)=700;M32(700+0x20)=0x98c0d7ac;
    spray_light_start(&c);
    const char *mode=getenv("WAKE");
    if (mode) {
        int bytes=!strcmp(mode,"bytes");
        if (!bytes && spray_medium!=1) return 19;
        wake(&c,0,0,1,1,bytes);
        if (bytes) return 0;
        if (!strcmp(mode,"mixed")) wake(&c,1,0,1,0,0);
        else if (!strcmp(mode,"short")) wake(&c,1,0,1,0,0);
        else if (!strcmp(mode,"reuse")) wake(&c,2,0,1,0,0);
        else if (!strcmp(mode,"emitter") || !strcmp(mode,"group")) {
            if (!strcmp(mode,"emitter")) M32(c.edi+0x7c)=800;
            else M32(c.edi+0x8c)=43;
            wake(&c,1,1,0,0,0);
        } else for (int i=1;i<=4;i++) {
            int missing=!strcmp(mode,"lost") || (!strcmp(mode,"gap") && i<=3);
            wake(&c,i,missing,!strcmp(mode,"dry")?(i==1?.01f:0):1,0,0);
        }
        return 0;
    }
    if (getenv("DROP")) {
        M32(c.esp+8)=800;
        M32(800+0x24)=0xc9678ba8;
        M32(0x919650)=3000;
        dev.viewport[3]=2000;
        MF32(3000+0x80+20)=1;
        MF32(3000+0x80+60)=atof(argv[2]);
        MF32(1000+12)=.0325f;
        MF32(1000+0x14)=8;
        for (int i=0;i<4;i++) {
            MF32(2000+24*i)=(i==1 || i==2)?.0325f:-.0325f;
            MF32(2004+24*i)=i>=2?.0325f:-.0325f;
            M32(2012+24*i)=0xffabcdef;
        }
        unsigned char native[96];
        memcpy(native,G+2000,sizeof native);
        if (getenv("ROUND")) diag_on=1;
        spray_drop_start(&c);
        float optical[4]={0};
        spray_light_constants(optical);
        if (optical[3] != (!spray_sky_light() ? -1 : diag_on ? 1 : 2)) return 14;
        if (spray_drop_mode) spray_drop(1000,2000);
        if ((!spray_sky_light() || diag_on) && memcmp(native,G+2000,sizeof native)) return 15;
        if (spray_drop_mode && (fabsf(MF32(2028)-MF32(2004))<.1f || MF32(2024)!=MF32(2000))) return 16;
        for (int i=0;i<4;i++) if (M32(2012+24*i)!=M32(2012)) return 13;
        printf("%.0f %.0f %u",1e6f*hypotf(MF32(2072)-MF32(2000),MF32(2076)-MF32(2004)),
               1e6f*hypotf(MF32(2024)-MF32(2000),MF32(2028)-MF32(2004)),M32(2012)>>24);
        return 0;
    }
    if (spray_enabled() && !spray_sky_light()) { puts("original light"); return spray_medium==-1 ? 0 : 9; }
    if (spray_sky_light()) {
    if (spray_medium!=1) return 4;
    M32(c.edi+0x80)=1200; M32(c.edi+0x84)=1400;
    MF32(1200+0x58)=9; spray_light_start(&c);
    float k[4]={0}; spray_light_constants(k);
    if (k[2]!=.5f || k[3]!=1) return 8;
    M32(604)=800; M32(800+0x10)=700; spray_light_start(&c);
    if (spray_medium!=1) return 5;
    M32(700+0x20)=0x0aee9ee6; spray_light_start(&c);
    if (spray_medium!=0) return 6;
    M32(700+0x20)=0; spray_light_start(&c);
    if (spray_medium!=-1) return 7;
    } else if (spray_medium!=-1) return 14;
    spray_frame=dev.frames; spray_count=1;
    spray_wheels[0]=(SprayWheel){.group=42,.wet=atof(argv[2]),.film=atof(argv[2]),.speed=71.5264f};
    if (argc>3) {
        // The same surviving quad crosses a cover, loses its wheel,
        // then recycles its slot. The held sky comparison uses the old rule.
        diag_on = atoi(argv[3]);
        float pos[3]={0};
        if (spray_film(5,pos,1)!=1) return 10;
        pos[2]=9; pos[0]=10;
        if (spray_film(5,pos,2)!=.5f || spray_film(5,pos,3)!=.5f) return 11;
        pos[0]=20;
        if (spray_film(5,pos,4)!=0) return 12;
        spray_medium=1;
        spray_wheels[0].speed=10;
        M32(c.edi+0x80)=1000;
        for (int i=0;i<4;i++) {
            ++dev.frames;
            if (i!=2) { spray_frame=dev.frames; spray_count=1; }
            spray_wheels[0].film=spray_wheels[0].wet=i==0?.25f:0;
            M32(1000+0x68)=i==3?100:90-i;
            M32(c.esp+12)=1;
            M32(2012)=100u<<24;
            M32(PARTICLE_CURSOR)=2096;
            spray_start(&c);
            if (spray_active) spray_quad(1000,2000);
            printf("%u ",M32(2012)>>24);
        }
        return 0;
    }
    if (spray_enabled()) spray_start(&c);
    M32(PARTICLE_CURSOR)=2000;
    M32(PARTICLE_CURSOR+4)=2000+96*M32(c.esp+12);
    M32(0x93cb08)=8;
    for (unsigned i=0;i<2;i++) {
        unsigned p=1000+128*i,before=M32(PARTICLE_CURSOR);
        MF32(p+12)=.5f; MF32(p+0x50)=4-2*i;
        M32(before+12)=32u<<24;
        M32(PARTICLE_CURSOR)+=96;
        if (spray_active) spray_quad(p,before);
    }
    if (M32(PARTICLE_CURSOR)>M32(PARTICLE_CURSOR+4) ||
        M32(PARTICLE_CURSOR)!=2000+24*M32(0x93cb08)) return 1;
    // Lamp glows draw next with the same shader. They must not see the tyre's light.
    float after[4]; spray_medium=1; spray_roof=.5f; spray_drop_mode=1;
    spray_light_end(); spray_light_constants(after);
    if (after[2] != 0 || after[3] != -1) return 4;
    printf("%u %u\n",M32(0x93cb08)/4,M32(2000+12)>>24);
}
"""
    with tempfile.TemporaryDirectory() as tmp:
        binary = Path(tmp) / 'spray'
        run(['clang', '-std=c11', '-I', RT, '-x', 'c', '-', '-o', binary], input=src)
        def sample(mode, used=2, wet=1, **extra):
            env = dict(os.environ, NFS_TYRE_SPRAY=mode, **extra)
            return list(map(int, run([binary, used, wet], env=env).split()))
        # Bright keeps the first version's light.
        env = dict(os.environ, NFS_TYRE_SPRAY='bright')
        assert run([binary, 2, 1], env=env).strip() == 'original light'
        end=(RT/'materials.m').read_text().split('void f_006DA2F0(Cpu *c) {')[1].split('}')[0]
        assert end.index('f_006DA2F0_orig(c)') < end.index('spray_light_end()')
        # Captured from main's tyre_spray.h with the same input and no sky light.
        vertices = bytes.fromhex(run([binary,2,1],env=dict(env,WAKE='bytes')))
        assert len(vertices) == 576
        assert hashlib.sha256(vertices).hexdigest() == '7e101ad11b56566b5a2293a785d9f789897c8593e58092a1b8904e7ea5495397'

        def wake(mode):
            output = run([binary,2,1],env=dict(env,WAKE=mode,NFS_TYRE_SPRAY='natural'))
            return [list(map(int,row.split())) for row in output.splitlines()]
        drying = wake('dry')
        print('160 mph sky quads, summed alpha, reserved, lateral offset', drying)
        assert drying[0][:2] == [6,378]
        for frames in (drying, wake('gap'), wake('lost')):
            assert len(frames) == 5
            for prev, cur in zip(frames,frames[1:]):
                assert all(abs(a-b) < .05*a for a,b in zip(prev[:2],cur[:2]))
            # Compare the moving wheel with a three-frame and permanent loss.
            assert frames == drying
        for mode in ('reuse','short'):
            assert wake(mode)[1][:3] == [2,0,2]
        assert wake('mixed')[1][:3] == [2,63,7]
        for mode in ('emitter','group'):
            assert wake(mode)[1] == [2,64,2,0]

        def drop(depth, **opts):
            return list(map(int,run([binary,2,depth],env=dict(env,DROP='1',**opts)).split()))
        # Bright: the original quad is 65 mm square (edges 01 and 03).
        assert drop(1) == [65000,65000,255]
        env['NFS_TYRE_SPRAY']='natural'
        fixed, broken = drop(1), drop(1,ROUND='1')
        print('drop width/length (um), alpha',fixed,'old dots',broken)
        assert fixed == [6500,106500,16] and broken == [65000,65000,255]
        assert drop(3)[2] > drop(5)[2] > drop(8)[2]
        for old, expected in ((0,[25,25,25,0]), (1,[25,0,100,0])):
            actual=list(map(int,run([binary,2,1,old],env=env).split()))
            print('trail alpha',actual)
            assert actual==expected
        off, speed = sample('original'), sample('natural')
        print('160 mph quads and alpha', off, speed)
        assert off == [2, 32] and speed[0] >= 6 and speed[1] > off[1]
        assert sample('natural', 1023)[0] == 3
        assert sample('natural', 1024)[0] == 2
        assert sample('natural', wet=0) == [2, 0]
        # Unset is Natural with Physical particles, the original spray otherwise.
        assert sample('') == speed and sample('', RETAIL_PARTICLES='1') == off


def main():
    wet_spray()
    source = (RT / 'particles_physical.c').read_text()
    material = (RT / 'materials.m').read_text()
    render = mw_source(RT / 'render.m')
    settings = (RT / 'settings_port.c').read_text()
    assert 's = particles_physical_shader(s);' in material
    assert 'return particles_physical_enabled() && on;' in render
    assert 'particles_physical_constants(&mk' in render
    assert 'particles_physical_lamps(&lamps)' in render
    row = settings.split('static Setting s_particles =', 1)[1].split('};', 1)[0]
    assert '.label = "Particles"' in row and '.def = 1' in row
    assert '{"Retail", "Physical", "PC", "X360"}' in row
    assert '{"retail", "physical", "pc", "x360"}' in row
    assert 'particles_physical_lamp(c);' in (RT / 'mirror.c').read_text()
    # Decode the actual MSL string, then execute its scalar HG function as C.
    literal = source.split('static const char particles_phase_msl[] =', 1)[1].split(';\n\n', 1)[0]
    import ast
    msl = ''.join(ast.literal_eval(s) for s in re.findall(r'"(?:\\.|[^"\\])*"', literal))
    phase = re.search(r'inline float particle_hg\(.*?\n\}', msl, re.S)[0]
    phase = phase.replace('inline float', 'float')
    with tempfile.TemporaryDirectory(prefix='particles-physical-') as directory:
        tmp = Path(directory)
        prefix = '#include <math.h>\nstatic float clamp(float x,float a,float b){return fminf(b,fmaxf(a,x));}\n#define max fmaxf\n'
        for label, body, broken in (
            ('production', phase, False),
            ('normalization mutant', phase.replace('12.566370614359172f * ', ''), True),
            ('backward mutant', phase.replace('- 2.0f*g*', '+ 2.0f*g*'), True),
        ):
            path = tmp / (label.replace(' ', '_') + '.c')
            path.write_text(prefix + body)
            library = path.with_suffix('.dylib')
            run(['clang', '-O1', '-dynamiclib', path, '-o', library])
            hg = ctypes.CDLL(str(library)).particle_hg
            hg.argtypes = [ctypes.c_float, ctypes.c_float]
            hg.restype = ctypes.c_float
            failures = 0
            checks = 0
            for g in (0, .56, .682):
                for mu in (-1, -.5, 0, .5, 1):
                    expected = (1-g*g) / (4*math.pi*(1+g*g-2*g*mu)**1.5)
                    failures += abs(hg(mu, g)-expected) > max(1e-6, expected*1e-5)
                    checks += 1
                n = 4000
                integral = sum(hg(-1+(i+.5)*2/n, g) for i in range(n))*4*math.pi/n
                moment = sum((-1+(i+.5)*2/n)*hg(-1+(i+.5)*2/n, g) for i in range(n))*4*math.pi/n
                failures += abs(integral-1) > .0001
                failures += abs(moment-g) > .0001
                checks += 2
            assert (failures > 0) == broken, (label, failures)
            print(f'{label}: {failures}/{checks} phase failures')
        harness = r'''
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#include "particles_physical.h"
uint8_t *G;
int diag_on;
uint64_t frame_serial=1;
int postfx_look_variant(const char *v){(void)v;return 0;}
void diag_event(const char *format,...){(void)format;}
float daynight_sky_factor(float p,float z,float t){return p;}
void lighting_particle_scene(float *a,float *s,float *d){
  for(int i=0;i<3;++i){a[i]=.2f;s[i]=.5f;d[i]=i==2;}
}
int main(int argc,char **argv){
  if(argc>1){return particles_physical_enabled();}
  G=calloc(0xa00000,1);assert(G);
  uint32_t viewport[4]={0,0,100,50};
  MatConsts m={0};particles_physical_set(0);particles_physical_constants(&m,1,viewport);
  assert(m.k[3][3]==0);
  particles_physical_set(1);M32(0x009195E0+0x70)=0x2000;
  for(int i=0;i<4;++i)MF32(0x2080+20*i)=i+1;
  MF32(0x2080+48)=12;
  particles_physical_constants(&m,1,viewport);
  assert(m.k[3][3]==1 && m.k[3][0]==.02f && m.k[3][1]==-.04f);
  assert(m.k[11][0]==-1 && m.k[11][1]==1);
  assert(m.k[4][0]==1 && m.k[5][1]==.5f && fabsf(m.k[6][2]-1.f/3)<1e-6f);
  assert(m.k[7][0]==-3 && m.k[7][3]==.25f);
  assert(m.k[8][3]==.682f && m.k[9][3]==.93f && m.k[8][0]==.2f);
  m.k[11][3]=1;particles_physical_constants(&m,1,viewport);
  assert(m.k[8][3]==.85f && m.k[9][3]==1);
  assert(m.k[12][3]==1 && m.k[12][0]==.2f && m.k[13][0]==.5f);
  // Four vertical faces split at the horizon, plus the two poles. Put
  // red below, green on the upper sides and blue at the zenith.
  static uint8_t pixels[6*4096];
  float up[6][3]={{0,-1,0},{0,-1,0},{0,0,-1},{0,0,1},{0,-1,0},{0,-1,0}};
  for(int f=0;f<6;f++)for(int y=0;y<16;y++)for(int x=0;x<16;x++){
    int c=f==3?0:f==2||y<8?2:1;
    pixels[4096*f+256*y+4*x+c]=255;
  }
  M32(0x009B392C)=0x7000;
  particles_physical_sky(pixels,up);
  particles_physical_constants(&m,1,viewport);
  assert(m.k[8][0]==0 && fabsf(m.k[8][1]-.836f)<.001f && fabsf(m.k[8][2]-.6125f)<.001f);
  frame_serial+=25; MF32(0x7070)=.8f;
  particles_physical_constants(&m,1,viewport);
  assert(m.k[8][0]==.4f);
  MF32(0x7008)=1; ++frame_serial;
  particles_physical_constants(&m,1,viewport);
  assert(fabsf(m.k[8][0]-.13f)<1e-6f && m.k[9][0]==0);
  m.k[11][3]=-1;
  particles_physical_constants(&m,1,viewport);
  assert(m.k[8][0]==.2f && m.k[9][0]==.5f);
  frame_serial=1;
  Cpu cpu={0};cpu.esp=0x1000;
  M32(0x1004)=0x4000;M32(0x4004)=1;M32(0x1008)=0x5000;M32(0x100c)=0x6000;
  MF32(0x1010)=.5f;M32(0x5008)=0x9DB90133;
  for(int i=0;i<4;++i)MF32(0x6000+20*i)=1;
  for(int i=0;i<3;++i){MF32(0x5010+4*i)=i+1;MF32(0x6030+4*i)=10*(i+1);}
  MF32(0x5020)=1;
  ParticleLamps l;particles_physical_lamp(&cpu);particles_physical_lamps(&l);
  assert(l.k[0][0]==1 && l.k[1][0]==11 && l.k[1][1]==22 && l.k[1][2]==33);
  assert(l.k[2][0]==1 && l.k[1][3]==.5f);
  particles_physical_lamp(&cpu);particles_physical_lamps(&l);assert(l.k[0][0]==1);
  ++frame_serial;particles_physical_lamps(&l);assert(l.k[0][0]==0);
  M32(0x4004)=2;particles_physical_lamp(&cpu);particles_physical_lamps(&l);assert(l.k[0][0]==1);
  ++frame_serial;
  M32(0x4004)=3;particles_physical_lamp(&cpu);particles_physical_lamps(&l);assert(l.k[0][0]==0);
  M32(0x4004)=1;MF32(0x1010)=0;particles_physical_lamp(&cpu);particles_physical_lamps(&l);assert(l.k[0][0]==0);
  MF32(0x1010)=1;M32(0x1014)=1;particles_physical_lamp(&cpu);particles_physical_lamps(&l);assert(l.k[0][0]==0);
  M32(0x1014)=0;M32(0x5008)=123;particles_physical_lamp(&cpu);particles_physical_lamps(&l);assert(l.k[0][0]==0);
  free(G);puts("PASS production scene constants/inverse, lamp transform, deduplication, stale/mirror/off/reflection/unrelated exclusions");
}
'''
        harness = harness.replace('int main(int argc,char **argv){',
            '#undef assert\n#define assert(x) do {if(!(x)){fprintf(stderr,"contract line %d\\n",__LINE__);return 1;}}while(0)\nint main(int argc,char **argv){')
        path = tmp / 'contract.c'
        path.write_text('#include <stdio.h>\n' + harness)
        binary = tmp / 'contract'
        run(['clang', '-O1', '-DNFS_PUBLIC=1', '-I', RT, '-I', ROOT / 'recomp', path, RT / 'particles_physical.c', '-o', binary])
        print(run([binary]).strip())
        cases = 0
        for value, expected in ((None, 1), ('', 1), ('retail', 0), ('physical', 1), ('pc', 0), ('x360', 0), ('junk', 0)):
            env = {k:v for k,v in os.environ.items() if k!='NFS_PARTICLES'}
            if value is not None: env['NFS_PARTICLES']=value
            result = subprocess.run([str(binary), 'mode'], env=env, capture_output=True, text=True)
            assert result.returncode==expected and not result.stderr
            cases += 1
        print(f'PASS {cases} fresh-process selectors; default Physical')
        for label, broken in (
            ('stale lamp mutant', source.replace('lamp_frame==frame_serial &&', '1 &&')),
            ('transposed inverse mutant', source.replace('input[4*r+c]', 'input[4*c+r]')),
        ):
            assert broken != source
            mutant = tmp / 'mutant.c'
            mutant.write_text(broken)
            run(['clang', '-O1', '-DNFS_PUBLIC=1', '-I', RT, '-I', ROOT / 'recomp', path, mutant, '-o', binary])
            result = subprocess.run([str(binary)], capture_output=True, text=True)
            assert result.returncode == 1, (label, result.returncode, result.stderr)
            print(f'CONTROL {label}: rejected (exit 1)')
        # Native compute runs the same vector light function injected into all
        # six fragment variants, including its sun sign, shadow and lamp phase.
        shader = tmp / 'phase.metal'
        # Exercise the fragment's light call at both replay sizes with one set
        # of recorded constants. Substitute only the raster and depth inputs.
        call = re.search(r'float3 lit=(particle_light\(.*?\));', source)[1]
        call = call.replace('o.c0.a', '.25f').replace('pi.pos', 'p').replace('physical_visibility', 'visibility')
        call = call.replace('smoke_depth.get_width()', 'width').replace('smoke_depth.get_height()', 'height')
        albedo = re.search(r'float3 albedo=(.*?);', source)[1]
        colour = re.search(r'o.c0.rgb=(.*?);', source)[1]
        # Run the entire fragment tail, including the display-space blend weight.
        tail = source.split('"        float3 original=', 1)[1].split('    free(head)', 1)[0]
        fragment = ''.join(ast.literal_eval(t) for t in re.findall(r'"(?:\\.|[^"\\])*"', '"float3 original='+tail))
        fragment = fragment.split('    }\n    return o;')[0].replace('pi.pos','p')
        fragment = fragment.replace('smoke_depth.get_width()', '1').replace('smoke_depth.get_height()', '1')
        shader.write_text('#include <metal_stdlib>\nusing namespace metal;\n'
            'struct MatConsts {float4 k[14];};\n' + msl + '''
static float3 light_at(float4 p, constant MatConsts &m, constant ParticleLamps &lamps,
                       float visibility, uint width, uint height) {
  float3 original=0.0f;
  return ''' + call + ''';
}
kernel void evaluate(device float4 *out [[buffer(0)]], constant MatConsts &m [[buffer(1)]],
                     constant ParticleLamps &lamps [[buffer(2)]]) {
  if(m.k[0].x>0) {
    struct Result { float4 c0; };
    Result o;
    o.c0=float4(m.k[0].x);
    float4 tex=1.0f,v0=1.0f,p=float4(.5f,.5f,.5f,1);
    float physical_visibility=1;
    ''' + fragment + '''
    float3 dst=0;
    for(int i=0;i<int(m.k[0].y);i++) dst=mix(dst,o.c0.rgb,o.c0.a);
    out[0]=float4(dst,o.c0.a);
    return;
  }
  out[0]=float4(light_at(float4(.5f,.5f,.5f,1.0f),m,lamps,1.0f,1,1),1.0f);
  out[1]=float4(light_at(float4(.5f,.5f,.5f,1.0f),m,lamps,0.0f,1,1),1.0f);
  if(m.k[10].x==2.0f || m.k[10].w>=1.0f) {
    float4 tex=1.0f,v0=1.0f;
    if(m.k[10].w>1.0f){tex.rgb=.697f;v0.rgb=.5f;}
    float3 lit=out[0].xyz;
    float3 albedo=''' + albedo + ''';
    float3 src=''' + colour + ''';
    float3 rgb=0.0f;
    for(int i=0;i<64;++i) rgb=mix(rgb,src,.25f);
    out[0].xyz=rgb;
  }
  if(m.k[6].w < 0) {
    int misses=0;
    for(int i=0;i<25;++i) {
      float2 xy=float2(2*(i%5)+1,2*(i/5)+1);
      float3 full=light_at(float4(xy,.5f,1),m,lamps,1,10,10);
      float3 halfLight=light_at(float4(xy*.5f,.5f,1),m,lamps,1,5,5);
      if(any(full!=halfLight)) ++misses;
    }
    out[0].x=float(misses);
  }
}
''')
        native = tmp / 'native.m'
        native.write_text(r'''
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <math.h>
typedef struct {float k[14][4];} Constants;
typedef struct {float k[17][4];} Lamps;

int main(int argc,char **argv){@autoreleasepool {
  id<MTLDevice> device=MTLCreateSystemDefaultDevice();
  if(!device){puts("SKIP native particles: no Metal device");return 3;}
  NSError *error=nil;
  NSString *source=[NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:&error];
  id<MTLLibrary> lib=[device newLibraryWithSource:source options:nil error:&error];
  if(!lib){fprintf(stderr,"%s\n",error.localizedDescription.UTF8String);return 1;}
  id<MTLComputePipelineState> pipeline=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"evaluate"] error:&error];
  if(!pipeline)return 1;
  id<MTLCommandQueue> queue=[device newCommandQueue];int checks=0;
  for(int test=0;test<19;++test){
    Constants m={0};Lamps lamps={0};
    m.k[3][0]=2;m.k[3][1]=-2;m.k[11][0]=-1;m.k[11][1]=1;
    for(int i=0;i<4;++i)m.k[4+i][i]=1;
    if(test==3){m.k[3][0]=.2f;m.k[3][1]=-.2f;m.k[6][3]=-1;} // perspective rays
    m.k[8][3]=.682f;m.k[9][3]=.93f;m.k[10][2]=test==1?-1:1;
    for(int i=0;i<3;++i){m.k[8][i]=test==2?0:.2f;m.k[9][i]=test==2?0:.5f;}
    if(test==2){lamps.k[0][0]=1;lamps.k[1][2]=1;lamps.k[1][3]=1;lamps.k[2][2]=-1;lamps.k[2][3]=60;}
    if(test>=8) {
      // Dusk, two low-sun directions, Highlands, roof and night.
      int forest=test==11, dusk=test==8;
      int second=dusk && argc>2 && argv[2][0]=='s';
      int old=forest && argc>2 && argv[2][0]=='o';
      float sky=second?.89f:old?1.f:forest?.35f:test==13?.13f:sqrtf(.085f);
      m.k[2][3]=second?-1:0;
      m.k[10][3]=1; m.k[11][3]=old?-1:1; m.k[11][2]=test==12;
      m.k[8][3]=old?.682f:.85f;m.k[9][3]=old?.93f:1;
      m.k[6][0]=1; m.k[6][2]=0;
      m.k[10][0]=(test==10?-1:1)*sqrtf(.96f); m.k[10][2]=.2f;
      for(int i=0;i<3;i++){m.k[8][i]=sky;m.k[9][i]=test==9||test==10?.4f:0;}
    } else if(test==7){
      // Dry smoke, oblique sun and measured median texture.
      m.k[10][0]=.8f;m.k[10][2]=.6f;m.k[10][3]=1.f/.9948f;
    } else if(test>=4){
      m.k[10][3]=1;m.k[10][0]=2;m.k[11][3]=test==6?-1:1;m.k[11][2]=test==5?1:0;
      m.k[8][3]=test==6?.682f:.85f;m.k[9][3]=test==6?.93f:1;
      for(int i=0;i<3;++i){m.k[8][i]=1;m.k[9][i]=0;}
    }
    if(test>=14){
      int noon=test==18, day=test==14||noon, night=test==16, late=test==17;
      int a=!day && argc>2 && argv[2][0]=='A', b=day && argc>2 && argv[2][0]=='B';
      m.k[0][0]=(day&&!noon)||late?.01f:.25f; m.k[0][1]=(day&&!noon)||late?1:64;
      m.k[11][3]=a?-1:1; m.k[12][3]=!a&&!b;
      m.k[9][3]=a?.93f:1; m.k[8][3]=a?.682f:.85f;
      for(int i=0;i<3;i++){
        m.k[12][i]=.6f;
        m.k[8][i]=a?.6f:day?.35f:late?.31f:night?.13f:sqrtf(.085f);
        if(day)m.k[9][i]=.21f;
      }
    }
    id<MTLBuffer> output=[device newBufferWithLength:32 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> command=[queue commandBuffer];id<MTLComputeCommandEncoder> e=[command computeCommandEncoder];
    [e setComputePipelineState:pipeline];[e setBuffer:output offset:0 atIndex:0];
    [e setBytes:&m length:sizeof m atIndex:1];[e setBytes:&lamps length:sizeof lamps atIndex:2];
    [e dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];[e endEncoding];
    [command commit];[command waitUntilCompleted];if(command.status!=MTLCommandBufferStatusCompleted)return 1;
    float *v=output.contents;
    if(test==3){
      printf("%s half/full smoke lighting: %.0f/25 mismatches\n",v[0]?"FAIL":"PASS",v[0]);
      if(v[0])return 1;
      continue;
    }
    if(test==16){
      if(!(v[0]*v[0]<.08f && v[0]*v[0]>.04f)){fprintf(stderr,"night spray failed %.4f\n",v[0]*v[0]);return 1;}
      continue;
    }
    if(test==18){
      // A dense plume by day outshines the mean sky, or it is a flat grey sheet.
      float ratio=v[0]*v[0]/(.35f*.35f);
      printf("dense day/sky %.4f\n",ratio);
      if(!(ratio>=2.f && ratio<=3.1f)){fprintf(stderr,"dense day/sky failed %.4f\n",ratio);return 1;}
      continue;
    }
    if(test==17){
      // One thin sprite, dusk sky and no sun: cover must not grow until
      // overlaps draw a dark solid block.
      float ratio=v[0]/(.01f*2*.93f*.6f);
      printf("thin sunless/A %.4f\n",ratio);
      if(!(ratio>=.75f && ratio<=.92f)){fprintf(stderr,"thin sunless/A failed %.4f\n",ratio);return 1;}
      continue;
    }
    if(test>=14){
      float ratio=test==14?v[0]/(.01f*2*.93f*.6f):v[0]*v[0]/.085f;
      const char *label=test==14?"thin day/A":"dense dusk/sky";
      printf("%s %.4f\n",label,ratio);
      if(!(ratio>=.8f && ratio<=(test==14?1.1f:3.1f))){
        fprintf(stderr,"%s failed %.4f\n",label,ratio);return 1;
      }
      continue;
    }
    float gain=1+(1-powf(.75f,32))*(1/(1-powf(.75f,8))-1);
    if(test>=8){
      float y=v[0]*v[0],ratio=y/.085f;
      const char *name[]={"dusk","ahead","behind","forest","roof","night"};
      printf("%s linear %.4f\n",name[test-8],y);
      if(!isfinite(y) || (test==8 && (ratio<.6f||ratio>1)) ||
         (test==9 && (ratio<.9f||ratio>1.5f)) || (test==10 && (ratio<.5f||ratio>1)) ||
         (test==11 && y>.15f) || (test==12 && y>.04f) || (test==13 && y>=.02f)){
        fprintf(stderr,"%s failed %.4f\n",name[test-8],y);return 1;
      }
      continue;
    }
    if(test>=4){
      float card=test==7?sqrtf(.2f*.2f+.5f*.5f*.6f):test==5?.34f:1.f;
      float ratio=v[0]*v[0]/(card*card);
      if(!isfinite(ratio) || (test==6 ? ratio<=1 : ratio<.5f || ratio>1)) {
        fprintf(stderr,"dense plume/card %.5f out of range\n",ratio);return 1;
      }
      if(test==7){
        printf("64 dry sprites, linear plume/card %.4f\n",ratio);
        continue;
      }
      printf("64 sky-only sprites, %s %.4f vs card %.4f\n",test==6?"old":test==5?"roof":"open",v[0],card);
      for(int c=0;c<3;++c) {
        if(!isfinite(v[c]) || (test==6 ? v[c]<=card : fabsf(v[c]-sqrtf(.94f)*card)>.0001f))return 1;
      }
      continue;
    }
    float sky=.2f, card=sqrtf(sky*sky+(test==1?0:.25f));
    float expected=sqrtf(.93f*fminf(card*card,gain*(sky*sky*.8f+(card*card-sky*sky))));
    float dark=sqrtf(.93f*gain*.8f)*.2f*.34f;
    if(test==2)expected=dark=sqrtf(.93f*gain*.5f)*powf(1-.5f/60,2)/(1+.25f/64);
    for(int c=0;c<3;++c){
      if(!isfinite(v[c]) || fabsf(v[c]-expected)>expected*.0002f+1e-5f || fabsf(v[4+c]-dark)>dark*.0002f+1e-5f){
        fprintf(stderr,"native test %d channel %d: %g/%g expected %g/%g\n",test,c,v[c],v[4+c],expected,dark);return 1;}
      checks+=2;
    }
  }
  printf("PASS native production lighting: %d RGB checks (forward/back sun, shadow, headlight)\n",checks);
  return 0;
}}
''')
        run(['clang', '-fobjc-arc', native, '-framework', 'Foundation', '-framework', 'Metal', '-o', binary])
        result = subprocess.run([str(binary), str(shader)], capture_output=True, text=True)
        print(result.stdout.strip())
        assert result.returncode in (0, 3), result.stderr[-3000:]
        if result.returncode == 3:
            raise SystemExit(3)
        for arm, case in (('second', 'dusk'), ('old', 'forest'), ('A', 'dense dusk/sky'), ('B', 'thin day/A')):
            bad = subprocess.run([str(binary), str(shader), arm], capture_output=True, text=True)
            assert bad.returncode == 1 and case+' failed' in bad.stderr, bad.stderr[-500:]
            print(arm, bad.stderr.strip())
        original = shader.read_text()
        for gain in ('.5f', '2.0f'):
            shader.write_text(original.replace('out[0].xyz=rgb;', f'out[0].xyz=rgb*{gain};'))
            bad = subprocess.run([str(binary), str(shader)], capture_output=True, text=True)
            assert bad.returncode == 1 and 'dense plume/card' in bad.stderr, bad.stderr[-500:]
            print(bad.stderr.strip())


if __name__ == '__main__':
    main()

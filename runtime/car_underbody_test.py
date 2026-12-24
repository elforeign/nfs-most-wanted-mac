"""CARBOTTOM diffuse texel 50/255 facing the road, before post processing.
Default before 0/255, after 5/255. Off leaves the shader bytes intact.
"""
import ast
import os
from pathlib import Path
import subprocess
import tempfile

source = Path(__file__).with_name('materials.m').read_text()
start = source.index('static void underbody_constants(')
producer = source[start:source.index('\n#endif', start)]
assert 'underbody_constants(vsc, o);' in source
assert 'const char *fill = getenv("NFS_CAR_UNDERBODY");' in source
# Compile the two production Metal statements as Clang vector operations.
lines = source.splitlines()
at = next(i for i, line in enumerate(lines) if '"    float3 bounce = float3(' in line)
shader = ast.literal_eval('(' + ''.join(lines[at:at+2]).rsplit(',', 1)[0] + ')')
edit = source[source.index('static int edit('):source.index('static int count(', source.index('static int edit('))]
patch = source[source.index('static char *car_local_shader('):source.index(
    '    if (!s || !car_locallight_enabled()) return s;')] + '    return s;\n}'
clock = Path(__file__).with_name('daynight.c').read_text()
levels = ''
for signature in ('static float smooth(', 'static float lamp_night(', 'float daynight_lamp_level('):
    start = clock.index(signature)
    levels += clock[start:clock.index('\n}', start)+2] + '\n'

harness = r'''
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <math.h>
#include <string.h>
typedef float float3 __attribute__((ext_vector_type(3)));
typedef float float4 __attribute__((ext_vector_type(4)));
typedef struct {float4 k[12];} MatConsts;
#define float3(x,y,z) ((float3){x,y,z})
#define max fmaxf
static float dot(float3 a, float3 b) {return a.x*b.x+a.y*b.y+a.z*b.z;}
static int diag_on = 1, held;
static int enabled = 1;
static struct { int ready; double hour; } clock_state = {1, 17};
static unsigned hash;
#define M32(p) ((p)==0x00982CB4u ? 128u : (p)==128u+0x24 ? hash : 0)
LEVELS
int postfx_look_variant(const char *name) {return held && !strcmp(name,"bottomoff");}
PRODUCER
#define NFS_GAME_MW 1
#define NFS_GAME NFS_GAME_MW
PATCH
int main(void) {
    const char *original = "float3 nn_base = normalize(pi.texcoord4.xyz);\n    if (m.k[1].w > 0.5f) {";
    char *patched = car_local_shader(strdup(original), 0, 0);
    if (!patched) return 1;
    int active = strcmp(original, patched) != 0;
    printf("%d ", active);
    free(patched);
    float vs[26][4] = {0};
    vs[7][2] = 1;
    hash = 0xBD1F0E0A;
    for (int h=0; h<24; ++h) {
        if (h>6 && h<18) continue;
        clock_state.hour = h;
        MatConsts night = {0};
        underbody_constants(vs, &night);
        if (night.k[9].w != 0) return 2;
    }
    for (int i=0; i<8; ++i) {
        MatConsts m = {0};
        clock_state.hour = i==1 ? 23 : i==2 ? 17.5 : 17;
        held = i==3;
        if (i==6) {vs[7][2]=0;vs[7][0]=1;}
        if (i==7) {hash=0;vs[7][2]=1;}
        underbody_constants(vs, &m);
        float nz = i==4 ? 1 : i==5 ? 0 : -1;
        float3 nn_base = {0,0,nz};
        float4 tex = {50,50,50,255};
        struct {float4 c0;} o = {0};
        if (active) { SHADE }
        printf("%.4f ",o.c0.r);
    }
}
'''
with tempfile.TemporaryDirectory() as temp:
    exe = Path(temp) / 'bottom'
    for old in (True, False):
        # Original opt-in gate as a negative control for an unset switch.
        variant = patch.replace('(!fill || !strcmp(fill, "on")', 'fill && (!strcmp(fill, "on")') if old else patch
        code = harness.replace('LEVELS', levels).replace('PRODUCER', producer)
        code = code.replace('PATCH', edit + variant).replace('SHADE', shader)
        subprocess.run(['clang', '-x', 'c', '-', '-o', exe], input=code, text=True, check=True)
        for value in ('', 'off', '0', 'on', '1'):
            env = dict(os.environ)
            env.pop('NFS_CAR_UNDERBODY', None)
            if value:
                env['NFS_CAR_UNDERBODY'] = value
            got = list(map(float, subprocess.check_output([exe], env=env).split()))
            enabled = value in ('on', '1') or (not value and not old)
            expected = [5, 0, 3.4375, 0, 0, 0, 0, 0] if enabled else [0]*8
            assert got == [int(enabled), *expected], (value, got)
print('PASS CARBOTTOM old 0, day 5, dusk 3.4375, night/held/other faces and materials 0')

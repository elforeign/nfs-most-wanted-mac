"""Production lamp/receiver Metal proof; no game launch.

Near road, low/high half-metre steps as a percentage of the Off peak
40.312/39.957 without fill, 9.250/9.169 with it. The previous fade
gives 7.564/7.497 but fails the loss check at 97.149% darker than Off.

Runs headlights.m's actual main-view preparation, current-frame draw admission,
shader construction and resource binding against the translated world/car
programs. Mock guest calls provide only the bounded scene graph/queue; all
rasterization, depth maps, texture fetches and lighting execute on Metal.
The fixture includes world, road, building and car shader families. Missing
private shader bytecode or a Metal device exits 3. The suite autodiscovers this
Python driver; its paired Objective-C harness is headlights_test.m.
MSAA scheduling: two depth maps are ready when the primary sky starts.
The original schedule has zero at sky entry and fails the same check.
Ray beam maps follow the same schedule: one generation at sky entry and no
second one at the scenery call; the original order has zero and fails.
Wall edge regression: angular grayscale step 3.429225/255 (maximum 10),
original unfeathered cut-off 149.631958/255 fails. Perspective wall visibility
standard deviation 0/255 (maximum 1); original absolute packing 68.590138/255
with mean visibility .763532 fails. The pinned original fragments below restore
both defects in one independently compiled broken control.
C1 depth gather has zero mismatches with point reads on the wall map. Swapping
the first two taps gives 371 mismatches per map over 375 nonuniform footprints.
A1 Metal, mwbeam3 to revised: elevation step 3.062x to 1.839x, fade 16.00 to
21.50 m, 80–100 m road 0 to .02728, wall clip 100% to 0%, texture std 0 to .08424.
A1 held race: pillar clip 53.23% to 0%, road highlights 6 to 0, left/right/rear
wedge deltas 70.78/60.87/70.54% to 4.46/4.08/4.06%.
Tree receiver bounds: the side and far boxes give rejection mask 0x0a.
Rejecting intersections as well gives 0x6f and fails.
A4 Metal: high at 100 m / low at 50 m is 1.1224 (minimum 1).
Omitting the high blend upload gives 0.1399. A 5,001-row high cull retains
250 m with the larger workspace and falls to 120 m with the 5,000-row control.
Forcing the high right cull
to fill gives three passes (high left plus two fresh low maps), with a
valid low beam. Removing the retry gives one pass and no valid maps.
Hour gate: level .5 packs lamp w .5, level 0 prepares nothing (377 checks / 0
failures); gate and w scale removed: 3 failures.
Dark asphalt (1% linear reflectance) at 50 m: .01655 radiance (>= .01);
old conversion .00000202 fails. Removing the clock's night conversion rejects the control.
Live M3 depth proof: 40–60 m road 36.246419/255, no beam 8.878215 (limit 30).
Car/world luma correction .301740; restoring the fixed rig gives 1 (limit .5).
Metal proof: production 298 checks / 0 failures; projection removed 12/244
failures, shadows removed 4/244, inverse-square removed 6/244 (ratio 2 vs 4).
25/50 m RGB .0100903809/.00252259523; unchanged alpha .222; three blockers 0.
Off/main: guest calls 0/0, allocations 0/0, textures 0/0, draws 1/1.
107 production/composed shader libraries compile, including 18 rain-cover/film
and 8 clearcoat compositions (431 checks / 0 failures). The original fragment
slots fail Metal compilation with two resource-reservation errors on the first
sheltered receiver; the fixed slots compile every composition.
Cache warming: valid / HL_RECEIVER|CLEARCOAT / valid records warm 2 shaders;
deliberately restoring the invalid-variant break warms 1 (On and Off alike).
Absolute-coordinate control:
1/248 failures, grazing-road visibility 0 versus 1; resident BVH selections 6/6 including both single-lamp damage cases.
The translated visibility and TreeCull functions run, including a blocker outside
main-camera clipping. Runtime integration is checked independently
of the optical helper, including the pre-opaque hook, composite variant keys,
main-view admission, fresh state and the native Off allocation/draw baseline.
Fix pass checks (new fixture vs the previous headlights.m): 337 checks / 0 failures
now; 19 failures on the old code: receivers admitted only for the render-target
entry the prepared eView names (old code compared the entry with the eView, so no
receiver drew: receiver_draws 0 vs 22), snapshot bindings restored with exact
reference counts (old: bound buffer 0 refs and freed while bound, cast buffer 2;
now 1/1/0), and a diagnostic list naming headlighton enabling the feature without
the switch (old: disabled).
Night beam: all 75 valid replacement surface cases compile. A separate binary
restores SHA-256-pinned original illuminance and road-normal code; its light
shoulder and above-cutoff spill checks fail. Off matches that original kernel.
Held 2160-line proof: clipping 11.205% -> .854%, raw asphalt 9x9 std/mean
.376 -> .120, edge 64 -> 130 px, tagged grass coverage 0% -> 99.455%; reach
31.335/255 >= 30 (no beam 8.949), noon RGB MAD .00194/255. The depth-selected
speckle sample is on the lamp axis at 20 m, avoiding a replay-dependent edge.
Near-road mean 91.542 remains below the separate 140–190 brightness aim.
Night pool colour: three road texels 10 m ahead (asphalt code .35, paint .9,
leaf .75/.5/.25). Production paint/asphalt 2.571 (minimum 2) and leaf red/blue
3.000 (maximum 3.05), the texture's own code ratios; the held earlier curve
(`night-colour-old`) gives 1.280 and 10.270 and fails both.
Road reach default: unset and on prepare optics.y -1, off and 0 prepare .85;
a binary with the earlier default prepares .85 when unset and fails.
"""
from pathlib import Path
import hashlib
import os
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RT = ROOT / 'runtime'
ORIGINAL_ROAD_NORMAL = '        if(material==2||material==3)snprintf(normal,sizeof normal,"hl_normalmap(pi.hl_world,normalize(pi.hl_normal),pi.hl_uv,tex1.sample(smp1,pi.hl_uv).xyz*2.0f-1.0f)");'
ORIGINAL_ROAD_NORMAL_SHA256 = 'b6a84d1e5208c84d815c00bc038ed223886c9a4d3f2b5cc11d49f4c8e933ab1e'
ORIGINAL_NIGHT_MATH = '"static float hl_lux(float3 p,float3 n,float3 gn,constant HLLampGPU &l,depth2d<float> map) {\\n"\n" if(l.position.w==0)return 0;float3 d=p-l.position.xyz;float r=length(d);if(r<.1f||r>=120)return 0;d/=r;\\n"\n" float x=dot(d,l.right.xyz),y=dot(d,l.up.xyz),z=dot(d,l.forward.xyz);if(z<=0)return 0;\\n"\n" float h=atan2(x,z)*57.2957795131f,v=atan2(y,length(float2(x,z)))*57.2957795131f;\\n"\n" float fade=r<=100?1:(120-r)/20;return hl_cookie(h,v)*max(-dot(n,d),0.0f)*fade/(r*r)*hl_visibility(p,gn,l,map)*l.position.w;\\n"\n"}\\n"\n"static float3 hl_light(float3 p,float3 n,float3 albedo,float3 fog,constant HLConstants &k,depth2d<float> a,depth2d<float> b) {\\n"\n" if(k.frame.z==0||k.frame.x!=k.frame.y)return float3(0);\\n"\n" if(any((as_type<uint3>(p)&0x7f800000u)==0x7f800000u)||any((as_type<uint3>(n)&0x7f800000u)==0x7f800000u)||abs(dot(n,n)-1.0f)>.01f)return float3(0);\\n"\n" float3 gn=cross(dfdx(p),dfdy(p));\\n"\n" float e=hl_lux(p,n,gn,k.lamps[0],a)+hl_lux(p,n,gn,k.lamps[1],b);return hl_linear(saturate(albedo))*e*(1.0f/314.159265359f)*fog;\\n"\n"}\\n"\n'
ORIGINAL_NIGHT_MATH_SHA256 = 'd8908008d7ee52acac8aaf0ae7a27932136365d1d89b03899264aa5a95c6ef1c'
ORIGINAL_LAMP_PACK = '    for(int i=0;i<2;++i){headlights_pack_lamp(&lamps[i],&prepared.lamps[i]);prepared.lamps[i].position[3]*=level;} /* w: lamp strength */'
ORIGINAL_LAMP_PACK_SHA256 = '55bf0a8b99b83913dbabf94bb023c40e03e34e3fcc1c253ae592bfd0549fca38'
ORIGINAL_COOKIE_RETURN = '" return mix(mix(hl_cd[y*HL_NX+x],hl_cd[y*HL_NX+x+1],u),mix(hl_cd[(y+1)*HL_NX+x],hl_cd[(y+1)*HL_NX+x+1],u),t);\\n"'
ORIGINAL_COOKIE_SHA256 = '36733f1eba9c24704e6290693a1be455e597b7f8e14b14d1892c39392c9628e3'
ORIGINAL_WORLD_PACK = '    hl_object_world(&dev.vsc[wvp],world);\n    for(int i=0;i<4;++i)for(int j=0;j<4;++j)out->world[j][i]=world[i][j];\n    if(!hl_inverse(world,inverse)){headlights_missed();return 0;}\n'  # no lamp-origin subtraction
ORIGINAL_WORLD_SHA256 = '273b443eb60ba0b540c349ea26358ceac73a3795f8b141b213c2358de634de0e'
def switch_registry(root):
    """runtime/switches.tsv, or None in a public copy. The registry is dev-only (tools/publish/denylist.txt keeps it out
    of the public repos), so only a tree without tools/publish may lack it; in the dev repo a missing file still fails."""
    path = root / 'runtime/switches.tsv'
    if path.is_file() or (root / 'tools/publish').is_dir():
        return path.read_text()
    print('skip: switch registry checks (runtime/switches.tsv is not exported to the public repo)', flush=True)
    return None



def run(args, expected=0, env=None):
    p = subprocess.run(list(map(str, args)), cwd=ROOT, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, text=True, env=env)
    if p.returncode != expected:
        raise AssertionError(f'{Path(str(args[0])).name}: exit {p.returncode}, expected {expected}\n{p.stdout[-6500:]}')
    return p.stdout



def function(source, name):
    match = re.search(r'^(?:static )?[^\n]*\b' + re.escape(name) + r'\([^{};]*?\)\s*\{', source, re.M)
    assert match, name
    start = source.index('{', match.start()); depth = 0
    for token in re.finditer(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*.*?\*/|[{}]', source[start:], re.S):
        if token[0] == '{': depth += 1
        elif token[0] == '}':
            depth -= 1
            if not depth: return source[match.start():start + token.end()] + '\n'
    raise AssertionError(name)


def initializer(source, name):
    match = re.search(r'^static const char ' + name + r'\[\]\s*=\s*(.*?);\s*\n', source, re.M | re.S)
    assert match, name
    return match[0]


def compatibility_header(tmp):
    # Copy the production generators verbatim, including generated game literals.
    # Only unrelated runtime option callbacks are inert fixture dependencies.
    material = (RT / 'materials.m').read_text()
    real = (RT / 'realworld_materials.c').read_text()
    text = '#include "../host/shaders/sm_coverage.h"\n'
    text += '#include "gen/pc_shader_lits.inc"\n#include "gen/car_shadow_off.inc"\n#include "gen/x360_shader_lits.inc"\n'
    text += re.search(r'^#define CAR_PAINT_POW_MSL .*?(?=\n\n)', material, re.M | re.S)[0] + '\n'
    text += initializer(material, 'car_paint_msl')
    text += '#include "lighting_colour.h"\n#include "night_lamps.h"\n'
    text += 'int car_light_sum_on, car_lamp_reflections_on=1, car_locallight_on=1;\n#include "car_locallight.h"\n'
    for name in ('car_local_math', 'car_lamp_radiance_msl'):
        text += initializer(material, name)
    text += '#include \"gen/port_rain_ripples.inc\"\nstatic int ripple_provider = 1;\n'
    for name in ('ripple_ps_helpers', 'port_ripple_ps_helpers', 'parallax_ps_helpers'):
        text += initializer(material, name)
    text += 'static int car_light_hdr(void){return 1;}\n'
    for name in ('edit', 'count', 'dup_replace', 'car_vs_patch', 'car_vs_nm_patch', 'car_t0_ps_patch',
                 'car_lamp_radiance_shader', 'car_local_shader', 'ripple_vs_patch', 'ripple_ps_patch', 'parallax_ps_patch'):
        text += function(material, name)
    text += initializer(real, 'optics')
    for name in ('replace', 'realworld_materials_vertex', 'realworld_materials_pixel'):
        text += function(real, name)
    coat = (RT / 'clearcoat.c').read_text()
    text += initializer(coat, 'coat_math')
    for name in ('replace_once', 'clearcoat_patch', 'clearcoat_vertex', 'clearcoat_t0_patch'):
        text += function(coat, name)
    # The fixture supplies the already generated production ripple source to
    # the shelter wrapper, including its optional production film patch.
    text += '''
static const char *composition_base;
char *roadfilm_patch(const char *);
char *mat_replace(const uint32_t *t,uint32_t n,const SmResult *r,int *id) {
    return strdup(composition_base);
}
char *mat_roadfilm_shader(const uint32_t *t,uint32_t n,const SmResult *r,int *id) {
    return roadfilm_patch(composition_base);
}
'''
    rain = (RT / 'rain_cover.m').read_text()
    for name in ('cover_edit', 'rain_cover_shader'):
        text += function(rain, name)
    (tmp / 'headlights_compat.inc').write_text(text)
    translated = '#include "runtime.h"\nvoid f_006BE800(Cpu *);\nvoid f_006CF2B0(Cpu *);\nvoid f_004FCA70(Cpu *);\nvoid f_00729120(Cpu *);\n'
    for file, name in (('speed_40.c', 'f_006CF2B0'), ('speed_45.c', 'f_00729640')):
        translated += function((ROOT / 'recomp/out' / file).read_text(), name)
    (tmp / 'headlights_culling.inc').write_text(translated)

def cache_warm_fixture():
    # Execute the full production reader; only compilation/dispatch dependencies
    # are inert. Distinct token payloads keep the two valid records independent.
    render = (RT / 'render.m').read_text()
    warmer = function(render, 'shader_cache_warm')
    source = r'''
#include "game_select.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define HEADLIGHTS_CORE_ONLY
#include "headlights.h"
#include "materials.h"
#include "roadfilm.h"
#include "rain_cover.h"
#include "realworld_materials.h"
#include "clearcoat.h"
typedef struct { uint64_t key; } ShaderEntry;
static ShaderEntry entries[3], *shaders[3];
static int nshaders, submitted, enabled;
static const char *fixture_path;
static int shader_q, shader_workers[4];
#define DISPATCH_QUEUE_SERIAL 0
static int dispatch_queue_create(const char *name, int flags) { return 0; }
static void cache_path(char *out, size_t size) { snprintf(out, size, "%s", fixture_path); }
int headlights_enabled(void) { return enabled; }
int headlights_night_enabled(void) { return enabled; }
int rt_shadow_requested(void) { return 0; }
int rain_cover_on(void) { return 1; }
static void shader_catalogue_warm(void) {}
static int shader_shape(const uint32_t *t, uint32_t n, uint64_t hash) { return 0; }
static SmOptions shader_options(int shape, const SmOptions *opt) { return *opt; }
static ShaderEntry *new_entry(uint64_t key, const uint32_t *t, uint32_t n,
                              const SmOptions *opt, uint32_t variant) {
    assert(nshaders < 3);
    ShaderEntry *e = &entries[nshaders];
    e->key = key; shaders[nshaders++] = e; return e;
}
static void shader_submit(ShaderEntry *e) { ++submitted; }
'''
    source += function(render, 'fnv')
    source += function(render, 'shader_headlight_base_valid')
    source += function(render, 'shader_cache_variant_valid')
    main = r'''
int main(int argc, char **argv) {
    assert(argc == 2); fixture_path = argv[1];
    FILE *f = fopen(fixture_path, "wb"); assert(f);
    uint32_t hdr[] = {0x4353464Eu, sizeof(SmOptions) + 4};
    assert(fwrite(hdr, sizeof hdr, 1, f) == 1);
    uint32_t variants[] = {0, HL_RECEIVER | 11, 0};
    for (unsigned i = 0; i < 3; ++i) {
        SmOptions opt = {0}; uint32_t n = 2, tokens[] = {i + 1, 0xffff};
        assert(fwrite(&opt, sizeof opt, 1, f) == 1);
        assert(fwrite(&variants[i], 4, 1, f) == 1);
        assert(fwrite(&n, 4, 1, f) == 1);
        assert(fwrite(tokens, sizeof tokens, 1, f) == 1);
    }
    assert(fclose(f) == 0);
    int failed = 0;
    for (enabled = 0; enabled <= 1; ++enabled) {
        nshaders = submitted = 0;
        shader_cache_warm();
        printf("cache warm %s: %d\n", enabled ? "On" : "Off", submitted);
        if (submitted != 2) failed = 1;
    }
    return failed;
}
'''
    skip = re.search(r'if \(!shader_cache_variant_valid\(variant\)\) \{.*?\n            \}', warmer, re.S)
    assert skip, 'missing invalid-variant skip'
    broken = warmer[:skip.start()] + 'if (!shader_cache_variant_valid(variant)) break;' + warmer[skip.end():]
    with tempfile.TemporaryDirectory(prefix='headlights-cache-') as folder:
        tmp = Path(folder)
        for name, reader, expected in (('fixed', warmer, 0), ('broken', broken, 1)):
            code = tmp / f'{name}.c'
            code.write_text(source + reader + main)
            exe = tmp / name
            run(['clang', '-std=c11', '-I', RT, '-I', ROOT / 'recomp', code, '-o', exe])
            output = run([exe, tmp / 'cache.bin'], expected=expected)
            count = 2 if name == 'fixed' else 1
            assert f'cache warm Off: {count}' in output
            assert f'cache warm On: {count}' in output
            print(f'{name}: {output.strip()}', flush=True)


def surface_preload_fixture():
    render = (RT / 'render.m').read_text()
    preload = function(render, 'shader_preload_variant')
    step1 = '''            if (headlights_enabled() && shader_headlight_base_valid(variant)) {
                shader_preload_variant(s, opt, variant | HL_RECEIVER);
                if (e.refl.shader_type == SM_VERTEX) shader_preload_variant(s, opt, variant | HL_CASTER);
            }'''
    assert hashlib.sha256(step1.encode()).hexdigest() == '743bf389bb998114f399d0338d47472fa19d1773e707240e60d1821ab883bd3d'
    first = preload.index('            if (!(variant & HL_VARIANTS)')
    last = preload.index('\n        }', first)
    broken = preload[:first] + step1 + preload[last:]
    fixture = r'''
#include "game_select.h"
#include <stdio.h>
#include <stdlib.h>
#define HEADLIGHTS_CORE_ONLY
#include "headlights.h"
#include "materials.h"
#include "roadfilm.h"
#include "rain_cover.h"
#include "realworld_materials.h"
#include "clearcoat.h"
typedef struct { uint32_t *tokens; unsigned ntokens; uint64_t tokens_hash; } Obj;
typedef struct {
    uint32_t *tokens; unsigned ntokens, variant; SmOptions opt; SmResult refl;
} ShaderEntry;
static unsigned night, special, ordinary, casters;
int headlights_enabled(void) { return 1; }
int rt_shadow_requested(void) { return 0; }
int rt_shadow_supported(void) { return 0; }
int headlights_material(uint64_t shader) { return shader != 0; }
int headlights_night_enabled(void) { return night; }
static int shader_shape(const uint32_t *t, unsigned n, uint64_t h) { return 0; }
static SmOptions shader_options(int shape, const SmOptions *opt) { return *opt; }
int sm_translate(const uint32_t *t, size_t n, const SmOptions *opt, SmResult *out) {
    out->shader_type = SM_VERTEX;
    return 0;
}
void sm_result_free(SmResult *r) {}
static char *shader_replacement(ShaderEntry *e) { return malloc(1); }
static void get_shader_variant(Obj *s, const SmOptions *opt, uint32_t variant) {
    if (variant == HL_RECEIVER) ++ordinary;
    else if ((variant & HL_VARIANTS) == HL_RECEIVER) ++special;
    if ((variant & HL_VARIANTS) == HL_CASTER) ++casters;
}
'''
    fixture += function(render, 'shader_headlight_base_valid')
    fixture += function(render, 'shader_cache_variant_valid')
    main = r'''
int main(void) {
    Obj shader = {0};
    SmOptions options = {0};
    for (night = 0; night <= 1; ++night) {
        special = ordinary = casters = 0;
        for (unsigned i = 0; i <= 10; ++i) shader_preload_variant(&shader, &options, i);
        shader_preload_variant(&shader, &options, MAT_VARIANT_GLASS);
        shader_preload_variant(&shader, &options, MAT_VARIANT_TREES);
        shader_preload_variant(&shader, &options, MAT_VARIANT_WATER);
        printf("beam %s: %u grass/tree/glass receiver variants; %u base receivers, %u casters\n",
               night ? "On" : "Off", special, ordinary, casters);
        if (ordinary != 1 || casters != 1 || special != 12 * night) return 1;
    }
    return 0;
}
'''
    with tempfile.TemporaryDirectory(prefix='headlights-preload-') as folder:
        tmp = Path(folder)
        for name, code, expected in (('step1', broken, 1), ('current', preload, 0)):
            src, exe = tmp / f'{name}.c', tmp / name
            src.write_text(fixture + code + main)
            run(['clang', '-std=c11', '-I', RT, '-I', ROOT / 'recomp', src, '-o', exe])
            print(f'{name}: {run([exe], expected=expected).strip()}', flush=True)


def integration():
    mirror = (RT / 'mirror.c').read_text()
    hook = mirror.split('void f_00723FA0(Cpu *c)', 1)[1].split('\n}', 1)[0]
    assert hook.index('headlights_prepare(') < hook.index('f_00723FA0_orig(')
    render = (RT / 'render.m').read_text()
    assert '#include "headlights.h"' in render
    assert 'vse->variant|headlight' in render and 'pse->variant|headlight' in render
    assert 'headlights_bind(enc,&headlight_constants,headlight!=HL_CASTER)' in render
    assert 'if(headlights_casting())rt0=headlights_colour()' in render
    assert 'if(headlights_casting())dst=headlights_depth()' in render
    assert 'if(headlights_casting()){geometry();headlights_drawn(0);return;}' in render
    assert 'headlights.m' in (RT / 'build.sh').read_text()
    assert 'headlight_profile.c' in (RT / 'build.sh').read_text()
    assert 'lamp_pools.m' in (RT / 'build.sh').read_text()
    gpupass = (RT / 'gpupass.m').read_text()
    assert 'headlights_profile_arm(serial)' in gpupass and 'beam_gpu.tsv' in gpupass
    assert 'night_lamps_current(&count)' in (RT / 'lamp_pools.m').read_text()
    assert 'render_mw_lamp_pools(' in (RT / 'x360_post.m').read_text()
    assert 'headlights_test.py / headlights_test.m' in (RT / 'offline_tests.sh').read_text()
    registry = switch_registry(ROOT)
    assert registry is None or 'NFS_HEADLIGHT_PROJECTION\topt\ton\t' in registry
    print('pre-opaque hook / composite shaders / target-depth binding / On default PASS', flush=True)


def main():
    assert hashlib.sha256(ORIGINAL_ROAD_NORMAL.encode()).hexdigest() == ORIGINAL_ROAD_NORMAL_SHA256
    assert hashlib.sha256(ORIGINAL_NIGHT_MATH.encode()).hexdigest() == ORIGINAL_NIGHT_MATH_SHA256
    assert hashlib.sha256(ORIGINAL_LAMP_PACK.encode()).hexdigest() == ORIGINAL_LAMP_PACK_SHA256
    integration()
    cache_warm_fixture()
    surface_preload_fixture()
    data = ROOT / 'host/shaders/testdata'
    required = [data / 'world/t0_world_p0_vs_1_1.bin',
                ROOT / 'recomp/out/speed_40.c', ROOT / 'recomp/out/speed_45.c',
                *(RT / 'gen' / f for f in ('x360_shader_lits.inc', 'x360_shader_body.inc', 'pc_shader_lits.inc', 'car_shadow_off.inc'))]
    if not all(p.exists() for p in required) or any(
            len(list((data / group).glob('t[0-5]_*_ps_*.bin'))) != 6
            for group in ('world', 'worldnormalmap', 'worldreflect', 'car')):
        print('SKIP: needs private shader fixtures, generated literals and translated culling'); return 3
    with (RT / 'gen/x360_shader_lits.inc').open() as generated:
        if '#define X360_SHADER_LITS 1' not in generated.read(4096):
            print('SKIP: needs generated X360 shader literals'); return 3
    if '#define X360_SHADER_BODIES 1' not in (RT / 'gen/x360_shader_body.inc').read_text()[:4096]:
        print('SKIP: needs generated X360 shader bodies'); return 3
    with tempfile.TemporaryDirectory(prefix='headlights-') as folder:
        tmp = Path(folder)
        compatibility_header(tmp)
        objects = []
        for file in ('sm_parse.cpp', 'sm_msl.cpp'):
            obj = tmp / (Path(file).stem + '.o')
            run(['clang++', '-std=c++17', '-O1', '-c', ROOT / 'host/shaders' / file, '-o', obj])
            objects.append(obj)
        def compile_fixture(name, source=None):
            executable = tmp / name
            include = [f'-DHEADLIGHTS_SOURCE="{source}"'] if source else []
            run(['clang', '-O1', '-g', '-fobjc-arc', '-I', ROOT / 'recomp', '-I', ROOT / 'recomp/out',
                 '-I', RT, '-I', tmp, *include, RT / 'headlights_test.m', RT / 'headlight_profile.c',
                 RT / 'autobeam.c', *objects, '-lc++', '-framework', 'Foundation', '-framework', 'Metal',
                 '-o', executable])
            return executable

        executable = compile_fixture('headlights')
        env = dict(os.environ, NFS_HEADLIGHT_PROJECTION='off', NFS_NIGHT_BEAM='off',
                   NFS_AUTO_BEAM='off', MTL_DEBUG_LAYER='1')
        normal = subprocess.run([executable, data], cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, env=env)
        if normal.returncode == 3:
            print(normal.stdout[-1000:]); return 3
        if normal.returncode:
            raise AssertionError(f'production exit {normal.returncode}\n{normal.stdout[-6500:]}')
        assert 'paint sum=0' in normal.stdout and 'paint sum=1' in normal.stdout
        evidence = [normal.stdout]
        print(normal.stdout.strip(), flush=True)
        for mutation in ('projection', 'shadows', 'falloff', 'absolute'):
            result = run([executable, data, mutation], expected=1, env=env)
            evidence.append(result)
            print(result[result.rfind('headlights '):].strip(), flush=True)
        result = run([executable, data, 'sky-schedule-old'], expected=1, env=env)
        assert 'maps before sky 0, total 2' in result and 'sky_passes-start==before_sky' in result
        evidence.append(result)
        result = run([executable, data, 'ray-sky-schedule-old'], expected=1, env=env)
        assert 'ray maps before sky 0, total 1' in result and 'sky_ray_maps-start==before_sky' in result
        evidence.append(result)
        # The independent TPK reader handles the pixel chunk's pack-relative
        # alignment; the production renderer obtains the same texture by hash.
        sys.path.insert(0, str(ROOT / 'tools_snapshot'))
        import x360_tex
        sys.path.insert(0, str(RT))
        import materials_stub_test
        bun = ROOT.parent / 'Need For Speed Most Wanted Black Edition/GLOBAL/GLOBALB.BUN'
        if not bun.is_file():
            print('SKIP: night optical proof needs the player GLOBALB.BUN'); return 3
        cookie = [p for name, key, w, h, fmt, p in x360_tex.textures_in(bun.read_bytes(), align=0x80)
                  if key == 0x28EEFA9C and (w, h, fmt) == (128, 64, 21)]
        assert len(cookie) == 1, 'missing or ambiguous shipped HEADLIGHTS'
        cookie_file = tmp / 'headlights.raw'; cookie_file.write_bytes(cookie[0][:128*64*4])
        surfaces = tmp / 'surfaces'
        cases = materials_stub_test.emit((RT / 'materials.m').read_text(), RT / 'gen', surfaces)
        # Glossy t0 uses s1 for reflection, so the synthetic s1-depth
        # combination is not a valid technique. Every valid case is required.
        required_surfaces = {name: payload for name, payload in cases.items()
                             if name.split('_')[0] in ('grass', 'trees', 'glass')
                             and name != 'glass_1_0_0_1.metal'}
        assert {name.split('_')[0] for name in required_surfaces} == {'grass', 'trees', 'glass'}
        assert all(payload is not None for payload in required_surfaces.values()), 'missing replacement surface source'
        night = run([executable, data, 'night', cookie_file, surfaces], env=dict(env, NFS_NIGHT_BEAM='on'))
        compiled = int(re.search(r'night replacement surfaces: (\d+) shader libraries', night)[1])
        assert compiled == len(required_surfaces), 'incomplete replacement shader coverage'
        optical_source = (RT / 'headlights.m').read_text()
        cookie_start = optical_source.index('"static float hl_retail_cookie(')
        cookie_end = optical_source.index(r'"}\n"', cookie_start) + len(r'"}\n"')
        original_cookie = optical_source[cookie_start:cookie_end]
        assert hashlib.sha256(original_cookie.encode()).hexdigest() == '9ea6813850be56a5cbcf30ef5c2a31fe83390b233395695a6024733817408b45'
        night_env = dict(env, NFS_NIGHT_BEAM='on')
        cull_env = dict(env, NFS_AUTO_BEAM='on', NFS_TEST_AUTO_BEAM='high')
        cull = run([executable, data, 'autobeam-cull'], env=cull_env)
        reach = run([executable, data, 'autobeam-reach', cookie_file, surfaces], env=night_env)
        source = (RT / 'headlights.m').read_text()
        def control(name, before, after):
            assert source.count(before) == 1
            path = tmp / (name + '.m')
            path.write_text(source.replace(before, after, 1))
            return compile_fixture(name, path)

        # Restore the first foreground attempt on the original projection.
        anchor = '" float3 code=saturate(albedo),reflectance=hl_linear(code);'
        fade = control('beam-near-fade', anchor,
                       r'" if(k.optics.w==.5f)e*=smoothstep(2.5f,13.0f,distance(p,.5f*(k.lamps[0].position.xyz+k.lamps[1].position.xyz)));\n"'
                       + '\n' + anchor)
        for binary, setting, expected in ((executable, 'on', 0), (executable, 'off', 1), (fade, 'off', 1)):
            result = run([binary, data, 'beam-near', cookie_file, surfaces], expected=expected,
                         env=dict(night_env, NFS_BEAM_NEAR=setting))
            if binary == fade:
                assert 'loss<=.03f' in result, result
            print(result.strip(), flush=True)
            evidence.append(result)
        old_capacity = control('autobeam-old-capacity', 'high_rows=24000', 'high_rows=5000')
        cull_small = run([old_capacity, data, 'autobeam-cull'], expected=1, env=cull_env)
        no_fallback = control('autobeam-no-fallback', 'if(blend>0&&!valid) {', 'if(0) {')
        cull_broken = run([no_fallback, data, 'autobeam-cull'], expected=1, env=cull_env)
        no_upload = control('autobeam-no-upload', 'o->forward[3]=k;', 'o->forward[3]=0;')
        reach_broken = run([no_upload, data, 'autobeam-reach', cookie_file, surfaces], expected=1, env=night_env)
        tree_broken = control('tree-beam-bounds-broken', 'if(!outside)return 0;', 'if(!outside)continue;')
        tree_good = run([executable, data, 'tree-beam-bounds'], env=night_env)
        tree_bad = run([tree_broken, data, 'tree-beam-bounds'], expected=1, env=night_env)
        print(tree_good.strip(), flush=True)
        print(tree_bad.strip(), flush=True)
        evidence += [tree_good, tree_bad]
        world_broken = control('world-receiver-bounds-broken', 'mesh=receiver_mesh;', 'mesh=0;')
        for binary, expected in ((executable, 0), (world_broken, 1)):
            result = run([binary, data, 'world-receiver-bounds'], expected=expected, env=env)
            print(result.strip(), flush=True)
            evidence.append(result)
        assert 'fresh low maps 1, passes 3' in cull
        assert '5001 requested, 5000 capacity, valid 1, range 120 m' in cull_small
        assert 'fresh low maps 0, passes 1' in cull_broken
        for output in (cull, cull_small, cull_broken, reach, reach_broken):
            print('\n'.join(line for line in output.splitlines() if line.startswith(('A4 cull', 'C1:'))), flush=True)
        evidence += [cull, cull_small, cull_broken, reach, reach_broken]
        # Realistic reach is the default. The shader source is one for both
        # choices, so the prepared constants decide the picture; the control
        # binary has the earlier default and must give the earlier constants.
        def road_reach(binary, value):
            chosen = dict(night_env)
            chosen.pop('NFS_REALISTIC_REACH', None)
            if value is not None:
                chosen['NFS_REALISTIC_REACH'] = value
            output = run([binary, data, 'road-reach'], env=chosen)
            return re.search(r'road reach constants:[^\n]+', output)[0]
        old_default = control('road-reach-old-default',
                              'realistic=!(s&&(!strcmp(s,"0")||!strcasecmp(s,"off")));',
                              'realistic=s&&(!strcmp(s,"1")||!strcasecmp(s,"on"));')
        unset, off, zero = (road_reach(executable, value) for value in (None, 'off', '0'))
        was_on, was_default = road_reach(old_default, 'on'), road_reach(old_default, None)
        assert unset == was_on == road_reach(executable, 'on') and ' -1 ' in unset, (unset, was_on)
        assert off == zero == was_default and ' 0.85 ' in off, (off, zero, was_default)
        assert unset != was_default, 'the earlier default must fail this check'
        for label, output in (('default', unset), ('off', off), ('earlier default (fails)', was_default)):
            print(label, output, flush=True)
        evidence += [unset, off, was_default]
        a1_old = run([executable, data, 'night-a1-old', cookie_file, surfaces], expected=1, env=night_env)
        a1_new = run([executable, data, 'night-a1', cookie_file, surfaces], env=night_env)
        for output in (a1_old, a1_new):
            print(re.search(r'A1 Metal:[^\n]+', output)[0], flush=True)
        evidence += [a1_old, a1_new]
        colour_old = run([executable, data, 'night-colour-old', cookie_file, surfaces], expected=1, env=night_env)
        colour_new = run([executable, data, 'night-colour', cookie_file, surfaces], env=night_env)
        for output in (colour_old, colour_new):
            print(re.search(r'night colour:[^\n]+', output)[0], flush=True)
        evidence += [colour_old, colour_new]
        current_normal = next(line for line in optical_source.splitlines() if 'if(material==2||material==3)snprintf' in line)
        optical_source = optical_source.replace(current_normal, ORIGINAL_ROAD_NORMAL, 1)
        start = optical_source.index('"static float hl_lux(')
        end = optical_source.index('"static float3 hl_road_colour(', start)
        # Only the new call signature is adapted; the restored optical and
        # irradiance functions themselves are the SHA-256-pinned original.
        adapter = '\n"static float3 hl_light(float3 p,float3 n,float3 albedo,float3 fog,constant HLConstants &k,depth2d<float> a,depth2d<float> b,texture2d<float> cookie,float road=0,bool car=false) {return hl_light_original(p,n,albedo,fog,k,a,b); }\\n"\n'
        pinned = ORIGINAL_NIGHT_MATH.replace('hl_lux(', 'hl_lux_original(').replace('hl_light(', 'hl_light_original(')
        restored = tmp / 'original-night.m'
        restored.write_text(optical_source[:start] + pinned + adapter + optical_source[end:])
        original_binary = compile_fixture('original-night', restored)
        original = run([original_binary, data, 'night-old', cookie_file, surfaces], expected=1, env=env)
        current_off = run([executable, data, 'night-old', cookie_file, surfaces], expected=1, env=env)
        pattern = r'night original:[^\n]+'
        assert re.search(pattern, current_off)[0] == re.search(pattern, original)[0], (current_off, original)
        evidence += [night, original]
        print(night.strip(), flush=True); print(original.strip(), flush=True)
        # Recompile the pinned original packing fragment, with every other
        # production dependency unchanged. The clock still requests night
        # units; this old path drops them, reproducing the original weak beam.
        source = (RT / 'headlights.m').read_text()
        current = re.search(r'    for\(int i=0;i<2;\+\+i\) \{\n        hl_pack_lamp\([^\n]+\n'
                            r'        prepared.lamps\[i\].position\[3\]\*=strength;\n    }', source)[0]
        old = tmp / 'old-pack.m'
        old.write_text(source.replace(current, '    float level=strength/daynight_headlight_scale();\n' + ORIGINAL_LAMP_PACK, 1))
        binary = compile_fixture('old-pack', old)
        result = run([binary, data, 'old-pack'], expected=1, env=env)
        assert 'night road at 50m radiance 2.0199' in result, result
        evidence.append(result)
        print(result[result.rfind('night road at 50m'):].strip(), flush=True)
        # Restore only the two pinned original optical/coordinate fragments.
        assert hashlib.sha256(ORIGINAL_COOKIE_RETURN.encode()).hexdigest() == ORIGINAL_COOKIE_SHA256
        assert hashlib.sha256(ORIGINAL_WORLD_PACK.encode()).hexdigest() == ORIGINAL_WORLD_SHA256
        broken = source.replace('u),t)*edge;', 'u),t);', 1)
        assert ORIGINAL_COOKIE_RETURN in broken
        start = broken.index('    hl_object_world(', broken.index('int headlights_draw('))
        end = broken.index('    for(int i=0;i<3;++i)for(int j=0;j<3;++j)out->normal', start)
        broken = broken[:start] + ORIGINAL_WORLD_PACK + broken[end:]
        original = tmp / 'original-wall.m'
        original.write_text(broken)
        binary = compile_fixture('original-wall', original)
        result = run([binary, data, 'original-wall'], expected=1, env=env)
        assert float(re.search(r'beam angular edge step ([0-9.]+)', result)[1]) > 10, result
        assert float(re.search(r'wall visibility grain ([0-9.]+)', result)[1]) > 1, result
        evidence.append(result)
        print('\n'.join(line for line in result.splitlines() if 'edge step' in line or 'visibility grain' in line), flush=True)
        cache = Path(os.environ.get('NFS_METAL_CACHE', ROOT / '.metal-cache'))
        cache.mkdir(parents=True, exist_ok=True)
        (cache / 'headlights-proof.log').write_text('\n'.join(evidence))
        print('headlights_test PASS: real shaders, admission, depth, alpha and failing controls')
    return 0


def capture_proof(folder, stem):
    """Held midnight proof: 40–60 m road >= 30/255; optional old-rig comparison.

    The missing-beam pass must fail the reach limit. When supplied, the old-rig
    pass must also fail its car/world correction limit.
    A raw car/road ratio limit of 1.5 rejected a scaled red car at 1.631915:
    unlike the rig attenuation, paint and road reflectance are not identical.
    The held ratio of those ratios cancels that material difference; restoring
    the fixed rig gives 1 and fails .5. Road positions use captured scene depth,
    avoiding the .65 m reference plane's mismatch on sloping actual scenery.
    """
    import numpy as np
    import struct
    from PIL import Image
    frames = {}
    variants = ['', '_headlightoff']
    if (folder / (stem + '_nightold.png')).exists():
        variants.append('_nightold')
    for variant in variants:
        pixels = np.asarray(Image.open(folder / (stem + variant + '.png')).convert('RGB').resize((960, 602)), dtype=float)
        frames[variant] = np.sum(pixels * [.2126, .7152, .0722], axis=2)
    def mean(pixels, box):
        x0, y0, x1, y1 = box
        return float(pixels[y0:y1, x0:x1].mean())
    body, road = (415, 415, 540, 485), (395, 312, 550, 335)
    ratios = [mean(frames[v], body) / mean(frames[v], road) for v in ('_headlightoff', '_nightold')] if '_nightold' in frames else None
    frame = int(stem.removeprefix('frame_'))
    log = (folder / 'events.log').read_text()
    # The event prefix uses capture numbering; the renderer serial can be one
    # ahead. Retain the serial-only match for older diagnostic logs.
    match = (re.search(rf'^f{frame} t\d+ headlights_view: frame=\d+ geometry=([^\n]+)', log, re.M)
             or re.search(rf'headlights_view: frame={frame} geometry=([^\n]+)', log))
    assert match, 'missing lamp/view diagnostic for this requested shot'
    geometry = np.fromstring(match[1], sep=',')
    assert len(geometry) == 28
    lamp, right, up, forward = geometry[:12].reshape(4, 3)
    vp = geometry[12:].reshape(4, 4)
    candidates = []
    for path in folder.glob('ssao_depth_*.aodz'):
        depth_frame = int(path.name.split('_')[2])
        if not frame <= depth_frame <= frame + 8:
            continue
        with path.open('rb') as f:
            magic, w, h, *_ = struct.unpack('<4sIIffff', f.read(28))
        if magic == b'AOZ2' and abs(w/h - 960/602) < .02:
            candidates.append((depth_frame - frame, path, w, h))
    assert candidates, 'missing held scene depth; include ssaon in BOOT_DIAG_LOOK_AB'
    _, path, w, h = min(candidates)
    depth = np.fromfile(path, dtype='<f4', offset=28).reshape(h, w)
    xs = np.minimum(w-1, ((np.arange(960)+.5)*w/960).astype(int))
    ys = np.minimum(h-1, ((np.arange(602)+.5)*h/602).astype(int))
    z = depth[np.ix_(ys, xs)]
    x, y = np.meshgrid(2*(xs+.5)/w-1, 1-2*(ys+.5)/h)
    clip = np.stack((x, y, z, np.ones_like(z)), axis=2)
    world = np.einsum('...i,ij->...j', clip, np.linalg.inv(vp))
    world = world[:, :, :3] / world[:, :, 3:4]
    relative = world - lamp
    along = np.sum(relative * forward, axis=2)
    lateral = np.sum(relative * right, axis=2)
    height = np.sum(relative * up, axis=2)
    normal = np.cross(np.gradient(world, axis=1), np.gradient(world, axis=0))
    normal_length = np.linalg.norm(normal, axis=2)
    flat = (normal_length > 1e-8) & (abs(np.sum(normal * up, axis=2)) >= .8 * normal_length)
    road_surface = (abs(lateral) <= 3) & (height > -5) & (height < 2) & flat & (z < 1)
    mask = (along >= 40) & (along <= 60) & road_surface
    assert mask.sum() >= 25, f'insufficient road pixels: {mask.sum()}'
    beam = [float(frames[v][mask].mean()) for v in ('', '_headlightoff')]
    if ratios:
        correction = ratios[0] / ratios[1]
        print(f'car/world night luma correction {correction:.6f}; broken fixed rig 1 (limit .5); raw ratios {ratios[0]:.6f}/{ratios[1]:.6f}')
        assert correction <= .5, 'car/world visible mismatch'
    print(f'40-60m road luma {beam[0]:.6f}; broken no beam {beam[1]:.6f} (minimum 30/255; {mask.sum()} pixels)')
    for lo, hi in ((5, 10), (10, 20), (20, 30)):
        near = (along >= lo) & (along < hi) & road_surface
        values = [float(frames[v][near].mean()) if near.any() else float('nan') for v in ('', '_headlightoff')]
        print(f'{lo}-{hi}m road luma On/Off {values[0]:.6f}/{values[1]:.6f}; pixels={near.sum()}')
    for variant in variants:
        pixels = frames[variant]
        print(f'{variant or "On"} body/road/wall luma {mean(pixels, body):.6f}/{mean(pixels, road):.6f}/{mean(pixels, (680, 265, 735, 320)):.6f}')
    assert beam[0] >= 30 > beam[1], 'road remains unreadable or ineffective broken control'
    return 0


def held_coordinates(folder, stem, box):
    """Reconstruct the held depth in lamp coordinates inside a pixel crop."""
    import struct
    import numpy as np

    frame = int(stem.removeprefix('frame_'))
    events = (folder / 'events.log').read_text()
    geometry = (re.search(rf'^f{frame} t\d+ headlights_view: frame=\d+ geometry=([^\n]+)', events, re.M)
                or re.search(rf'headlights_view: frame={frame} geometry=([^\n]+)', events))
    assert geometry, 'missing same-frame lamp/view transform'
    geometry = np.fromstring(geometry[1], sep=',')
    assert len(geometry) == 28
    lamp, right, up, forward = geometry[:12].reshape(4, 3)
    vp = geometry[12:].reshape(4, 4)
    depths = [(int(p.name.split('_')[2]) - frame, p) for p in folder.glob('ssao_depth_*.aodz')
              if frame <= int(p.name.split('_')[2]) <= frame + 16]
    assert depths, 'missing held scene depth (include ssaodepth)'
    depth_file = min(depths)[1]
    with depth_file.open('rb') as f:
        magic, w, h, *_ = struct.unpack('<4sIIffff', f.read(28))
    x0, y0, x1, y1 = box
    assert magic == b'AOZ2' and 0 <= x0 < x1 <= w and 0 <= y0 < y1 <= h
    depth = np.memmap(depth_file, mode='r', dtype='<f4', offset=28, shape=(h, w))[y0:y1, x0:x1]
    x, y = np.meshgrid(2 * (np.arange(x0, x1) + .5) / w - 1, 1 - 2 * (np.arange(y0, y1) + .5) / h)
    with np.errstate(all='ignore'):
        clip = np.stack((x, y, depth, np.ones_like(depth)), axis=2)
        world = np.einsum('...i,ij->...j', clip, np.linalg.inv(vp))
        world = world[:, :, :3] / world[:, :, 3:4]
        relative = world - lamp
        along = np.sum(relative * forward, axis=2)
        lateral = np.sum(relative * right, axis=2)
        elevation = np.sum(relative * up, axis=2)
        normal = np.cross(np.gradient(world, axis=1), np.gradient(world, axis=0))
        up_alignment = abs(np.sum(normal * up, axis=2)) / np.linalg.norm(normal, axis=2)
    return along, lateral, elevation, up_alignment, depth < 1


def autobeam_capture_proof(folder, stem):
    """Compare road luma on a matched dark-road high and held low frame."""
    from PIL import Image
    with Image.open(folder / (stem + '.png')) as image:
        w, h = image.size
    box = (w//3, h//3, 2*w//3, 2*h//3)
    along, side, elevation, alignment, valid = held_coordinates(folder, stem, box)
    road = valid & (alignment > .85) & (abs(side) < 2) & (abs(elevation) < 8)
    near = road & (abs(along - 50) < 1.5)
    far = road & (abs(along - 100) < 1.5)
    assert min(near.sum(), far.sum()) >= 25, 'insufficient depth-selected road'
    high = held_luma(folder, stem, '', box)
    low = held_luma(folder, stem, '_beamlow', box)
    high_100, low_50, low_100 = high[far].mean(), low[near].mean(), low[far].mean()
    print(f'C1 held: high 100 m {high_100:.4f}, low 50 m {low_50:.4f}, '
          f'low 100 m {low_100:.4f}, code luma /255 (pixels {far.sum()} and {near.sum()})')
    assert high_100 >= low_50 > low_100, 'road reach or ineffective low-beam control'
    return 0


def night_capture_proof(folder, road_stem, grass_stem, noon_folder, noon_stem):
    """Held 2160-line race 15.1.1: original look is the broken control.

    Road ranges come from scene depth and the logged lamp/view transform.
    The raw 9x9 sample is on the lamp axis at 20 m; tagged grass pixels use
    depth to select the median footprint. The screen crop excludes the HUD.
    Near-edge width uses a 31-pixel horizontal average and 9-pixel vertical
    average of beam-minus-unlit, then measures its descending 90-to-10% edge.
    """
    import json
    import numpy as np
    from PIL import Image

    def images(root, stem, variants):
        rgb = {v: np.asarray(Image.open(root / (stem + v + '.png')).convert('RGB'), dtype=float)
               for v in variants}
        luma = {v: np.sum(a * [.2126, .7152, .0722], axis=2) for v, a in rgb.items()}
        return rgb, luma

    variants = ('', '_beamold', '_headlightoff')
    step1_variant = '_beamstep1'
    have_step1 = (folder / (road_stem + step1_variant + '.png')).is_file()
    _, luma = images(folder, road_stem, variants + ((step1_variant,) if have_step1 else ()))
    height, width = luma[''].shape
    assert height == 2160, 'edge proof requires the requested 2160-line capture'
    def coordinates(stem):
        along, lateral, elevation, alignment, valid = held_coordinates(folder, stem, (0, 0, width, height))
        road = (alignment >= .8) & valid & (abs(lateral) <= 3) & (elevation > -5) & (elevation < 1)
        return road, along, lateral

    road, along, lateral = coordinates(road_stem)
    masks = {name: road & (along >= lo) & (along <= hi)
             for name, lo, hi in (('near', 8, 15), ('far', 40, 60), ('lit', 5, 60))}
    assert min(int(m.sum()) for m in masks.values()) >= 25, 'insufficient road samples'
    # Fix the sample to the road on the lamp axis at 20 m. A fixed screen
    # pixel can move onto the beam's smooth edge when the replay camera drifts.
    score = (along - 20) ** 2 + 16 * lateral ** 2
    score[~road] = np.inf
    sample_y, sample_x = np.unravel_index(np.argmin(score), score.shape)
    assert 4 <= sample_x < width - 4 and 4 <= sample_y < height - 4
    patch_box = (sample_x - 4, sample_y - 4, sample_x + 5, sample_y + 5)
    px0, py0, px1, py1 = patch_box
    report = {'speckle_window': [int(v) for v in patch_box]}
    for variant, name in (('_beamold', 'Off'), ('', 'On')):
        a = luma[variant]
        near = float(a[masks['near']].mean())
        far = float(a[masks['far']].mean())
        clip = float((a[masks['lit']] >= 200).mean() * 100)
        patch = a[py0:py1, px0:px1]
        speckle = float(patch.std() / patch.mean())
        profile = np.mean((a - luma['_headlightoff'])[1050:1650, 1285:1316], axis=1)
        profile = np.convolve(profile, np.ones(9) / 9, mode='valid')
        peak = int(profile.argmax())
        descending = profile[peak:]
        p90 = np.flatnonzero(descending <= .9 * profile[peak])
        p10 = np.flatnonzero(descending <= .1 * profile[peak])
        assert len(p90) and len(p10), 'edge falls outside the road crop'
        edge = int(p10[0] - p90[0])
        report[name] = dict(beam_8_15m=near, beam_40_60m=far, clip_percent=clip,
                            speckle_9x9=speckle, edge_pixels=edge)
        pairs = masks['near'][:, 2:] & masks['near'][:, :-2]
        report[name]['near_texture_rgb_luma_mad_2px'] = float(np.abs(a[:, 2:] - a[:, :-2])[pairs].mean())
    if have_step1:
        report['step1_beam_8_15m'] = float(luma[step1_variant][masks['near']].mean())
    _, grass = images(folder, grass_stem, variants)
    mask_pixels = np.asarray(Image.open(folder / (grass_stem + '_beammask.png')).convert('RGB'), dtype=float)
    # The replacement's existing magenta probe tags grass after its real
    # alpha/discard. This avoids counting a road strip as grass when AI drifts.
    grass_mask = ((mask_pixels[:, :, 0] > 1.6 * mask_pixels[:, :, 1]) &
                  (mask_pixels[:, :, 2] > 1.4 * mask_pixels[:, :, 1]) &
                  (np.minimum(mask_pixels[:, :, 0], mask_pixels[:, :, 2]) > 40))
    crop = np.zeros_like(grass_mask); crop[1080:1320, 1100:2350] = True
    grass_road, grass_along, _ = coordinates(grass_stem)
    grass_mask &= crop & grass_road & (grass_along >= 8) & (grass_along <= 30)
    assert grass_mask.sum() >= 1000, 'grass median missing from the held footprint'
    report['grass_samples'] = int(grass_mask.sum())
    for variant, name in (('_beamold', 'Off'), ('', 'On')):
        delta = (grass[variant] - grass['_headlightoff'])[grass_mask]
        report[name]['grass_raised_20_percent'] = float((delta > 20).mean() * 100)
    unlit_patch = float(luma['_headlightoff'][py0:py1, px0:px1].mean())
    body_box = (int(415 * width / 960), int(415 * height / 602),
                int(540 * width / 960), int(485 * height / 602))
    x0, y0, x1, y1 = body_box
    for variant, name in (('_beamold', 'Off'), ('', 'On')):
        body = float(luma[variant][y0:y1, x0:x1].mean())
        report[name].update(unlit_road=unlit_patch, car_body=body, car_unlit_road_ratio=body / unlit_patch,
                            lamp_pool=None)
    noon_rgb, noon_luma = images(noon_folder, noon_stem, ('_beamold', '_beamnew'))
    noon_delta = np.abs(noon_rgb['_beamnew'] - noon_rgb['_beamold'])
    report['noon_mean_abs_rgb_delta'] = float(noon_delta.mean())
    report['noon_max_rgb_delta'] = float(noon_delta.max())
    noon_road = float(noon_luma['_beamold'][py0:py1, px0:px1].mean())
    noon_body = float(noon_luma['_beamold'][y0:y1, x0:x1].mean())
    report['noon_car_unlit_road_ratio'] = noon_body / noon_road
    report['road_samples'] = {k: int(v.sum()) for k, v in masks.items()}
    report['no_beam_40_60m'] = float(luma['_headlightoff'][masks['far']].mean())
    print(json.dumps(report, indent=2), flush=True)
    new, old = report['On'], report['Off']
    if have_step1:
        assert report['step1_beam_8_15m'] < 140 <= new['beam_8_15m'] <= 190, 'near road misses the light ladder'
    assert new['clip_percent'] <= 2 < old['clip_percent'], 'clipped road or ineffective original control'
    assert new['beam_40_60m'] >= 30 > report['no_beam_40_60m'], 'reach regressed'
    assert new['speckle_9x9'] <= .15 < old['speckle_9x9'], 'road speckle or ineffective original control'
    assert new['edge_pixels'] >= 80 > old['edge_pixels'], 'hard pool edge or ineffective original control'
    assert new['grass_raised_20_percent'] >= 80 > old['grass_raised_20_percent'], 'missing grass receivers'
    assert report['noon_mean_abs_rgb_delta'] < .05, 'daylight changed'
    print('night capture PASS: original controls fail clip, speckle, edge and grass; no-beam fails reach')
    return 0


def lamp_pool_capture(folder, stem, xyz):
    """Compare the same road footprint with the pool on, absent, and shifted."""
    import json
    import numpy as np
    import struct
    from PIL import Image

    frame = int(stem.removeprefix('frame_'))
    events = (folder / 'events.log').read_text()
    lamps = re.findall(rf'mw_lamp_pool: frame={frame} shift=0 xyz=([^ ]+)', events)
    pos = np.array(xyz, dtype=float)
    assert any(np.linalg.norm(np.fromstring(lamp, sep=',') - pos) < .02 for lamp in lamps), 'bulb missing from the pass'
    geometry = re.search(rf'^f{frame} t\d+ headlights_view: frame=\d+ geometry=([^\n]+)', events, re.M)
    if not geometry:
        geometry = re.search(rf'headlights_view: frame={frame} geometry=([^\n]+)', events)
    assert geometry, 'missing capture view matrix'
    vp = np.fromstring(geometry[1], sep=',')[12:].reshape(4, 4)
    depths = [(int(p.name.split('_')[2]) - frame, p) for p in folder.glob('ssao_depth_*.aodz')
              if frame <= int(p.name.split('_')[2]) <= frame + 10]
    assert depths, 'missing held depth (include ssaodepth)'
    depth_file = min(depths)[1]
    with depth_file.open('rb') as f:
        magic, w, h, *_ = struct.unpack('<4sIIffff', f.read(28))
    assert magic == b'AOZ2'
    z = np.fromfile(depth_file, dtype='<f4', offset=28).reshape(h, w)
    x, y = np.meshgrid(2 * (np.arange(w) + .5) / w - 1, 1 - 2 * (np.arange(h) + .5) / h)
    with np.errstate(all='ignore'):
        point = np.einsum('...i,ij->...j', np.stack((x, y, z, np.ones_like(z)), axis=2), np.linalg.inv(vp))
        point = point[:, :, :3] / point[:, :, 3:4]
        normal = np.cross(np.gradient(point, axis=1), np.gradient(point, axis=0))
        length = np.linalg.norm(normal, axis=2)
        flat = (length > 1e-8) & (abs(normal[..., 2]) >= .85 * length)
    dz = pos[2] - point[..., 2]
    foot = flat & (z < 1) & (dz >= 1.5) & (dz <= 18)
    foot &= np.sum((point[..., :2] - pos[:2]) ** 2, axis=2) <= 1.5 ** 2
    assert foot.sum() >= 25, 'no visible road patch beneath the bulb'
    rows, cols = np.where(foot)
    values = {'pixels': int(foot.sum()), 'bounds': [int(cols.min()), int(rows.min()), int(cols.max()), int(rows.max())]}
    for suffix, label in (('', 'On'), ('_lamplightoff', 'Off'), ('_lamplightshift', 'Shifted 40 m')):
        with Image.open(folder / (stem + suffix + '.png')) as image:
            px = np.asarray(image.convert('RGB'))
        assert px.shape[:2] == foot.shape
        values[label] = float((px[foot] @ [.2126, .7152, .0722]).mean())
    unlit = max(values['Off'], 1)
    values['gain'] = values['On'] / unlit
    values['shifted_gain'] = values['Shifted 40 m'] / unlit
    print(json.dumps(values, indent=2), flush=True)
    assert 50 <= values['On'] <= 80 and values['gain'] >= 5, 'pool misses the light ladder'
    assert values['Shifted 40 m'] < 50 and values['shifted_gain'] < 5, 'shifted pool still passes at the lamp foot'
    return 0


def held_luma(folder, stem, suffix, box):
    import numpy as np
    from PIL import Image

    with Image.open(folder / (stem + suffix + '.png')) as image:
        assert image.size == (3440, 2160), 'use the full-resolution race capture'
        return np.sum(np.asarray(image.crop(box).convert('RGB'), dtype=np.float32) *
                      [.2126, .7152, .0722], axis=2)


def edge_capture_proof(folder, stem, axis, box):
    """Largest 0.1° step on a held surface with a stable unlit value."""
    import numpy as np

    depth, side, height, alignment, valid = held_coordinates(folder, stem, box)
    surface = valid & (depth > 8) & (depth < 120)
    if axis == 'elevation':
        surface &= alignment < .25
        angle = np.arctan2(height, np.hypot(side, depth))
    else:
        assert axis == 'azimuth'
        surface &= alignment > .83
        angle = np.arctan2(side, depth)
    bins = np.floor(10 * np.rad2deg(angle[surface])).astype(int)
    values = [held_luma(folder, stem, suffix, box)[surface] for suffix in ('_beam3', '', '_headlightoff')]
    levels = {}
    for k in np.unique(bins):
        select = bins == k
        if select.sum() >= 12:
            levels[k] = np.array([np.median(v[select]) for v in values])
    greatest = np.ones(2)
    for k in sorted(levels):
        if k - 1 not in levels:
            continue
        a, b = levels[k], levels[k - 1]
        if abs(a[2] - b[2]) >= 3:
            continue
        peak = np.maximum(a[:2], b[:2])
        lit = (peak >= 24) & (np.maximum(a[:2] - a[2], b[:2] - b[2]) > 8)
        step = peak / np.maximum(1, np.minimum(a[:2], b[:2]))
        greatest = np.maximum(greatest, np.where(lit, step, 1))
    print(f'{axis} step per .1 degree: {greatest[0]:.3f}x -> {greatest[1]:.3f}x')
    assert greatest[1] <= 2.5 < greatest[0], 'angular edge or ineffective control'


def artifact_capture_proof(folder, road_stem, wall_stem, wall_box, wedge_stem, wedge_pairs):
    """Compare mwbeam3 against the revision on the same held race frames.

    Use display luma for the road and the wedges. Use the raw pre-treatment
    wall because the display curve maps already-clipped whites below 250.
    """
    import json
    import numpy as np

    road_box = (895, 900, 2665, 1260)
    depth, side, height, alignment, valid = held_coordinates(folder, road_stem, road_box)
    road = valid & (alignment > .82) & (height > -5) & (height < .9)
    far = road & (abs(side) < 4) & (depth >= 80) & (depth < 100)
    inside = np.s_[4:-4, 4:-4]
    lit = (road & (abs(side) < 7) & (depth >= 6) & (depth < 65))[inside]
    assert far.sum() >= 100 and lit.sum() >= 1000, 'insufficient depth-selected road'
    report = dict(far_pixels=int(far.sum()), lit_road_pixels=int(lit.sum()))
    for label, suffix, raw_suffix in (('mwbeam3', '_beam3', '_beam3raw'), ('revised', '', '_raw')):
        image = held_luma(folder, road_stem, suffix, road_box)
        centers = image[inside]
        candidates = np.where(lit & (centers > 45))
        windows = np.lib.stride_tricks.sliding_window_view(image, (9, 9))[candidates].reshape(-1, 81)
        values = np.partition(windows, (40, 79, 80), axis=1)
        peak = centers[candidates]
        speckles = (peak > values[:, 79] + 2) & (peak >= values[:, 80])
        speckles &= (peak >= values[:, 40] + 16) & (peak >= 1.3 * values[:, 40])
        wall = held_luma(folder, wall_stem, raw_suffix, wall_box)
        wedges = []
        for shaded_box, nearby_box in wedge_pairs:
            shaded = float(held_luma(folder, wedge_stem, suffix, shaded_box).mean())
            nearby = float(held_luma(folder, wedge_stem, suffix, nearby_box).mean())
            assert nearby > 2, 'neighbouring road sample is unlit'
            wedges.append(dict(shaded=shaded, nearby=nearby, relative_delta=abs(shaded / nearby - 1)))
        report[label] = dict(far_road=float(image[far].mean()), speckles=int(speckles.sum()),
                             wall_clip=float((wall >= 250).mean()), wall_texture_std=float(wall.std()),
                             wedges=wedges)
    print(json.dumps(report, indent=2), flush=True)
    old, new = report['mwbeam3'], report['revised']
    assert old['far_road'] < 20 <= new['far_road'], '80–100 m road visibility or ineffective control'
    assert new['speckles'] <= 2 < old['speckles'], 'isolated 9x9 road highlights or ineffective control'
    assert new['wall_clip'] <= .02 < old['wall_clip'] and new['wall_texture_std'] >= 4, 'clipped or flat wall'
    assert all(b['relative_delta'] <= .05 < a['relative_delta'] for a, b in zip(old['wedges'], new['wedges'])), 'near-car wedge'
    print('artifact capture PASS')
    return 0


def beam_perf_capture(folder, reference='beamorig'):
    # Three forced-high 4K holds gave 1/255 maximum RGB delta and
    # 160/255 with the sampled cookie forced to zero.
    import numpy as np
    from PIL import Image

    control = 'cookiezero' if reference == 'cookieorig' else 'headlightoff'

    def rgb(path):
        return np.asarray(Image.open(path).convert('RGB'), dtype=np.int16)

    originals = sorted(folder.glob(f'frame_*_{reference}.png'))
    assert len(originals) >= 3, 'need at least three held night shots'
    for original in originals:
        stem = original.stem.removesuffix(f'_{reference}')
        ref = rgb(original)
        before = rgb(folder / f'{stem}_beamholda.png')
        after = rgb(folder / f'{stem}_beamholdb.png')
        broken_rgb = rgb(folder / f'{stem}_{control}.png')
        delta = np.abs(ref - after)
        repeat = np.abs(before - after)
        broken = np.abs(ref - broken_rgb)
        print(f'{stem} RGB max/mean out of 255: {delta.max()}/{delta.mean():.7f}, '
              f'repeat {repeat.max()}/{repeat.mean():.7f}, {control} {broken.max()}/{broken.mean():.7f}')
        assert repeat.max() <= 2 and repeat.mean() <= .3, f'{stem} held scene drift'
        assert delta.max() <= 2 and delta.mean() <= .3, f'{stem} changed beam appearance'
        assert broken.max() > 2 or broken.mean() > .3, f'{stem} ineffective broken control'
    return 0


def pixel_box(arg):
    coordinates = tuple(map(int, arg.split(',')))
    assert len(coordinates) == 4
    return coordinates


if __name__ == '__main__':
    if len(sys.argv) in (3, 4) and sys.argv[1] == '--beam-perf-capture':
        raise SystemExit(beam_perf_capture(Path(sys.argv[2]), *sys.argv[3:]))
    if len(sys.argv) == 7 and sys.argv[1] == '--night-capture':
        raise SystemExit(night_capture_proof(Path(sys.argv[2]), sys.argv[3], sys.argv[4], Path(sys.argv[5]), sys.argv[6]))
    if len(sys.argv) == 4 and sys.argv[1] == '--capture-proof':
        raise SystemExit(capture_proof(Path(sys.argv[2]), sys.argv[3]))
    if len(sys.argv) == 4 and sys.argv[1] == '--autobeam-capture':
        raise SystemExit(autobeam_capture_proof(Path(sys.argv[2]), sys.argv[3]))
    if len(sys.argv) == 7 and sys.argv[1] == '--lamp-capture':
        raise SystemExit(lamp_pool_capture(Path(sys.argv[2]), sys.argv[3], list(map(float, sys.argv[4:]))))
    if len(sys.argv) == 6 and sys.argv[1] == '--edge-capture':
        raise SystemExit(edge_capture_proof(Path(sys.argv[2]), sys.argv[3], sys.argv[4], pixel_box(sys.argv[5])))
    if len(sys.argv) >= 9 and len(sys.argv) % 2 == 1 and sys.argv[1] == '--artifact-capture':
        pairs = [(pixel_box(a), pixel_box(b)) for a, b in zip(sys.argv[7::2], sys.argv[8::2])]
        raise SystemExit(artifact_capture_proof(Path(sys.argv[2]), sys.argv[3], sys.argv[4],
                                                pixel_box(sys.argv[5]), sys.argv[6], pairs))
    raise SystemExit(main())

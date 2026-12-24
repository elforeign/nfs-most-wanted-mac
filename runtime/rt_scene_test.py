"""Production RT1 capture and real BLAS/TLAS through direct/recorded command paths.

Actual 16x16 GPU grid: both games, direct and recorded, second-frame wrong hit
bits 0/256. Deliberately frozen old instance transform: 16/256 in all four cases.
First frame: 16 hits, 0/256 incorrect bits. One BLAS/two TLAS builds per case.
No game is launched. Off has zero scene allocations/native operations in 1000
calls. The world fixture measures 8/8 casters and 1/0 solid/hole hits.
Omitting the off-screen fence produces 7/8 and 0/0 hits in both paths.
An owning lamp fixture transmits 1.000 for area and point rays. The same
oracle fails at 0.000/0.000 when the fixture IDs are withheld. A wall just
beyond the fixture transmits 0.000 in both cases.
A race-barrier panel over the receiver is withheld from lamp shadows
(beside=0.625); admitting it, as the old scene did, darkens it to 0.125.
Private shader bytes come from the local executable, never the repository.
Autodiscovered by offline_tests.sh; exit 3 without the private fixtures or Metal.
MW stadium concrete in section 942 above road 902: 3/3 opaque draws,
0/3 with the original paired-section exclusion. Admitting all companion
props adds a redwood shadow to 8,487/9,146 road samples on 15.1.1.
Fixture sources rt_world.m, rt_world.h and tools_snapshot/rt_world.py.
Beam ray-map rows: on a 1000 m sag the tap one row above a road receiver leaves
the receiver plane's 2.5 cm lift (a false shadow) from 54.0 m with 384 rows;
the earlier 96 rows gives 25.4 m and fails the 50 m limit.
PT reprojection on a stationary map camera: 0/32400 wrong history pixels
with the clip-space transform and 13601/32400 with the original round trip.
"""
from array import array
from pathlib import Path
import hashlib
import json
import math
import os
import re
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RT = ROOT / 'runtime'


class Unavailable(Exception):
    pass


def run(args, *, env=None, expected=0, allow_skip=False):
    result = subprocess.run(list(map(str, args)), capture_output=True, text=True, env=env)
    if allow_skip and result.returncode == 3:
        raise Unavailable(result.stdout.strip())
    assert result.returncode == expected, (args, result.returncode, result.stdout[-3000:], result.stderr[-3000:])
    return result.stdout


def fnv(data):
    h = 1469598103934665603
    for byte in data:
        h = ((h ^ byte) * 1099511628211) & ((1 << 64) - 1)
    return h


def private_shader():
    image = ROOT / 'recomp/out/carbon/image.json'
    if not image.exists():
        return None
    exe = Path(json.loads(image.read_text())['exe'])
    if not exe.exists():
        return None
    blob = exe.read_bytes()
    adapter = (ROOT / 'recomp/private_runtime/game_rt_scene.h').read_text()
    pinned = int(re.search(r'shader == (0x[0-9a-f]+)ull', adapter)[1], 16)
    offset = 0
    while True:
        offset = blob.find(bytes.fromhex('0003feff'), offset)
        if offset < 0:
            return None
        tokens = blob[offset:offset + 320 * 4]
        if fnv(tokens) == pinned:
            return tokens
        offset += 4


def beam_false_shadow_onset(rows, sag=1000.0, lamp=.65, lift=.025):
    # Lamp .65 m above the road, rows uniform in tangent over +/-15 degrees. A receiver at d metres compares the
    # hit of the next row up against its own plane raised by `lift`; on a sag that hit is L*L/(2*sag) above it.
    step, reach = 2 * math.tan(math.radians(15)) / rows, math.sqrt(2 * sag * lift)
    for tenth in range(50, 3000):
        d = tenth * .1
        if lamp / d <= step or lamp / (lamp / d - step) - d > reach:
            return d
    return 300.0


def integration():
    shadows = (RT / 'rt_shadow.m').read_text()
    rows = int(re.search(r'BEAM_MAP_HEIGHT = (\d+)', shadows).group(1))
    assert beam_false_shadow_onset(rows) >= 50, (rows, beam_false_shadow_onset(rows))
    assert beam_false_shadow_onset(96) < 30   # the earlier map: dark bands on the lit road from 25 m
    assert '#include "rt_shadow.h"' in shadows
    assert '#include "rt_opacity_msl.h"' in (RT / 'rt_shadow_msl.h').read_text()
    assert 'ready = rt_vehicles_prepare_shadows(cmd);' in shadows
    assert 'rt_world_tlas()' in shadows and 'rt_vehicles_tlas()' in shadows
    header = (RT / 'rt_scene.h').read_text()
    assert 'uint64_t frame, view, target, target_generation;' in header
    source = (RT / 'rt_scene.m').read_text()
    render = (RT / 'render.m').read_text()
    present = (RT / 'render_present.m').read_text()
    d3d = (RT / 'd3d9.m').read_text()
    assert 'o->resource_id = ++resource_serial;' in d3d
    assert 'uint64_t resource_id;' in (RT / 'd3d9_internal.h').read_text()
    assert render.count('material_emit(&grass, &water, &aux, rt1, ^') == 4
    assert 'pse->refl.uses_kill?RT_SCENE_ALPHA:0' in render
    emission = render.split('static void material_emit(', 1)[1].split('// One metadata lookup', 1)[0]
    assert emission.count('rt_scene_capture(rt1)') == 1
    assert emission.index('if (ssao_replay)') < emission.index('rt_scene_capture(rt1)') < emission.index('if (glass_emit')
    assert 'if (rt1 && !q_active && !lamp_replay)' in emission
    boundary = present.index('rt_scene_flush(cmd)')
    assert present.rfind('end_pass();', 0, boundary) > present.rfind('msaa_resolve(&bb_rt)', 0, boundary)
    assert boundary < present.index('probe_present(cmd, backbuffer_tex)')
    assert 'rt_scene_forget(o->resource_id)' in render and 'rt_scene_reset()' in render
    assert 'temporal_' not in source and 'temporal_' not in (ROOT / 'recomp/private_runtime/game_rt_scene.h').read_text()
    manifest = json.loads((RT / 'runtime_sources.json').read_text())
    assert manifest['sources']['rt_scene.m']['targets'] == ['mw-private', 'mw-public', 'private']
    assert 'rt_scene.m' in manifest['targets']['private']['units']
    assert 'rt_vehicles.m' in manifest['targets']['private']['units']
    assert '#include "rt_vehicles.h"' in present
    assert '    rt_scene.m \\' in (RT / 'build.sh').read_text()
    private = ROOT / 'recomp/private_runtime'
    feature = json.loads((private / 'features/rt_scene.json').read_text())
    assert feature['bindings']['game_rt_scene.h']['sha256'] == hashlib.sha256((private / 'game_rt_scene.h').read_bytes()).hexdigest()
    assert 'NFS_RT1\tdiag\toff\truntime/rt_scene.m\truntime/docs/rt_scene.md\tno' in (RT / 'switches.tsv').read_text()
    shader_dir = ROOT / 'host/shaders/testdata'
    depth_alpha = '7ef1a44ce3b6d98d678abb0a78555daec6d4b29a291167238b908a624cb5409b'
    for effect in ('treedepth', 'worlddepth'):
        ps = shader_dir / effect / 't0_depth_technique_alpha_p0_ps_2_0.bin'
        assert hashlib.sha256(ps.read_bytes()).hexdigest() == depth_alpha
    bone_vs = shader_dir / 'worldbone' / 't0_world_p0_vs_1_1.bin'
    assert fnv(bone_vs.read_bytes()) == 0x112427A3B5E74D1E
    print('PASS integration: four base paths, shared registration, private camera binding, default Off', flush=True)


def check_world(compiler, out, env, base):
    """Compare the production Metal scene with the authored scenery."""
    if base == 'L2RA':
        game = Path(os.environ.get('NFS_GAME', ROOT.parent / 'Need For Speed Most Wanted Black Edition'))
    else:
        image = json.loads((ROOT / 'recomp/out/carbon/image.json').read_text())
        game = Path(image['exe']).parent
    tracks = game / 'TRACKS'
    index, stream = tracks / f'{base}.BUN', tracks / f'STREAM{base}.BUN'
    if not (index.is_file() and stream.is_file()):
        return f'{base} catalog fixture absent'
    sys.path.insert(0, str(ROOT / 'tools_snapshot'))
    import rt_world

    out = out / base
    out.mkdir()
    driver = out / 'world.m'
    driver.write_text(r'''
#define main rt_scene_fixture_main
#include "rt_scene_test.m"
#undef main
int main(int argc, char **argv) { @autoreleasepool {
    if (argc < 5) return 2;
    mtl = MTLCreateSystemDefaultDevice();
    if (!rt_scene_supported(mtl)) return 3;
    NSMutableArray *paths = [NSMutableArray new];
    for (int i = 3; i < argc; ++i) [paths addObject:@(argv[i])];
    RTWCatalog *c = rtw_read(@(argv[2]),paths,nil);
    rtw_build_catalog(c,mtl,(RTWOmission){0});
    if (c->error || c->missing || c->unresolved.length) {
        fprintf(stderr,"%s scene: %s missing=%lu\n",argv[2],c->error.UTF8String ?: "-",
                (unsigned long)c->missing);
        return 1;
    }
    RTWGeneration *g = rtw_generation(c,c->overrides ?: [NSData data],1);
    if (!g->tlas || g->error) return 1;
    rtw_worker = dispatch_queue_create("world census",DISPATCH_QUEUE_SERIAL);
    rtw_dump(g,@(argv[1]));
    dispatch_sync(rtw_worker, ^{});
    printf("%s Metal instances=%lu blas=%lu tlas=%lu\n",argv[2],(unsigned long)g->instances,
           (unsigned long)c->blas_bytes,(unsigned long)g->tlas.size);
    return 0;
}}
''')
    binary = out / 'world'
    run([*compiler, '-DNFS_GAME=1' if base == 'L2RA' else '-DNFS_GAME=2', driver, '-o', binary])
    global_root = game / 'GLOBAL'
    packs = [p for p in rt_world.globals_in(global_root, None) if p]
    row = run([binary, out, base, index, stream, *packs], env=env, allow_skip=True).strip()
    census = out / 'rt-world-1.cas'
    expected, unresolved, _, _, _ = rt_world.inventory(
        tracks, base, global_root, None, census.with_suffix('.flags').read_bytes())
    total, covered, missing, excess = rt_world.compare(expected, census.read_bytes())
    if base == 'L2RA':
        # Stadium freeway bend. The road and the concrete above it are split
        # across paired sections. Check both even if the inventory regresses.
        for key in ((902, 211, 3), (942, 20, 3), (942, 24, 4), (942, 24, 5)):
            assert expected[key][0] == 1 and key not in missing, key
        assert (646, 5, 0) not in expected and (646, 5, 0) not in excess
    assert expected and not unresolved and total == covered and not missing and not excess, (
        total, covered, unresolved, missing[:8], excess[:8])
    return f'{row} coverage={sum(covered.values())}/{sum(total.values())}'


def check_path_hit_reader(out):
    width, height = 1920, 1080
    header = struct.pack('<4I', 0x33305450, width, height, 1)
    primary = array('I', [0]) * (2 * width * height)
    for y in range(630, 701):
        for x in range(870, 1051):
            primary[2 * (y * width + x)] = 1
    placed, omitted = out / 'placed.bin', out / 'omitted.bin'
    omitted.write_bytes(header + primary.tobytes() + struct.pack('<2I', 1, 0x5678))
    for x in range(900, 1021):
        primary[2 * (706 * width + x) + 1] = 1
    placed.write_bytes(header + primary.tobytes() + struct.pack('<2I', 1, 0x1234))
    check = [sys.executable, '-I', RT / 'rt_path_hits.py', placed]
    assert 'PASS placed 20/20 omitted 0/20' in run([*check, omitted])
    assert 'FAIL placed 20/20 omitted 20/20' in run([*check, placed], expected=1)
    print('PASS PT-3 hit file reader: 20/20 placed, 0/20 omitted, copied control rejected', flush=True)


def check_path_still_reader(out):
    from PIL import Image, ImageDraw

    still = out / 'rosewood.png'
    check = [sys.executable, '-I', ROOT / 'runtime/rt_path_stills.py']
    noon = Image.new('RGB', (3840, 2160), (50, 50, 50))
    noon.save(still)
    assert 'PASS Rosewood noon' in run([*check, 'noon', still])
    for x, y in ((600, 1340), (800, 1305), (1000, 1264), (1200, 1213), (1400, 1152)):
        ImageDraw.Draw(noon).rectangle((x - 15, y - 4, x + 15, y + 4), fill=(240, 240, 240))
    noon.save(still)
    assert 'FAIL Rosewood noon' in run([*check, 'noon', still], expected=1)

    lamp = Image.new('RGB', (3840, 2160), (249, 250, 251))
    lamp.save(still)
    assert 'PASS Rosewood lamp' in run([*check, 'lamp', still])
    ImageDraw.Draw(lamp).rectangle((2500, 1540, 2750, 1780), fill=(250, 251, 252))
    lamp.save(still)
    assert 'FAIL Rosewood lamp' in run([*check, 'lamp', still], expected=1)
    print('PASS PT-4 still reader rejects a bright median and clipped pavement', flush=True)


def check_path_reprojection(out):
    source = (RT / 'rt_path.m').read_text()
    helper = re.search(r'^static simd_float4x4 path_reprojection\(.*?^}', source, re.M | re.S)[0]
    shader = re.search(r'^" (float4 old=.*?;)\\n"$', source, re.M)[1]
    original = 'float4 old=k.previous*h;'
    assert hashlib.sha256(original.encode()).hexdigest() == (
        'b7192b3a943d9dae2519418c750a390ffc7bdb699db58aeef9dfd3fe46abb8ed')
    assert 'f.frame.clip_to_previous = path_reprojection(projection,f.reset ? projection : last_projection);' in source
    fixture = out / 'path-reprojection.cc'
    fixture.write_text(r'''
#include <cmath>
#include <cstdio>
#include <cstring>
#include <simd/simd.h>
using simd::float4;
using simd::float4x4;

''' + helper + r'''

int main(int argc, char **) {
    const simd_float3 eye = {260,4520,234};
    const simd_float3 look = simd_normalize(simd_float3{.9f,.3f,-.15f});
    const simd_float3 right = simd_normalize(simd_cross(simd_float3{0,0,1},look));
    const simd_float3 up = simd_cross(look,right);
    const simd_float4x4 view = {{{
        right.x,up.x,look.x,0
    },{
        right.y,up.y,look.y,0
    },{
        right.z,up.z,look.z,0
    },{
        -simd_dot(right,eye),-simd_dot(up,eye),-simd_dot(look,eye),1
    }}};
    const float z_scale = 10000.f/9999.5f;
    const simd_float4x4 projection = {{{1.13f,0,0,0},{0,2,0,0},{0,0,z_scale,1},{0,0,-.5f*z_scale,0}}};
    const simd_float4x4 vp = simd_mul(projection,view);
    const struct {
        float4x4 previous, inverse, clip_to_previous;
    } k = {float4x4(vp),float4x4(simd_inverse(vp)),float4x4(path_reprojection(vp,vp))};
    simd_float4x4 shift = matrix_identity_float4x4;
    shift.columns[3].x = .02f;
    const float4 moved = float4x4(path_reprojection(vp,simd_mul(shift,vp)))*float4{0,0,.98f,1};
    if (fabsf(moved.x/moved.w-.02f)*960.f>.05f) return 2;
    unsigned misplaced = 0;
    for (unsigned y=0;y<1080;y+=8) for (unsigned x=0;x<1920;x+=8) {
        const float4 clip_position = {2.f*(x+.5f)/1920-1.f,1.f-2.f*(y+.5f)/1080,.98f,1.f};
        float4 projected;
        if (argc>1) {
            const float4 h = k.inverse*clip_position;
            ''' + original + r'''
            projected = old;
        } else {
            ''' + shader + r'''
            projected = old;
        }
        const float dx = (projected.x/projected.w-clip_position.x)*960.f;
        const float dy = (projected.y/projected.w-clip_position.y)*540.f;
        misplaced += fabsf(dx)>=.5f || fabsf(dy)>=.5f;
    }
    printf("%u/32400 stationary history lookups address the wrong pixel\n",misplaced);
    return misplaced != 0;
}
''')
    binary = out / 'path-reprojection'
    run(['clang++', '-O2', '-std=c++17', fixture, '-o', binary])
    fixed = run([binary]).strip()
    broken = run([binary, 'original'], expected=1).strip()
    print(f'PASS PT history reprojection: {fixed}. Original: {broken}.', flush=True)


def main():
    private = ROOT / 'recomp/private_runtime'
    if not (private / 'game_rt_scene.h').exists() or not (private / 'features/rt_scene.json').exists():
        print('SKIP: private rigid adapter absent', flush=True)
        return 3
    integration()
    proof = []
    with tempfile.TemporaryDirectory(prefix='rt-scene-') as temp:
        out = Path(temp)
        check_path_reprojection(out)
        check_path_hit_reader(out)
        check_path_still_reader(out)
        env = dict(os.environ, NFS_RT1='0', NFS_RT_VEHICLES='0')
        compiler = ['clang', '-O1', '-fobjc-arc', '-I', RT, '-I', ROOT / 'recomp',
                    '-I', ROOT / 'recomp/private_runtime', '-framework', 'Foundation', '-framework', 'Metal',
                    '-framework', 'QuartzCore']
        cache = os.environ.get('NFS_METAL_CACHE')
        if cache:
            compiler += ['-fmodules-cache-path=' + cache]

        def build(name, game, mutation=False):
            binary = out / name
            flags = [f'-DNFS_GAME={game}']
            if mutation:
                text = (RT / 'rt_scene.m').read_text()
                original = 'memcpy(p->world,world,sizeof world);'
                assert text.count(original) == 1
                text = text.replace(original, 'static float frozen[16]; static int captured; '
                                    'if (!captured) { memcpy(frozen,world,sizeof frozen); captured=1; } '
                                    'memcpy(p->world,frozen,sizeof frozen);')
                mutant = out / 'frozen.m'
                mutant.write_text(text)
                flags += [f'-DRT_SCENE_SOURCE="{mutant}"']
            run([*compiler, *flags, RT / 'rt_scene_test.m', '-o', binary])
            return binary

        for game in (1, 2):
            good = build(f'off-{game}', game)
            report = run([good, 'off'], env=env).strip()
            proof.append(f'game={game} ' + report)
            print(proof[-1], flush=True)
        mw = RT.parent / 'host/shaders/testdata/world/t0_world_p0_vs_1_1.bin'
        private = private_shader()
        if not mw.exists() or private is None:
            print('SKIP: local rigid shader corpus absent', flush=True)
            return 3
        private_path = out / 'private-vs.bin'
        private_path.write_bytes(private)
        assert fnv(mw.read_bytes()) == 0x090160E8E9A32D2C
        gpu = not os.environ.get('CODEX_SANDBOX') or os.environ.get('NFS_GPU_SANDBOX') == '1'
        if not gpu:
            print('SKIP: GPU proof requires the offline GPU runner', flush=True)
            return 3
        env['NFS_RT1'] = '1'
        env['MTL_DEBUG_LAYER'] = '1'
        for game, shader in ((1, mw), (2, private_path)):
            good = build(f'good-{game}', game)
            frozen = build(f'frozen-{game}', game, mutation=True)
            paths = []
            for recorded in (0, 1):
                output = out / f'hits-{game}-{recorded}.bin'
                result = run([good, shader, recorded, output], env=env, allow_skip=True)
                assert 'second_wrong=0/256' in result and 'first_wrong=0/256 first_hits=16' in result, result
                print(result.strip(), flush=True)
                proof.append(result.strip())
                paths.append(output.read_bytes())
                result = run([frozen, shader, recorded, output], env=env, expected=1)
                assert 'second_wrong=16/256' in result and 'first_wrong=0/256 first_hits=16' in result, result
                print('FROZEN ' + result.strip(), flush=True)
                proof.append('FROZEN ' + result.strip())
            assert paths[0] == paths[1], 'direct/recorded hit bits differ'
            for recorded in (0, 1):
                shared_bytes = None
                if game == 1:
                    for control, values in enumerate((
                        'under=0.125 beside=0.625 leak=0.000',
                        'under=0.625 beside=0.625 leak=0.000',
                        'under=0.125 beside=0.625 leak=0.500',
                        'under=0.125 beside=0.125 leak=0.000',
                        'OWN FIXTURE transmission area=0.000 point=0.000 wall=0.000',
                        'under=0.125 beside=0.125 leak=0.000',
                    )):
                        local = run([good, 'local-shadows', recorded, control], env=env,
                                    allow_skip=True, expected=int(control != 0)).strip()
                        assert values in local, local
                        if control == 0:
                            assert 'OWN FIXTURE transmission area=1.000 point=1.000 wall=0.000' in local, local
                        print(local, flush=True)
                        proof.append(local)
                for omitted in (0, 1):
                    row = run([good, 'world', recorded, omitted], env=env, allow_skip=True).strip()
                    assert f'casters={8-omitted}/8 fence_solid={1-omitted} fence_hole=0 glass=1' in row
                    proof.append(row)
                    print(row, flush=True)
                    dynamic = run([good, 'dynamic', recorded, omitted], env=env, allow_skip=True).strip()
                    assert f'casters={8-omitted}/8 hits={32-4*omitted},{32-4*omitted},28 refit=1 rebuild=1 wrong=0' in dynamic
                    proof.append(dynamic)
                    print(dynamic, flush=True)
                    if not omitted:
                        shared_bytes = int(re.search(r'bytes=(\d+)', dynamic)[1])
                    opacity = run([good, 'dynamic-opacity', recorded, omitted], env=env, allow_skip=True).strip()
                    assert f'replacement={1-omitted} solid=1 hole={omitted}' in opacity
                    proof.append(opacity)
                    print(opacity, flush=True)
                unshared = run([good, 'dynamic', recorded, 2], env=env, allow_skip=True).strip()
                assert 'casters=8/8 hits=32,32,28 refit=1 rebuild=1 wrong=0 blas=8' in unshared
                assert int(re.search(r'bytes=(\d+)', unshared)[1]) == 8*shared_bytes
                proof.append('NO SHARING ' + unshared)
                print(proof[-1], flush=True)
                deformation = [(3, 0, 1), (4, 16, 0)]
                if game == 2:
                    deformation += [(5, 0, 1), (6, 16, 0), (7, 0, 1)]
                for mode, wrong, updates in deformation:
                    skin = run([good, 'dynamic', recorded, mode], env=env, allow_skip=True).strip()
                    assert f'refit=1 rebuild=1 wrong={wrong} blas=2' in skin and f'skin=1,{updates}' in skin
                    proof.append(('MORPH ' if mode >= 5 else 'SKIN ') + skin)
                    print(proof[-1], flush=True)
        for base in ('L2RA', 'L5RB'):
            row = check_world(compiler, out, env, base)
            proof.append(row)
            print(row, flush=True)
        print('PASS RT1: both adapters, 0/256 wrong; frozen controls 16/256; direct/recorded readbacks identical', flush=True)
        artifact = ROOT / '.metal-cache/rt-scene-proof.txt'
        artifact.parent.mkdir(exist_ok=True)
        artifact.write_text('\n'.join(proof) + '\n')
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except Unavailable as error:
        print(str(error), flush=True)
        raise SystemExit(3)

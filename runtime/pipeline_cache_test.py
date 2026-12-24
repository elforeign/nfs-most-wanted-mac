#!/usr/bin/env python3
"""Execute the production descriptor cache on Metal; automatically in offline_tests.

Unset/1: listed frame builds 0; explicit 0 or skipped prewarm: 2 (exit 1).
G-buffer preserve/invalidate/surface frame builds: 0 prewarmed, 3 skipped or Off.
Catalogue states at device return and simulation start: 0/5 normally, 5/5 with
the startup wait restored (exit 1), 0/0 with the simulation wait removed (exit 1).
Simulation starts with builds still pending: 0 normally, 1 with the wait after
simulation startup or with the wait removed (exit 1).
Old unset-Off parser: 2 listed builds and a failed enabled check (exit 1).
Race/free-roam baseline diagnostic control: listed builds 80/86 (exit 1).
Two held GPU renders compare 1024/1024 bytes for replay versus direct creation.
Every scene recipe round-trips at 1x/2x/4x/8x AA: 980 cases, zero differences.
Live AA scene state after 2x startup: zero builds at each supported count.
Restricting prewarm to the startup count makes both 1x and 4x build on demand.
Embedded identity: library/function/MRT/write-mask 4/4; omitted secondary
attachments fail 2 checks (exit 1). Source counter: frame=1, background/off=0.
Presentation scope: one counted build; ignoring it counts zero (exit 1).
Additional race states: 51/51, removing an opening pass gives 50/51 (exit 1).
Suspended race queues hold world loading 0 times, 1 when joined (exit 1).
Catalogue: 245/245; removing one new recipe: 244/245 (exit 1).
4x rain race with the camera cycle: 24 late side-buffer builds before (4 after 30 s),
0 with its 24 recipes listed; the old table 0/24, removing one 23/24 (exit 1).
Noon dry race + 15h free-roam pursuit: 2 + 18 builds on the frame path before,
0 with its 19 recipes listed; the old table 0/19, removing one 18/19 (exit 1).
Frame join: normal 0, deliberately joined 1. In-flight demand never waits;
128 concurrent lookups / 256 shader publications share one cache mutex;
overwriting the first publication fails one overlap assertion (exit 1).
Night race receiver keys missing at 2x: 8/8 sampled before, 0/8 after.
Shadow levels 3-6 only: 5/5 sampled programs admitted before, 0/5 after. Base car stays admitted.
AUX resource preload: 3/3 effect groups; omitting worldreflect: 2/3 (exit 1).
Material startup: 9/9 compositions ready; omitted headlight composition: 0/9
(9 failures); omitted shelter: 3/9 (6 failures); old cache admission: 9 failures.
Two new free-roam routes (12h dry heat 3, 0h rain heat 1) on the old tables: 12 and 13 builds,
11 identical ones in the busted sequence: arrest table old 0/11, branch 11/11, one removed 10/11 (exit 1).
The other 3 are side-buffer shells of listed base rows: old prewarm 0/3, derived 3/3, without the
recipes[] derivation 2/3 (exit 1).
2x race car contact with and without G-buffer preserve: 0 frame builds after
prewarm, 2 with the ray-contact job omitted (exit 1).
A 0h route on the branch then built 4 night grass shells (lamp-receiver layers 7-10 of a listed
pair): old prewarm 0/4, derived 4/4, without the night grass derivation 0/4 (exit 1).
2x cutout startup: 1 matching A2C recipe, 0 with the settings prewarm omitted (exit 1).
AA Off, default settings and a blended draw each produce 0 A2C recipes.
The 2x chrome cutout also needs both changes in the same descriptor, 1 versus 0.
HDR grass startup covers the captured 1x side-buffer descriptor on the branch (1/1).
Main and the omitted float-scene prewarm control cover 0/1 (exit 1). SDR adds no float copy.
--race-diag DIR rejects any gameplay build, including unlisted descriptors.
Original fixed-night races: 31 builds / 7 after 30 seconds each, exit 1.
Final matched repeats: 0 gameplay / 0 race-late builds each, exit 0;
>50 ms frames with a build before 11/10, after 0/0.
Carbon catalogue: 188 rows, including 9 circuit, 21 opening, 8 arrest and 3 Palmont descriptors.
The captured Palmont descriptors match 0/3 before prewarm (exit 1) and 3/3 after.
The pre-arrest catalogue has 0/8 arrest descriptors; removing one gives 7/8 (both fail).
Removing a circuit, race state or opening row gives 187 total and fails the catalogue check.
At 4K/120 the saved noon traces had 7 and 9 race builds and midnight had 6 and 7
(exit 1). Fresh runs with the recipes have 0 at both hours (exit 0).
Omitting the nine recipes on the same binary restores 6 noon builds (exit 1).
--opening-diag DIR isolates the Carbon load-to-race interval.
Original midnight opening: 21 synchronous builds, 233.855 ms total (exit 1).
--diag DIR checks Carbon race builds, Most Wanted gameplay builds from the
first world frame, and Most Wanted listed frame-path builds. It also reports
the first Most Wanted world Present and its synchronous build passes.
"""
from pathlib import Path
from decimal import Decimal
from bisect import bisect_right
from collections import Counter
import hashlib
import re
import struct
import subprocess
import sys
import tempfile

import sys as _source_sys
_source_sys.path.insert(0, str(Path(__file__).resolve().parent))
from save_file_fixture import mw_source

ROOT = Path(__file__).resolve().parent
CARBON_CATALOGUE = ROOT.parent / 'recomp/private_runtime/game_pipeline_recipes.h'


def recipe_rows(source, name):
    table = source.split(f'static const PipelineRecipe {name}[] = {{', 1)[1].split('\n};', 1)[0]
    return [re.sub(r'\s+', '', line.split('//')[0]) for line in table.splitlines() if '.vertex=' in line]


def rain_cover_variant_enum():
    # The standalone fixtures use a small Cpu stub, so import only the shader tags.
    header = (ROOT / 'rain_cover.h').read_text()
    return re.search(r'^enum \{ MAT_VARIANT_RAIN_COVER .*?;', header, re.M)[0]


# Descriptor-only reference: the original catalogue plus the recorded AA-off
# race/pursuit and fresh-profile free-roam descriptors. Pin only this fragment.
def race_state_check(source):
    rows = recipe_rows(source, 'race_state_recipes')
    digest = hashlib.sha256('\n'.join(sorted(rows)).encode()).hexdigest()
    failures = int(len(rows) != 51 or digest != 'aae9a5a67ae97ff25e91f830efd5d693f3657715c49048504e173fc7cc925735')
    print(f'pipeline race states: recipes={len(rows)}/51 failures={failures}')
    return failures


def catalogue_check(source):
    rows = recipe_rows(source, 'recipes')
    digest = hashlib.sha256('\n'.join(sorted(rows)).encode()).hexdigest()
    failures = int(len(rows) != 246 or digest != '91203108758fe683a7dae1588410ceff3aefca25ff23222b7b8c5910db75017f')
    print(f'pipeline catalogue: recipes={len(rows)}/246 failures={failures}')
    return failures


# Fresh-profile race with the tree cut on. Each capture has a standard or
# headlight-receiver vertex shader and uses the scene sample count.
TREE_CATALOGUES = {
    'tree_gbuffer_recipes': '260e1a7a22b707954c9a086b08162d9a642b69d85f27f2b26ab20b1313e26c8d',
    'tree_beam_gbuffer_recipes': '6ad22b51a4f10bd062fd5028a29ba7c349e69f6b462d66fac38d30881012c974',
}


def tree_catalogue_check(source):
    failures = 0
    for name, expected in TREE_CATALOGUES.items():
        rows = recipe_rows(source, name) if f'static const PipelineRecipe {name}[] = {{' in source else []
        digest = hashlib.sha256('\n'.join(sorted(rows)).encode()).hexdigest()
        failed = int(len(rows) != 3 or digest != expected)
        print(f'pipeline {name}: recipes={len(rows)}/3 failures={failed}')
        failures += failed
    return failures


def carbon_catalogue_check(source, remove_one=None):
    tables = dict(re.findall(r'static const PipelineRecipe (\w+)\[\] = \{\n(.*?)\n\};', source, re.S))
    tables['recipes'], _, tables['arrest'] = tables['recipes'].partition('    // Arrest cutscene and return to the front end.\n')
    tables['recipes'], _, tables['palmont'] = tables['recipes'].partition(
        '    // First Palmont world entry and additive draws on the combined crossing.\n')
    rows = {name: [row.strip() for row in table.splitlines() if '.vertex=' in row]
            for name, table in tables.items()}
    if remove_one:
        rows[remove_one].pop(0)
    total = sum(map(len, rows.values()))
    expected = {
        'race_state_recipes': (11, '9fca9db5f6c6a9f8a313ed79077a8bf7732a5359979d41223c20c08f1c1d94cb'),
        'street_circuit_recipes': (9, '7e92f960b73f951d8ddec2c9e1e6bbc515d7470ccda27276fbded05f694c4f6d'),
        'race_opening_recipes': (21, 'cdde6ac0d2403bfd6084ae00bbdef3648c98eb18e1b444c4d2bf652417b54d86'),
        'palmont': (3, '3a906096cf01bf0a9127ff694d7f81d1e5c5a977dc9256d20877b0f992fd8f46'),
        'arrest': (8, 'c90e48d582c37692413edf2eba96cfb2594432446f83ba045b3ee0bc3ebf22a7'),
    }
    failures = int(total != 188)
    for name, (count, digest) in expected.items():
        captured = rows.get(name, [])
        failures += int(len(captured) != count or hashlib.sha256('\n'.join(sorted(captured)).encode()).hexdigest() != digest)
    circuit = len(rows.get('street_circuit_recipes', []))
    opening = len(rows.get('race_opening_recipes', []))
    arrest = len(rows['arrest'])
    palmont = len(rows['palmont'])
    print(f'Carbon pipeline catalogue: recipes={total}/188 circuit={circuit}/9 opening={opening}/21 '
          f'arrest={arrest}/8 palmont={palmont}/3 failures={failures}')
    return failures


GATE_RACE_MARK = '    // Rain race with the chase/hood/bumper camera cycle'
SWEEP_MARK = '    // Dusk race with AI traffic and a pursuit'
PURSUIT_MARK = '    // Pursuit particle draw met 49 s'
ROAM_MARK = '    // Noon race and a free-roam pursuit'


# The 24 side-buffer descriptors a 4x rain race with the camera cycle built on the
# frame path (diag pipeline_recipe rows, samples set to 0). Pin only this fragment.
def gate_race_check(source):
    table = source.split('static const PipelineRecipe gbuffer_recipes[] = {', 1)[1].split('\n};', 1)[0]
    section = table.split(GATE_RACE_MARK, 1)[1].split(SWEEP_MARK, 1)[0] if GATE_RACE_MARK in table else ''
    rows = [re.sub(r'\s+', '', line.split('//')[0]) for line in section.splitlines() if '.vertex=' in line]
    digest = hashlib.sha256('\n'.join(sorted(rows)).encode()).hexdigest()
    failures = int(len(rows) != 24 or digest != 'c59be7da596ae1aa7cfdf1d5b6f648185d93b816847fce95bafaecb2ed2209d7')
    print(f'pipeline gate race: recipes={len(rows)}/24 failures={failures}')
    return failures


# The 10 descriptors a dusk race with AI traffic and cops (9 side-buffer shells) and a
# night pursuit (1 particle draw) built on the frame path, from diag pipeline_recipe rows
# (side-buffer samples set to 0). Pin only these rows.
def sweep_check(source):
    table = source.split('static const PipelineRecipe gbuffer_recipes[] = {', 1)[1].split('\n};', 1)[0]
    catalogue = source.split('static const PipelineRecipe recipes[] = {', 1)[1].split('\n};', 1)[0]
    section = (table.split(SWEEP_MARK, 1)[1].split(ROAM_MARK, 1)[0] if SWEEP_MARK in table else '') + (catalogue.split(PURSUIT_MARK, 1)[1] if PURSUIT_MARK in catalogue else '')
    rows = [re.sub(r'\s+', '', line.split('//')[0]) for line in section.splitlines() if '.vertex=' in line]
    digest = hashlib.sha256('\n'.join(sorted(rows)).encode()).hexdigest()
    failures = int(len(rows) != 10 or digest != '23348f94499ea403fca4ffe468520c11be2e46bb416be7972ed6f3a310acf88a')
    print(f'pipeline sweep: recipes={len(rows)}/10 failures={failures}')
    return failures


# The 19 side-buffer descriptors a noon dry race with traffic and cops (2) and a 15h
# free-roam pursuit (19, the noon pair included) built on the frame path, from diag
# pipeline_recipe rows with samples set to 0. Pin only these rows.
def roam_check(source):
    table = source.split('static const PipelineRecipe gbuffer_recipes[] = {', 1)[1].split('\n};', 1)[0]
    section = table.split(ROAM_MARK, 1)[1] if ROAM_MARK in table else ''
    rows = [re.sub(r'\s+', '', line.split('//')[0]) for line in section.splitlines() if '.vertex=' in line]
    digest = hashlib.sha256('\n'.join(sorted(rows)).encode()).hexdigest()
    failures = int(len(rows) != 19 or digest != '00361085fc99227cca2042edc61b3100d22aa7d9a6cd543257289ba2a9ff88b6')
    print(f'pipeline roam: recipes={len(rows)}/19 failures={failures}')
    return failures


# The busted sequence (arrest scene and the screens after it) built the same 11
# descriptors on two routes, two arrest scenes, at noon and midnight. Pin the table.
def arrest_check(source):
    table = source.split('static const PipelineRecipe arrest_recipes[] = {', 1)[1].split('\n};', 1)[0] \
        if 'static const PipelineRecipe arrest_recipes[] = {' in source else ''
    rows = [re.sub(r'\s+', '', line.split('//')[0]) for line in table.splitlines() if '.vertex=' in line]
    digest = hashlib.sha256('\n'.join(sorted(rows)).encode()).hexdigest()
    failures = int(len(rows) != 11 or digest != 'b50916825a56e883abea850ef22276914bec16c01956ec9b5c2b57d85b00212e')
    print(f'pipeline arrest: recipes={len(rows)}/11 failures={failures}')
    return failures


# Side-buffer shells the same routes built whose base rows (gbuffer 0) are listed:
# pipeline_recipe rows, samples set to 0. Each must be listed or derived at prewarm
# (prewarm_scene_shells over the table that lists its base: mode 1 always).
SCENE_SHELLS = [
    '{.vertex=0xBC2295905401BE88ull,.fragment=0x3033D0B045376945ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1},',
    '{.vertex=0xAA953CF3B71B069Dull,.fragment=0x4525B2DC2D99A229ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1},',
    '{.vertex=0x41E66DFC0868C483ull,.fragment=0xDC76E3E47EE7600Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=1},',
]


def scene_shell_check(source):
    prewarm = source.split('void pipeline_prewarm(', 1)[1].split('\n}', 1)[0]
    def rows(name):
        if f'static const PipelineRecipe {name}[] = {{' not in source:
            return set()
        table = source.split(f'static const PipelineRecipe {name}[] = {{', 1)[1].split('\n};', 1)[0]
        return {re.sub(r'\s+', '', line.split('//')[0]) for line in table.splitlines() if '.vertex=' in line}
    listed = rows('gbuffer_recipes')
    covered = 0
    for shell in SCENE_SHELLS:
        base = re.sub(r'\},\.gbuffer=\d+\},$', '}},', shell)
        derived = any(base in rows(name) and f'prewarm_scene_shells(queues, scheduled, {name},' in
                      prewarm.replace('queues,scheduled,', 'queues, scheduled, ') for name in ('recipes', 'beam_recipes'))
        covered += shell in listed or derived
    failures = len(SCENE_SHELLS) - covered
    print(f'pipeline scene shells: prewarmed={covered}/{len(SCENE_SHELLS)} failures={failures}')
    return failures


# Night grass side-buffer shells a 0h free-roam route built with the grass
# pair table listed (vertex/fragment keys). Decoded: lamp-receiver variants 7-10 of
# a listed 60-byte pair (history_hash of the variant word over the pair's keys).
GRASS_NIGHT_SHELLS = [
    ('A8675322356567FD', '460D8E8FCB32D0DB'),
    ('83B3B5C90D7C9A2', '25CC26EB7F7C24C4'),
    ('68475B543AA7D363', '85D846E3294C2E85'),
    ('C845E34BE46C5080', '65C17EFC2BE79DE6'),
]


def grass_shell_check(source):
    def fnv(word, key):
        for byte in struct.pack('<I', word):
            key = ((key ^ byte) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
        return key
    table = source.split('} grass_beam_pairs[] = {', 1)[1].split('\n};', 1)[0]
    pairs = [(int(v, 16), int(f, 16), int(first)) for v, f, first in
             re.findall(r'\{0x([0-9A-F]+)ull, 0x([0-9A-F]+)ull, (\d+),', table)]
    prewarm = source.split('void pipeline_prewarm(', 1)[1].split('\n}', 1)[0]
    called = 'prewarm_grass_shells(queues, scheduled, HL_RECEIVER);' in prewarm
    layers = {(fnv(0x10000 | (first + j), v), fnv(0x10000 | (first + j), f))
              for v, f, first in pairs for j in range(5)} if called else set()
    covered = sum((int(v, 16), int(f, 16)) in layers for v, f in GRASS_NIGHT_SHELLS)
    failures = len(GRASS_NIGHT_SHELLS) - covered
    print(f'pipeline grass shells: prewarmed={covered}/{len(GRASS_NIGHT_SHELLS)} failures={failures}')
    return failures


def gameplay_builds(events):
    transitions = [(int(frame), int(flow)) for frame, flow in
                   re.findall(r'^f(\d+) t\d+ gameflow state \d+ -> (\d+)$', events, re.M)]
    if not any(flow == 6 for _, flow in transitions):
        return None
    frames, flows = zip(*transitions)
    # Builds at frame N feed Present N+1, including the first world frame.
    return sum((index := bisect_right(frames, int(frame) + 1)) > 0 and flows[index - 1] == 6
               for frame in re.findall(r'^f(\d+) t\d+ pipeline_build: pass=', events, re.M))


def gameplay_diagnostic_check():
    transition = 'f10 t1 gameflow state 5 -> 6\nf30 t1 gameflow state 6 -> 3\n'
    outside = 'f8 t1 pipeline_build: pass=draw\nf29 t1 pipeline_build: pass=draw\n'
    first = 'f9 t1 pipeline_build: pass=draw\n'
    assert gameplay_builds(transition + outside) == 0
    assert gameplay_builds(transition + outside + first) == 1
    assert gameplay_builds(outside) is None


def setting_recipe_check(source, directory):
    # Execute the production catalogue derivation with a recording scheduler, so the
    # regression runs even when Metal is unavailable. Use a cutout seen on the race route.
    types = re.search(r'typedef struct .*?_Static_assert\(sizeof\(PipelineRecipe\).*?;', source, re.S)[0]
    history = (ROOT / 'pipeline_history.h').read_text()
    hash_fn = re.search(r'static uint64_t history_hash\(.*?\n}', history, re.S)[0]
    start = 'static void prewarm_float_scene_recipes('
    if start not in source:
        start = 'static int alpha_cutout_recipe('
    setup = start + source.split(start, 1)[1].split('\nvoid pipeline_prewarm(', 1)[0]
    prewarm = source.split('void pipeline_prewarm(', 1)[1].split('\n}', 1)[0]
    hook = 'prewarm_setting_recipes(queues,scheduled,0);'
    alternate_hook = 'prewarm_setting_recipes(queues,alternate_aa_recipes[i],i);'
    assert alternate_hook in prewarm
    float_hook = 'prewarm_float_scene_recipes(queues,scheduled);'
    witness = next(row for row in recipe_rows(source, 'recipes')
                   if '.fragment=0x102FE4DEE25A72E6ull,.samples=0,.a2c=0,.color=80' in row)
    grass = next(row for row in recipe_rows(source, 'gbuffer_recipes')
                 if '.vertex=0xA8675322356567FDull,.fragment=0xFB0484B8DD537EEFull,' in row)
    pairs = re.search(r'static const struct \{[^}]*\} grass_beam_pairs\[\] = \{.*?\n\};', source, re.S)[0]
    fixture = directory / 'cutout.m'
    exe = directory / 'cutout'
    code = r'''
#import <Foundation/Foundation.h>
#include <pthread.h>
#include "render_gbuffer.h"
#include "realworld_materials.h"
#include "roadfilm.h"
#define HEADLIGHTS_CORE_ONLY
#include "headlights.h"
RAIN_COVER_VARIANTS
TYPES
GRASS_PAIRS
static pthread_mutex_t pipeline_cache_mu=PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary *functions;
static int float_scene_on;
static NSUInteger scene_sample_count=1;
static int night;
int headlights_night_enabled(void) { return night; }
static int alpha_to_coverage;
static int settings_get(const char *id) {
    if (!strcmp(id,"graphics.road_film")) return night;
    if (!strcmp(id,"graphics.alpha_to_coverage")) return alpha_to_coverage;
    if (!strcmp(id,"graphics.realworld_materials")) return alpha_to_coverage ? 3 : 1;
    return 0;
}
static void prewarm_recipe(dispatch_queue_t queue, NSMutableSet<NSData *> *scheduled,
                           PipelineRecipe r, size_t index) {
    [scheduled addObject:[NSData dataWithBytes:&r length:sizeof r]];
}
static void prewarm_resolved_recipe(dispatch_queue_t queue, NSMutableSet<NSData *> *scheduled,
                                     PipelineRecipe r, size_t index, unsigned aa_index) {
    prewarm_recipe(queue, scheduled, r, index);
}
HASH
SETUP
int main(void) { @autoreleasepool {
    const uint64_t chrome_vertex=0xDF229B8BF5AAB117ull;
    const uint64_t chrome_fragment=0x416837089B371F11ull;
    functions=[@{@(chrome_vertex): @YES, @(chrome_fragment): @YES} mutableCopy];
    unsigned coverage[3]={0}, chrome_coverage[3]={0};
    unsigned blended=0;
    for (unsigned i=0; i<3; ++i) {
        PipelineRecipe cutout=WITNESS;
        cutout.samples=i==2 ? 1 : 2;
        PipelineRecipe blend=cutout;
        blend.blend=1;
        PipelineRecipe chrome=cutout;
        chrome.fragment=0x9F5F744034EFE50Dull;
        chrome.gbuffer=GBUFFER_SURFACE;
        NSMutableSet<NSData *> *scheduled=[NSMutableSet new];
        dispatch_queue_t queues[4]={0};
        prewarm_recipe(NULL,scheduled,cutout,0);
        prewarm_recipe(NULL,scheduled,blend,1);
        prewarm_recipe(NULL,scheduled,chrome,2);
        alpha_to_coverage=i!=1;
        SCHEDULE
        cutout.a2c=blend.a2c=1;
        coverage[i]=[scheduled containsObject:[NSData dataWithBytes:&cutout length:sizeof cutout]];
        blended|=[scheduled containsObject:[NSData dataWithBytes:&blend length:sizeof blend]];
        chrome.vertex=chrome_vertex;
        chrome.fragment=chrome_fragment;
        chrome.a2c=1;
        chrome_coverage[i]=[scheduled containsObject:[NSData dataWithBytes:&chrome length:sizeof chrome]];
    }
    printf("pipeline cutout: 2x=%u chrome+2x=%u defaults=%u AA-off=%u blended=%u\n",
           coverage[0],chrome_coverage[0],coverage[1]+chrome_coverage[1],
           coverage[2]+chrome_coverage[2],blended);
    // One night race key per family. The log truncates before the side mode.
    const struct { uint64_t fragment, base, vertex; BOOL film; } race[]={
        {.fragment=0xE42A5D3DFF0B3AC8ull}, // world
        {.fragment=0xDB185C8F2E4109C8ull}, // normal map
        {.fragment=0x170C8363454B21FBull}, // tree
        {.fragment=0x10334ADEE25D560Full}, // clearcoat
        // Chrome cutouts and rain-cover film are derived from base shaders.
        {0x4164D1089B343BE8ull,0x9F5F744034EFE50Dull,0xDF1F358BF5A7CDEEull,NO},
        {0xF99EAAE475B370FEull,0x1CA10513B3B3ABB7ull,0xDF1F358BF5A7CDEEull,NO},
        {0x87E1832286BB01D0ull,0xADE81D735C0E07Full,0xD670E00AFF5B0E50ull,YES},
        {0xB829F7B2463F8D3Dull,0x6C2BFCC28133F85Eull,0xD670E00AFF5B0E50ull,YES},
    };
    static const PipelineRecipe catalogue[]={NIGHT_ROWS};
    night=1;
    unsigned missing=0;
    for (unsigned i=0;i<sizeof race/sizeof *race;i++) {
        PipelineRecipe r={0};
        for (unsigned j=0;j<sizeof catalogue/sizeof *catalogue;j++)
            if (catalogue[j].fragment==(race[i].base ?: race[i].fragment)) { r=catalogue[j]; break; }
        if (!r.vertex) return 1;
        r.samples=2;
        if (race[i].base) {
            functions[@(race[i].vertex)]=@YES;
            functions[@(race[i].fragment)]=@YES;
        }
        NSMutableSet<NSData *> *scheduled=[NSMutableSet new];
        dispatch_queue_t queues[4]={0};
        r.gbuffer=GBUFFER_PRESERVE;
        prewarm_recipe(NULL,scheduled,r,0);
        r.gbuffer=GBUFFER_SURFACE;
        prewarm_recipe(NULL,scheduled,r,0);
        SCHEDULE
        if (race[i].base) r.vertex=race[i].vertex;
        r.fragment=race[i].fragment;
        r.a2c=!race[i].film;
        r.gbuffer=GBUFFER_PRESERVE;
        if ([scheduled containsObject:[NSData dataWithBytes:&r length:sizeof r]]) continue;
        r.gbuffer=GBUFFER_SURFACE;
        missing+=![scheduled containsObject:[NSData dataWithBytes:&r length:sizeof r]];
    }
    printf("night race: missing=%u/%zu\n",missing,sizeof race/sizeof *race);
    unsigned float_coverage[2]={0};
    for (unsigned hdr=0; hdr<2; ++hdr) {
        float_scene_on=hdr;
        PipelineRecipe grass=GRASS_WITNESS;
        grass.samples=1;
        NSMutableSet<NSData *> *scheduled=[NSMutableSet new];
        dispatch_queue_t queues[4]={0};
        prewarm_recipe(NULL,scheduled,grass,0);
        FLOAT_SCHEDULE
        grass.color=MTLPixelFormatRGBA16Float;
        float_coverage[hdr]=[scheduled containsObject:[NSData dataWithBytes:&grass length:sizeof grass]];
    }
    printf("pipeline float grass: HDR=%u/1 SDR=%u/1\n",float_coverage[1],float_coverage[0]);
    return missing || coverage[0]!=1 || chrome_coverage[0]!=1 || coverage[1] || chrome_coverage[1] ||
           coverage[2] || chrome_coverage[2] || blended || float_coverage[0] || float_coverage[1]!=1;
}}
'''
    results = []
    night_rows = ''.join(row for name in ('recipes', 'beam_recipes') for row in recipe_rows(source, name)
                         if '.samples=0,.a2c=0,.color=80,' in row and '.blend=0,' in row)
    hook = hook if hook in prewarm else ''
    float_hook = float_hook if float_hook in prewarm else ''
    for call, float_call in ((hook, float_hook), ('', float_hook), (hook, '')):
        fixture.write_text(code.replace('RAIN_COVER_VARIANTS', rain_cover_variant_enum())
                           .replace('TYPES', types).replace('HASH', hash_fn)
                           .replace('GRASS_PAIRS', pairs).replace('GRASS_WITNESS', grass.rstrip(','))
                           .replace('NIGHT_ROWS', night_rows).replace('SETUP', setup).replace('WITNESS', witness.rstrip(','))
                           .replace('FLOAT_SCHEDULE', float_call).replace('SCHEDULE', call))
        subprocess.run(['clang', '-fobjc-arc', '-I', str(ROOT), str(fixture),
                        '-framework', 'Foundation', '-o', str(exe)], check=True, capture_output=True)
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=15)
        print(p.stdout.strip())
        results.append(p.returncode)
    assert results[1:] == [1, 1]
    return results[0]


def diagnostic(path):
    text = (path / 'events.log').read_text()
    if ' carbon camera: view=' in text or ' carbon first quality: shader=' in text:
        return race_diagnostic(path, text)
    source = mw_source(ROOT / 'pipeline_cache.m')
    if catalogue_check(source) or tree_catalogue_check(source):
        return 1
    counts = [int(n) for n in re.findall(r'pipeline_frame:.*?known_total=(\d+)', text)]
    misses = len(re.findall(r'pipeline_known_miss:', text))
    failures = len(re.findall(r'pipeline_prewarm: (?:missing_shader|failed)=', text))
    listed = [row for name in ('recipes', *TREE_CATALOGUES) for row in recipe_rows(source, name)]
    recorded = re.findall(r'pipeline_recipe: [^{\n]+ (\{\.vertex=.*)', text)
    observed = 0
    for row in recorded:
        samples = re.search(r'\.samples=(\d+)', row)[1]
        row = re.sub(r'\s+', '', row)
        observed += any(row == recipe.replace('.samples=0,', f'.samples={samples},') for recipe in listed)
    total = max([misses, observed, *counts])
    assert counts, 'missing per-second frame-path pipeline diagnostics'
    sync = [int(n) for n in re.findall(r'pipeline_library: frame_sync=(\d+)', text)]
    assert sync, 'missing post source-compile diagnostics'
    source_compiles = max(len(re.findall(r'pipeline_library_sync:', text)), *sync)
    world = gameplay_builds(text)
    opening = re.search(r'^f(\d+) t\d+ gameflow state 5 -> 6$', text, re.M)
    if opening:
        frame = int(opening[1])
        # The draw and post passes feed the next Present.
        builds = Counter(re.findall(rf'^f{frame - 1} t\d+ pipeline_build: pass=(.+)$', text, re.M))
        print(f'MW first world Present f{frame}: builds={sum(builds.values())}'
              + ''.join(f', {name}={count}' for name, count in builds.items()))
    print(f'pipeline check: listed builds={total} gameplay builds={world if world is not None else "n/a"} '
          f'load failures={failures} source compiles={source_compiles}')
    return int(bool(total or world or failures or source_compiles))


def beam_capture_counts(diag):
    def fnv(data, key=1469598103934665603):
        for byte in data:
            key = ((key ^ byte) * 1099511628211) & ((1 << 64) - 1)
        return key

    cache_path = diag.parent / (diag.name + '.user') / 'shadercache.bin'
    cache = cache_path.read_bytes()
    magic, record = struct.unpack_from('<II', cache)
    assert magic == 0x4353464E and record >= 8
    variants = {}
    offset = 8
    while offset < len(cache):
        variant, count = struct.unpack_from('<II', cache, offset + record - 4)
        opt = cache[offset:offset + record - 4]
        offset += record + 4
        tokens = cache[offset:offset + 4 * count]
        assert count and len(tokens) == 4 * count
        offset += len(tokens)
        key = fnv(opt, fnv(tokens))
        if variant:
            key = fnv(struct.pack('<I', variant), key)
        variants[key] = variant

    builds = dict(beam_surface=0, beam_other=0, lamp_pool=0, other_recipes=0)
    with (diag / 'events.log').open() as events:
        for line in events:
            if 'pipeline_build: pass=lamplight' in line:
                builds['lamp_pool'] += 1
            match = re.search(r'pipeline_recipe: (\w+) \{\.vertex=0x([0-9A-F]+)ull,\.fragment=0x([0-9A-F]+)', line)
            if not match:
                continue
            pass_name, v, p = match.groups()
            flags = [variants.get(int(key, 16), 0) for key in (v, p)]
            surfaces = [flag & ~0x30000 for flag in flags if flag & 0x10000]
            if pass_name in ('beam_grass', 'beam_material') or any(1 <= base <= 10 or base in (0x101, 0x102) for base in surfaces):
                builds['beam_surface'] += 1
            elif any(flag & 0x30000 for flag in flags):
                builds['beam_other'] += 1
            else:
                builds['other_recipes'] += 1
    print(diag.parent.name, builds)
    return builds


FIXTURES = r'''
+    {.vertex=1,.fragment=2,.samples=1,.color=MTLPixelFormatRGBA8Unorm,.mask=15,
+     .srcRGB=1,.srcAlpha=1,.attributes={[0]={MTLVertexFormatFloat2,0,0}},.layouts={[0]={8,1,1}}},
+    {.vertex=1,.fragment=2,.samples=1,.color=MTLPixelFormatRGBA8Unorm,.blend=1,.mask=7,
+     .srcRGB=1,.srcAlpha=1,.attributes={[0]={MTLVertexFormatFloat2,0,0}},.layouts={[0]={8,1,1}}},
'''.replace('+', '')
PRELUDE = r'''
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <time.h>
#include "pipeline_cache.h"
static id<MTLDevice> mtl;
static int diag_on=1;
static int live_aa_fixture;
uint32_t render_msaa_levels(uint32_t *counts) {
    if (!live_aa_fixture) return 0;
    counts[0]=2;
    counts[1]=4;
    return 2;
}
int render_tree_variants_enabled(void) { return 0; }
int headlights_enabled(void) { return 0; }
int headlights_night_enabled(void) { return 0; }
int settings_get(const char *id) { (void)id; return 0; }
int float_scene_on;
int render_gbuffer_compact = 1;
static uint64_t host_ticks(void) { struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1000000000ull+t.tv_nsec; }
static void diag_event(const char *s,...) { (void)s; }
static dispatch_semaphore_t build_entered, build_release;
typedef struct { uint32_t esp; NSUInteger ready; unsigned calls; } Cpu;
static uint32_t gameflow_callback[3];
#define M32(addr) gameflow_callback[((addr)-0x00925E70u)/4]
static dispatch_queue_t held_workers[4];
static void resume_catalogue_workers(void) {
    for(int i=0;i<4;++i) if(held_workers[i]) {
        dispatch_resume(held_workers[i]);
        held_workers[i]=nil;
    }
}
static void wait_for_test_catalogue(dispatch_group_t jobs) {
    resume_catalogue_workers();
    dispatch_group_wait(jobs, DISPATCH_TIME_FOREVER);
}
'''
MAIN = r'''
static int failures;
#define CHECK(x) do {if(!(x)){__atomic_add_fetch(&failures,1,__ATOMIC_RELAXED);fprintf(stderr,"failed: %s\n",#x);}}while(0)
static int textures_ready=1;
int x360_world_textures_ready(void) { return textures_ready; }
void f_00662950_orig(Cpu *c) {
    pthread_mutex_lock(&pipeline_cache_mu);
    c->ready=states.count;
    pthread_mutex_unlock(&pipeline_cache_mu);
    ++c->calls;
}
static NSData *held(id<MTLRenderPipelineState> p) {
    id<MTLCommandQueue> q=[mtl newCommandQueue];
    MTLTextureDescriptor *td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:8 mipmapped:NO];
    td.usage=MTLTextureUsageRenderTarget;td.storageMode=MTLStorageModeShared;
    id<MTLTexture> t=[mtl newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture=t;rp.colorAttachments[0].loadAction=MTLLoadActionClear;rp.colorAttachments[0].storeAction=MTLStoreActionStore;
    rp.colorAttachments[0].clearColor=MTLClearColorMake(.1,.2,.3,.4);
    id<MTLCommandBuffer> cb=[q commandBuffer];id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:rp];
    float v[]={-1,-1,3,-1,-1,3};[e setVertexBytes:v length:sizeof v atIndex:0];
    [e setRenderPipelineState:p];[e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[e endEncoding];
    [cb commit];[cb waitUntilCompleted];CHECK(cb.status==MTLCommandBufferStatusCompleted);
    unsigned char data[16*8*4];[t getBytes:data bytesPerRow:64 fromRegion:MTLRegionMake2D(0,0,16,8) mipmapLevel:0];
    return [NSData dataWithBytes:data length:sizeof data];
}
int main(int argc,const char **argv) { @autoreleasepool {
    mtl=MTLCreateSystemDefaultDevice();if(!mtl){puts("SKIP: needs Metal device");return 3;}
    int skip=argc>1 && !strcmp(argv[1],"--skip-prewarm");
    int disabled=argc>1 && !strcmp(argv[1],"--prewarm-off");
    if(disabled)setenv("NFS_PSO_PREWARM","0",1);
    else if(argc>1 && !strcmp(argv[1],"--prewarm-on"))setenv("NFS_PSO_PREWARM","1",1);
    else unsetenv("NFS_PSO_PREWARM");
    CHECK(enabled()==!disabled);
    NSError *error=nil;
    NSString *src=@"#include <metal_stdlib>\nusing namespace metal;struct A{float2 p [[attribute(0)]];};vertex float4 v(A a [[stage_in]]){return float4(a.p,0,1);}fragment float4 f(){return float4(.125,.25,.5,1);}fragment float4 f2(){return float4(.5,.25,.125,1);}";
    id<MTLLibrary> lib=[mtl newLibraryWithSource:src options:nil error:&error];CHECK(lib);
    unsigned roundtrips=0,bad_roundtrips=0;
    for(NSUInteger samples=1;samples<=8;samples*=2) {
        scene_sample_count=samples;
        for(size_t i=0;i<sizeof scene_recipes/sizeof *scene_recipes;++i) {
            PipelineRecipe expected=resolve_recipe(scene_recipes[i]);
            pipeline_register_shader(expected.vertex,[lib newFunctionWithName:@"v"]);
            pipeline_register_shader(expected.fragment,[lib newFunctionWithName:@"f"]);
            MTLRenderPipelineDescriptor *d=descriptor(&expected);
            PipelineRecipe actual=describe(d,expected.vertex,expected.fragment);
            ++roundtrips;bad_roundtrips+=memcmp(&actual,&expected,sizeof actual)!=0;
        }
    }
    printf("pipeline descriptors: roundtrips=%u bad=%u\n",roundtrips,bad_roundtrips);
    if(bad_roundtrips)return 1;
    // Round-trip stand-ins are not real stage functions for the race passes.
    [functions removeAllObjects];
    pipeline_register_shader(1,[lib newFunctionWithName:@"v"]);pipeline_register_shader(2,[lib newFunctionWithName:@"f"]);
    dispatch_queue_t queues[4];for(int i=0;i<4;++i)queues[i]=dispatch_queue_create("pipeline-test",DISPATCH_QUEUE_SERIAL);
    NSMutableArray *reference=[NSMutableArray new];
    for(size_t i=0;i<2;++i) {
        MTLRenderPipelineDescriptor *d=descriptor(&recipes[i]);PipelineRecipe r=describe(d,1,2);
        CHECK(!memcmp(&r,&recipes[i],sizeof r));
        id<MTLRenderPipelineState> p=[mtl newRenderPipelineStateWithDescriptor:d error:&error];CHECK(p);
        [reference addObject:held(p)];
    }
    id<MTLLibrary> side_lib=[mtl newLibraryWithSource:
        @"#include <metal_stdlib>\nusing namespace metal;struct O{float4 c [[color(0)]];uint2 g [[color(4)]];};fragment O side(){return {float4(1),uint2(1)};}"
        options:nil error:&error];
    CHECK(side_lib);
    id<MTLFunction> side_pixel=[side_lib newFunctionWithName:@"side"];
    id<MTLFunction> side_vertex=[lib newFunctionWithName:@"v"];
    id<MTLFunction> (^side_stage)(uint64_t,unsigned)=^id<MTLFunction>(uint64_t key,unsigned mode) {
        (void)mode;
        return key==1 ? side_vertex : side_pixel;
    };
    if(enabled())pipeline_gbuffer_register(side_stage);
    for(int i=0;i<4;++i) {
        held_workers[i]=queues[i];
        dispatch_suspend(queues[i]);
    }
    if(!skip) pipeline_prewarm(queues,1);
    pthread_mutex_lock(&pipeline_cache_mu);
    NSUInteger at_startup=states.count;
    pthread_mutex_unlock(&pipeline_cache_mu);
    pipeline_loading_done();
    Cpu world={.esp=0x1000};
    f_00662950(&world);
    unsigned started_pending=world.calls && world.ready==0 && !skip && enabled();
    if (!world.calls) {
        CHECK(world.esp==0x1004 && M32(0x00925E70u)==0x00662950u && M32(0x00925E78u)==0x008A8D0Cu);
        // The game services BeginWorldLoad again after another loading frame.
        M32(0x00925E70u)=M32(0x00925E78u)=0;
        wait_for_test_catalogue(catalogue_jobs);
        f_00662950(&world);
        CHECK(!M32(0x00925E70u));
    }
    resume_catalogue_workers();
    printf("pipeline catalogue ready: startup=%lu sim_start=%lu started_pending=%u\n",
           (unsigned long)at_startup,(unsigned long)world.ready,started_pending);
    if (at_startup != 0 || started_pending || world.ready != ((skip || !enabled())?0:5)) return 1;
    f_00662950(&world);
    CHECK(world.calls==2 && !catalogue_jobs);
    textures_ready=0;
    f_00662950(&world);
    printf("world started with texture reads pending: %d\n", world.calls-2);
    CHECK(world.calls==2 && M32(0x00925E70u)==0x00662950u);
    textures_ready=1;
    f_00662950(&world);
    CHECK(world.calls==3);
    pipeline_gbuffer_register(side_stage); // the demand path always has access to the side functions
    // Embedded source variants and secondary attachments must not alias.
    MTLRenderPipelineDescriptor *embedded=descriptor(&recipes[0]);
    id<MTLRenderPipelineState> first=pipeline_cached_library(embedded,lib,"embedded",&error);CHECK(first);
    CHECK(pipeline_cached_library(embedded,lib,"embedded",&error)==first);
    embedded.fragmentFunction=[lib newFunctionWithName:@"f2"];
    id<MTLRenderPipelineState> second=pipeline_cached_library(embedded,lib,"embedded",&error);CHECK(second && second!=first);
    CHECK(![held(first) isEqualToData:held(second)]);
    id<MTLLibrary> other=[mtl newLibraryWithSource:src options:nil error:&error];CHECK(other);
    embedded.vertexFunction=[other newFunctionWithName:@"v"];embedded.fragmentFunction=[other newFunctionWithName:@"f"];
    id<MTLRenderPipelineState> third=pipeline_cached_library(embedded,other,"embedded",&error);CHECK(third && third!=first);
    embedded.colorAttachments[1].pixelFormat=MTLPixelFormatRGBA8Unorm;
    id<MTLRenderPipelineState> mrt=pipeline_cached_library(embedded,other,"embedded",&error);CHECK(mrt && mrt!=third);
    embedded.colorAttachments[1].writeMask=MTLColorWriteMaskNone;
    id<MTLRenderPipelineState> masked=pipeline_cached_library(embedded,other,"embedded",&error);CHECK(masked && masked!=mrt);
    puts("pipeline embedded identity: library/function/MRT/write-mask 4/4");
    uint64_t before_side=frame_builds;
    NSMutableSet *side_states=[NSMutableSet new];
    for(unsigned mode=GBUFFER_PRESERVE;mode<=GBUFFER_SURFACE;++mode) {
        PipelineRecipe side=recipes[0];
        side.gbuffer=mode;
        MTLRenderPipelineDescriptor *d=descriptor(&side);
        id<MTLRenderPipelineState> state=pipeline_cached_gbuffer(d,1,2,mode,"gbuffer test",&error);
        CHECK(state);
        if(state)[side_states addObject:state];
    }
    CHECK(side_states.count==3);
    printf("pipeline gbuffer: frame builds=%llu variants=%lu\n",
        (unsigned long long)(frame_builds-before_side),(unsigned long)side_states.count);
    CHECK(frame_builds-before_side==((skip || disabled)?3:0));
    for(size_t i=0;i<2;++i) {
        MTLRenderPipelineDescriptor *d=descriptor(&recipes[i]);
        id<MTLRenderPipelineState> p=pipeline_cached(d,1,2,"test",&error);CHECK(p);
        CHECK([held(p) isEqualToData:reference[i]]);
        CHECK(pipeline_cached(d,1,2,"test",&error)==p);
    }
    // Hold a background build in flight. A frame lookup must build immediately,
    // without waiting for the worker thread or holding the cache mutex across Metal.
    build_entered=dispatch_semaphore_create(0);build_release=dispatch_semaphore_create(0);
    MTLRenderPipelineDescriptor *overlap=descriptor(&recipes[0]);
    overlap.colorAttachments[0].writeMask=3;
    __block id<MTLRenderPipelineState> background;
    dispatch_async(queues[0],^{ @autoreleasepool {
        background=pipeline_cached(overlap,1,2,"blocked",NULL);
    }});
    dispatch_semaphore_wait(build_entered,DISPATCH_TIME_FOREVER);
    uint64_t demand_start=host_ticks();
    id<MTLRenderPipelineState> demand=pipeline_cached(overlap,1,2,"demand",&error);
    uint64_t demand_ns=host_ticks()-demand_start;
    CHECK(demand);
    dispatch_semaphore_signal(build_release);
    dispatch_sync(queues[0],^{});
    CHECK(background==demand);
    printf("pipeline overlap: demand_ms=%.3f waited_for_worker=0 shared_publication=%d\n",demand_ns/1e6,background==demand);
    dispatch_apply(128,dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^(size_t i) { @autoreleasepool {
        pipeline_register_shader(1,[lib newFunctionWithName:@"v"]);
        pipeline_register_shader(2,[lib newFunctionWithName:@"f"]);
        MTLRenderPipelineDescriptor *d=descriptor(&recipes[i%2]);
        CHECK(pipeline_cached(d,1,2,"concurrent",NULL));
    }});
    puts("pipeline concurrent readers/writers: 128 lookups and 256 shader publications");
    // A background PSO build is not charged to the rendering thread.
    uint64_t before=frame_builds;
    dispatch_semaphore_t done=dispatch_semaphore_create(0);
    dispatch_async(queues[0],^{NSError *e=nil;CHECK(pipeline_build(descriptor(&recipes[0]),"background",&e));dispatch_semaphore_signal(done);});
    dispatch_semaphore_wait(done,DISPATCH_TIME_FOREVER);
    CHECK(frame_builds==before);
    dispatch_async(queues[0],^{
        pipeline_frame_scope(1);
        NSError *e=nil;CHECK(pipeline_build_device(mtl,descriptor(&recipes[0]),"presentation",&e));
        pipeline_frame_scope(0);
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done,DISPATCH_TIME_FOREVER);
    CHECK(frame_builds==before+1);
    dispatch_async(queues[0],^{NSError *e=nil;CHECK(pipeline_build(descriptor(&recipes[0]),"background",&e));dispatch_semaphore_signal(done);});
    dispatch_semaphore_wait(done,DISPATCH_TIME_FOREVER);
    CHECK(frame_builds==before+1);
    printf("pipeline counters: presentation=%llu background=0\n",(unsigned long long)(frame_builds-before));
    CHECK(pipeline_library_source(src,"test",&error));
    CHECK(frame_library_compiles==1);
    dispatch_async(queues[0],^{CHECK(pipeline_library_source(src,"background",NULL));dispatch_semaphore_signal(done);});
    dispatch_semaphore_wait(done,DISPATCH_TIME_FOREVER);
    CHECK(frame_library_compiles==1);
    before=frame_builds;
    // Diagnostics must leave counters unchanged when disabled, even for a known pass.
    diag_on=0;
    CHECK(pipeline_build_device(mtl,descriptor(&recipes[0]),"edr",&error));
    CHECK(frame_builds==before);
    CHECK(pipeline_library_source(src,"off",&error));CHECK(frame_library_compiles==1);
    diag_on=1;

    // The descriptor captured at race entry, plus the same draw without a side attachment.
    const PipelineRecipe contact = {
        .vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=2,.a2c=0,.color=80,
        .depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,
        .attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0}},.layouts={[0]={24,1,1}},
    };
    pipeline_register_shader(contact.vertex,[lib newFunctionWithName:@"v"]);
    pipeline_register_shader(contact.fragment,[lib newFunctionWithName:@"f"]);
    id<MTLFunction> ray=[lib newFunctionWithName:@"f2"];
    pipeline_car_contact_register(^id<MTLFunction>(uint64_t key) { return key==contact.fragment ? ray : nil; }, NO);
    if (!skip) pipeline_prewarm(queues, 2);
    if (catalogue_jobs) wait_for_test_catalogue(catalogue_jobs);
    CHECK(pipeline_catalogue_ready());
    id<MTLFunction> warmed=pipeline_car_contact_fragment(contact.fragment);
    CHECK((warmed==ray)==(!skip && !disabled));
    before=frame_builds;
    for (unsigned mode=0; mode<=GBUFFER_PRESERVE; ++mode) {
        MTLRenderPipelineDescriptor *d=descriptor(&contact);
        d.fragmentFunction=warmed ?: ray;
        render_gbuffer_formats(d, mode);
        CHECK(pipeline_cached_car_contact(d,contact.vertex,contact.fragment,mode,&error));
    }
    unsigned long long contact_builds=frame_builds-before;
    printf("pipeline ray car contact: frame builds=%llu\n",contact_builds);
    CHECK(contact_builds==((skip || disabled)?2:0));
    // The old-default control also leaves prewarm off, with no catalogue to wait for.
    if (!skip && enabled() && [mtl supportsTextureSampleCount:4]) {
        live_aa_fixture=1;
        pipeline_prewarm(queues, 2);
        wait_for_test_catalogue(catalogue_jobs);
        CHECK(pipeline_catalogue_ready());
        PipelineRecipe scene=recipes[0];
        scene.samples=0;
        scene.mask=MTLColorWriteMaskGreen;
        catalogue_jobs=dispatch_group_create();
        dispatch_group_enter(catalogue_jobs);
        for (unsigned i=1; i<scene_aa_count; ++i)
            alternate_aa_recipes[i]=[NSMutableSet new];
        dispatch_semaphore_t release_alternate=dispatch_semaphore_create(0);
        prewarm_dispatch(queues[1], 1, ^{
            dispatch_semaphore_wait(release_alternate, DISPATCH_TIME_FOREVER);
        });
        prewarm_recipe(queues[0], [NSMutableSet new], scene, 0);
        for (unsigned i=1; i<scene_aa_count; ++i)
            alternate_aa_recipes[i]=nil;
        dispatch_group_leave(catalogue_jobs);
        wait_for_test_catalogue(catalogue_jobs);
        CHECK(pipeline_catalogue_ready());
        CHECK(dispatch_group_wait(alternate_aa_jobs[1], DISPATCH_TIME_NOW));
        dispatch_semaphore_signal(release_alternate);
        before=frame_builds;
        for (unsigned samples=1; samples<=4; samples*=2) {
            pipeline_wait_for_aa(samples);
            scene.samples=samples;
            CHECK(pipeline_cached(descriptor(&scene),1,2,"live AA",&error));
        }
        printf("pipeline live AA: frame builds=%llu\n",frame_builds-before);
        CHECK(frame_builds==before);
    }
    if (!skip && enabled()) {
        // The contact pair is also used by a supplemental race state. Hold all
        // queues so the group check is deterministic on a warm Metal cache.
        for(int i=0;i<4;++i) dispatch_suspend(queues[i]);
        catalogue_jobs=dispatch_group_create();
        scene_aa_count=1;
        NSMutableSet *race=[NSMutableSet new];
        prewarm_race_states(queues,race);
        int held=dispatch_group_wait(catalogue_jobs,DISPATCH_TIME_NOW)!=0;
        printf("race states: scheduled=%lu world_held=%d\n",(unsigned long)race.count,held);
        CHECK(race.count>0 && !held);
        for(int i=0;i<4;++i) dispatch_resume(queues[i]);
        for(int i=0;i<4;++i) dispatch_sync(queues[i],^{});
    }
    printf("pipeline cache: listed frame builds=%llu held=1024/1024 bytes failures=%d\n",(unsigned long long)known_builds,failures);
    return failures || known_builds ? 1 : 0;
}}
'''


# Execute the actual resource selector without private shader data or Metal.
# The reflective-world effect must prepare AUX just like the two world effects.
def aux_preload_check(render, td):
    function = 'static void shader_preload_blob' + render.split('static void shader_preload_blob', 1)[1].split('static void shader_catalogue_warm(void) {', 1)[0]
    prelude = r"""
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <stdio.h>
typedef struct { uint16_t shadow_samplers; } SmOptions;
typedef struct { int shadow; } ShaderShape;
typedef struct { uint32_t *tokens, ntokens; uint64_t tokens_hash; } Obj;
enum { MAT_VARIANT_AUX=512, MAT_VARIANT_WATER, MAT_VARIANT_ROAD_FILM,
       MAT_VARIANT_REAL_GLASS, MAT_VARIANT_REAL_CHROME, MAT_VARIANT_CARBON_LAMP,
       MAT_VARIANT_HEADLAMP_CLEAR, MAT_VARIANT_GLASS, MAT_VARIANT_TREES,
       MAT_VARIANT_BONE, MAT_VARIANT_SOFT_SMOKE, MAT_VARIANT_SOFT_SMOKE_RESOLVED,
       MAT_VARIANT_SOFT_SMOKE_LATE, MAT_VARIANT_CLEARCOAT,
       MAT_VARIANT_RAIN_COVER, MAT_VARIANT_RAIN_COVER_FILM };
enum { HL_RECEIVER=0x10000, HL_CASTER=0x20000 };
static int headlights_enabled(void) { return 0; }
static int headlights_night_enabled(void) { return 0; }
static int aux_count, admitted;
static uint64_t program;
static size_t sm_token_count(const uint32_t *t, size_t n) { return n>=2?2:0; }
static uint64_t fnv(const void *p,size_t n,uint64_t seed) { return program ?: seed; }
static ShaderShape *shader_shape(const uint32_t *t,uint32_t n,uint64_t h) { static ShaderShape s;return &s; }
static void sm_default_options(SmOptions *o) { memset(o,0,sizeof *o); }
static void get_shader(Obj *s,const SmOptions *o) { admitted++; }
static void shader_preload_variant(Obj *s,const SmOptions *o,uint32_t v) { aux_count+=v==MAT_VARIANT_AUX; }
static void tree_preload_variants(Obj *s,const SmOptions *o) {}
static int roadfilm_shader_hash(uint64_t h) { return 0; }
static int roadfilm_enabled(void) { return 0; }
static int realworld_materials_mode(void) { return 0; }
static int clearcoat_shader_hash(uint64_t h) { return 0; }
static int rain_cover_on(void) { return 0; }
"""
    main = r"""
int main(void) {
    uint32_t blob[]={0xFEFF0901u,0,0xFFFE0200u,0xFFFFu};
    const char *names[]={"IDI_WORLD_FX","IDI_WORLDNORMALMAP_FX","IDI_WORLDREFLECT_FX","IDI_CAR_FX"};
    int failures=0, total=0;
    for (int i=0;i<4;++i) {
        aux_count=0;shader_preload_blob(blob,4,names[i]);
        total+=aux_count;failures+=aux_count!=(i<3);
    }
    printf("AUX resource coverage: prepared=%d/3 failures=%d\n",total,failures);
    // One shadow-detail 3-6 exclusive program per effect.
    const struct { const char *effect; uint64_t hash; } high[]={
        {"IDI_WORLD_FX",0x92B6EAAEA4001456ull},
        {"IDI_WORLDREFLECT_FX",0x268CB5F65C872238ull},
        {"IDI_WORLDNORMALMAP_FX",0xD71DE6C5AA405EAAull},
        {"IDI_CAR_FX",0xE3C84E78B9847542ull},
        {"IDI_GLOSSYWINDOW_FX",0x40064267BE4B6733ull},
    };
    int unexpected=0;
    for (unsigned i=0;i<sizeof high/sizeof *high;i++) {
        program=high[i].hash;
        admitted=0;
        shader_preload_blob(blob,4,high[i].effect);
        unexpected+=admitted!=0;
    }
    program=0x9F5F744034EFE50Dull; // base car shader
    admitted=0;
    shader_preload_blob(blob,4,"IDI_CAR_FX");
    printf("high detail admitted=%d/%zu base car=%d/1\n",unexpected,sizeof high/sizeof *high,admitted);
    return failures || unexpected || admitted!=1;
}
"""
    for label, contents, expected, count in [
        ('normal', function, 0, 3),
        ('worldreflect omitted', function.replace('int aux = world || !strcmp(name, "IDI_WORLDREFLECT_FX");', 'int aux = world;'), 1, 2),
    ]:
        path = td / 'aux-selector.c'
        exe = td / 'aux-selector'
        path.write_text(prelude + contents + main)
        p = subprocess.run(['clang', '-O1', '-Werror', '-Wno-unused-parameter', str(path), '-o', str(exe)], capture_output=True, text=True)
        assert p.returncode == 0, p.stderr[-4000:]
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=30)
        print(label + ': ' + p.stdout.strip())
        assert p.returncode == expected and f'prepared={count}/3' in p.stdout, p.stdout + p.stderr


def race_diagnostic(path, events=None):
    """All gameplay builds, including recipes absent from the startup catalogue."""
    frames = {}
    if (path / 'frame_times.tsv').exists():
        for line in (path / 'frame_times.tsv').read_text().splitlines():
            ns, frame, flow = map(int, line.split())
            frames[frame] = (Decimal(ns) / 1000000000, flow, 1.)
    else:
        flow = 0
        for line in (path / 'frames.log').read_text().splitlines():
            if line.startswith('gameflow '):
                flow = int(re.search(r'-> (\d+)', line)[1])
            match = re.match(r'frame (\d+) draws \d+ t ([\d.]+).* simtime ([\d.-]+)', line)
            if match:
                frames[int(match[1])] = (Decimal(match[2]), flow, float(match[3]))
    if events is None:
        events = (path / 'events.log').read_text()
    builds = [int(frame) for frame in re.findall(r'f(\d+) t\d+ pipeline_build: pass=', events)]
    # A build logged at N occurs between frame-end records N and N+1.
    intervals = {frame: (frames[frame + 1][0] - value[0]) * 1000
                 for frame, value in frames.items() if frame + 1 in frames
                 and value[1] == frames[frame + 1][1] == 6
                 and value[2] > 0 and frames[frame + 1][2] > 0}
    assert intervals and 'pipeline_frame:' in events, 'missing race/pipeline diagnostics'
    start = min(frames[frame][0] for frame in intervals)
    racing = [frame for frame in builds if frame in intervals]
    late = sum(frames[frame][0] - start > 30 for frame in racing)
    build_frames = set(racing)
    with_build = sum(ms > 50 and frame in build_frames for frame, ms in intervals.items())
    without_build = sum(ms > 50 and frame not in build_frames for frame, ms in intervals.items())
    print(f'race pipelines: builds={len(racing)} after30={late} '
          f'over50_with_build={with_build} over50_without_build={without_build} '
          f'intervals={len(intervals)}')
    return int(bool(racing))


def carbon_opening_diagnostic(path):
    """Count synchronous PSO builds during the first 5-to-6 Present interval."""
    previous = None
    for line in (path / 'frame_times.tsv').read_text().splitlines():
        _, frame, flow = map(int, line.split()[:3])
        if previous == (frame - 1, 5) and flow == 6:
            break
        previous = frame, flow
    else:
        raise AssertionError('missing Carbon load-to-race transition')
    events = (path / 'events.log').read_text()
    assert re.search(rf'present-frame frame={frame}\b', events) and 'pipeline_frame:' in events
    builds = re.findall(rf'^f{frame - 1} t\d+ pipeline_build_ms: pass=.* ms=([\d.]+)$', events, re.M)
    print(f'Carbon opening frame={frame} builds={len(builds)} ms={sum(map(Decimal, builds)):.3f}')
    timer_starts = [int(f) for f in re.findall(r'carbon race timer: start frame=(\d+)', events)]
    go = next((f for f in timer_starts if f >= frame), None)
    if go is not None:
        presents = {int(f): Decimal(t) for f, t in re.findall(r'present-frame frame=(\d+) Present=([\d.]+)', events)}
        end = presents[go] + 10
        assert max(presents.values()) > end, 'missing the end of the ten-second post-GO window'
        intervals = [presents[f] - presents[f - 1] for f in range(frame, max(presents) + 1) if presents[f] <= end]
        severe = sum(ms > Decimal('0.0167') for ms in intervals)
        print(f'Carbon opening through GO+10s: frames={len(intervals)} over16.7ms={severe} '
              f'first-frame-ms={intervals[0] * 1000:.3f}')
    return int(bool(builds))


def material_preload_check(render, td):
    """Execute startup selection/composition and cache admission without private shaders."""
    base = 'static int shader_headlight_base_valid' + render.split('static int shader_headlight_base_valid', 1)[1].split('static void cache_append', 1)[0]
    preload = 'static void shader_preload_variant' + render.split('static void shader_preload_variant', 1)[1].split('static void shader_catalogue_warm(void) {', 1)[0]
    prelude = r'''
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
enum { SM_VERTEX, SM_PIXEL };
enum { HL_RECEIVER=0x10000, HL_CASTER=0x20000, HL_RAY_RECEIVER=0x30000, HL_VARIANTS=0x30000 };
enum { MAT_VARIANT_WATER=0x100, MAT_VARIANT_GLASS, MAT_VARIANT_TREES,
       MAT_VARIANT_BONE, MAT_VARIANT_SOFT_SMOKE, MAT_VARIANT_SOFT_SMOKE_RESOLVED,
       MAT_VARIANT_SOFT_SMOKE_LATE, MAT_VARIANT_CARBON_LAMP, MAT_VARIANT_HEADLAMP_CLEAR,
       MAT_VARIANT_ROAD_FILM, MAT_VARIANT_REAL_GLASS, MAT_VARIANT_REAL_CHROME,
       MAT_VARIANT_CLEARCOAT, MAT_VARIANT_RAIN_COVER=0x110, MAT_VARIANT_RAIN_COVER_FILM,
       MAT_VARIANT_AUX=0x200 };
enum { MAT_TREES_EARLY=0x1000, MAT_TREES_ZERO=0x2000, MAT_TREES_DEPTH=0x8000,
       MAT_TREES_VARIANTS=MAT_TREES_EARLY | MAT_TREES_ZERO | MAT_TREES_DEPTH };
typedef struct { uint16_t shadow_samplers; } SmOptions;
typedef struct { int shadow; } ShaderShape;
typedef struct { int shader_type; } SmResult;
typedef struct { uint32_t *tokens, ntokens; uint64_t tokens_hash; } Obj;
typedef struct { uint32_t *tokens, ntokens, variant; SmOptions opt; SmResult refl; } ShaderEntry;
static unsigned char prepared[2][0x40000];
static int headlights_enabled(void) { return 1; }
static int headlights_night_enabled(void) { return 0; }
static int rt_shadow_requested(void) { return 0; }
static int rt_shadow_supported(void) { return 0; }
static int headlights_material(uint64_t h) { return h != 0; }
static int rain_cover_on(void) { return 1; }
static int roadfilm_enabled(void) { return 1; }
static int realworld_materials_mode(void) { return 1; }
static int clearcoat_shader_hash(uint64_t h) { return 1; }
static int roadfilm_shader_hash(uint64_t h) { return 1; }
static size_t sm_token_count(const uint32_t *t,size_t n) { return n>=2?2:0; }
static uint64_t fnv(const void *p,size_t n,uint64_t h) { return h; }
static ShaderShape *shader_shape(const uint32_t *t,uint32_t n,uint64_t h) { static ShaderShape s;return &s; }
static SmOptions shader_options(ShaderShape *s,const SmOptions *o) { return *o; }
static void sm_default_options(SmOptions *o) { memset(o,0,sizeof *o); }
static int sm_translate(const uint32_t *t,uint32_t n,const SmOptions *o,SmResult *r) { r->shader_type=t[0]>>16==0xfffe?SM_VERTEX:SM_PIXEL;return 0; }
static void sm_result_free(SmResult *r) {}
static char *shader_replacement(ShaderEntry *e) { return strdup("prepared"); }
static void get_shader(Obj *s,const SmOptions *o) {}
static void tree_preload_variants(Obj *s,const SmOptions *o) {}
static void get_shader_variant(Obj *s,const SmOptions *o,uint32_t v) { prepared[s->tokens[0]>>16==0xfffe?SM_VERTEX:SM_PIXEL][v]=1; }
'''
    main = r'''
int main(void) {
    uint32_t blob[]={0xFEFF0901u,0,0xFFFE0200u,0xFFFFu,0xFFFF0200u,0xFFFFu};
    shader_preload_blob(blob,6,"IDI_WORLD_FX");
    shader_preload_blob(blob,6,"IDI_CAR_FX");
    const uint32_t bases[]={MAT_VARIANT_CLEARCOAT,MAT_VARIANT_RAIN_COVER,MAT_VARIANT_RAIN_COVER_FILM};
    int failures=0, count=0;
    for(unsigned i=0;i<3;i++)for(int stage=0;stage<2;stage++) {
        uint32_t receiver=bases[i]|HL_RECEIVER;
        count+=!!prepared[stage][receiver];failures+=!prepared[stage][receiver];
        failures+=!shader_cache_variant_valid(receiver);
        if(stage==SM_VERTEX) {
            uint32_t caster=bases[i]|HL_CASTER;
            count+=!!prepared[stage][caster];failures+=!prepared[stage][caster];
            failures+=!shader_cache_variant_valid(caster);
        }
    }
    failures+=shader_cache_variant_valid(HL_RECEIVER|11);
    printf("material startup: prepared=%d/9 failures=%d\n",count,failures);
    return failures?1:0;
}
'''
    controls = [
        ('normal', base + preload, 0, 9, 0),
        ('compositions omitted', base + preload.replace('!(variant & HL_VARIANTS) && headlights_enabled()', '0'), 1, 0, 9),
        ('shelter omitted', base + preload.replace('aux && rain_cover_on()', '0'), 1, 3, 6),
        ('old cache admission', base.replace('shader_headlight_base_valid(base)', '(base==0 || base==MAT_VARIANT_ROAD_FILM || base==MAT_VARIANT_REAL_CHROME)') + preload, 1, 9, 9),
    ]
    for label, contents, expected, count, failures in controls:
        source, binary = td / 'material-startup.c', td / 'material-startup'
        source.write_text(prelude + contents + main)
        p = subprocess.run(['clang', '-O1', '-Werror', '-Wno-unused-parameter', str(source), '-o', str(binary)], capture_output=True, text=True)
        assert p.returncode == 0, p.stderr[-3000:]
        p = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
        print(label + ': ' + p.stdout.strip())
        assert p.returncode == expected and f'prepared={count}/9 failures={failures}' in p.stdout, p.stdout + p.stderr


def main():
    if len(sys.argv) == 3 and sys.argv[1] == '--opening-diag':
        return carbon_opening_diagnostic(Path(sys.argv[2]))
    if len(sys.argv) == 3 and sys.argv[1] == '--race-diag':
        return race_diagnostic(Path(sys.argv[2]))
    if len(sys.argv) == 3 and sys.argv[1] == '--diag':
        return diagnostic(Path(sys.argv[2]))
    gameplay_diagnostic_check()
    if CARBON_CATALOGUE.is_file():
        carbon = CARBON_CATALOGUE.read_text()
        assert carbon_catalogue_check(carbon) == 0
        assert carbon_catalogue_check(carbon, remove_one='street_circuit_recipes') > 0
        assert carbon_catalogue_check(carbon, remove_one='race_opening_recipes') > 0
        assert carbon_catalogue_check(carbon, remove_one='race_state_recipes') > 0
        assert carbon_catalogue_check(carbon, remove_one='arrest') > 0
        assert carbon_catalogue_check(carbon, remove_one='palmont') > 0
    source = mw_source(ROOT / 'pipeline_cache.m')
    assert catalogue_check(source) == 0
    assert race_state_check(source) == 0
    first_race = recipe_rows(source, 'race_state_recipes')[0]
    assert race_state_check(source.replace(first_race, '', 1)) == 1
    # Removing a newly added recipe must fail independently of GPU support.
    new_row = source.split("// Scene-AA, reflection and AO variants", 1)[1].split("\n};", 1)[0].splitlines()[-1]
    missing = source.replace(new_row + "\n", "", 1)
    assert missing != source and catalogue_check(missing) == 1
    assert tree_catalogue_check(source) == 0
    tree_row = recipe_rows(source, 'tree_beam_gbuffer_recipes')[0]
    assert tree_catalogue_check(source.replace(f'    {tree_row}\n', '', 1)) == 1
    assert gate_race_check(source) == 0
    gate_row = source.split(GATE_RACE_MARK, 1)[1].split(SWEEP_MARK, 1)[0].splitlines()[-1]
    assert gate_race_check(source.replace(gate_row + "\n", "", 1)) == 1
    assert sweep_check(source) == 0
    sweep_row = source.split(SWEEP_MARK, 1)[1].split(ROAM_MARK, 1)[0].splitlines()[-1]
    assert sweep_check(source.replace(sweep_row + "\n", "", 1)) == 1
    pursuit_row = source.split(PURSUIT_MARK, 1)[1].split('\n};', 1)[0].splitlines()[-1]
    assert sweep_check(source.replace(pursuit_row + "\n", "", 1)) == 1
    assert roam_check(source) == 0
    roam_row = source.split(ROAM_MARK, 1)[1].split('\n};', 1)[0].splitlines()[-1]
    assert roam_check(source.replace(roam_row + "\n", "", 1)) == 1
    assert arrest_check(source) == 0
    arrest_row = source.split('static const PipelineRecipe arrest_recipes[] = {', 1)[1].split('\n};', 1)[0].splitlines()[-1]
    assert arrest_check(source.replace(arrest_row + "\n", "", 1)) == 1
    assert scene_shell_check(source) == 0
    underived = source.replace('        prewarm_scene_shells(queues,scheduled,recipes,', '        (void)(queues,scheduled,recipes,', 1)
    assert underived != source and scene_shell_check(underived) == 1
    assert grass_shell_check(source) == 0
    assert grass_shell_check(source.replace('prewarm_grass_shells(queues, scheduled, HL_RECEIVER);', '', 1)) == 4
    render = mw_source(ROOT / 'render.m')
    def post_prewarm_joins(text):
        tail = text.split('    pipeline_prewarm(shader_workers,', 1)[1].split('    pipeline_loading_done();', 1)[0]
        return tail.count('dispatch_sync(') + tail.count('pipeline_catalogue_ready(')
    assert post_prewarm_joins(render) == 0
    joined = render.replace('    pipeline_loading_done();', '    dispatch_sync(shader_workers[0], ^{});\n    pipeline_loading_done();', 1)
    assert post_prewarm_joins(joined) == 1
    print('pipeline history barrier: normal=0 joined control=1')
    world_hook = re.search(r'void f_00662950_orig\(Cpu \*c\);\nvoid f_00662950\(Cpu \*c\).*?\n}', render, re.S)
    # Without a registered BeginWorldLoad hook the guest runs the retail body directly.
    hooks = (ROOT.parent / 'recomp' / 'hooks.txt').read_text()
    world_hook = world_hook[0] if world_hook and re.search(r'^00662950\s', hooks, re.M) else '#define f_00662950 f_00662950_orig'
    with tempfile.TemporaryDirectory(prefix='pipeline-cutout-test-') as td:
        assert setting_recipe_check(source, Path(td)) == 0
    source = source.replace('#include "pipeline_cache.h"', '').replace('#include "d3d9_internal.h"', '')
    source = source.replace('#include "rain_cover.h"', rain_cover_variant_enum())
    source = source.replace('    int measure=on_frame_path();',
        '    if (!strcmp(pass,"blocked")) { dispatch_semaphore_signal(build_entered); dispatch_semaphore_wait(build_release,DISPATCH_TIME_FOREVER); }\n    int measure=on_frame_path();')
    catalogue = re.search(r'static const PipelineRecipe recipes\[\] = \{.*?\n\};', source, re.S)[0]
    catalogue = catalogue.replace('recipes[]', 'scene_recipes[]', 1)
    source = re.sub(r'(static const PipelineRecipe recipes\[\] = \{).*?(\n\};)',
                    lambda m: m[1] + FIXTURES + m[2], source, count=1, flags=re.S)
    side_rows = ''.join(FIXTURES.splitlines()[1:3]).strip().removesuffix('},')
    side_fixtures = ''.join(f'\n    {side_rows},.gbuffer={mode}}},' for mode in range(1, 4))
    source = re.sub(r'(static const PipelineRecipe gbuffer_recipes\[\] = \{).*?(\n};)',
                    lambda m: m[1] + side_fixtures + m[2], source, count=1, flags=re.S)
    # The fixture device has none of the arrest shaders; an empty row schedules nothing.
    source = re.sub(r'(static const PipelineRecipe arrest_recipes\[\] = \{).*?(\n};)',
                    lambda m: m[1] + '\n    {0},' + m[2], source, count=1, flags=re.S)
    # Nor any grass shader: its fixture side-buffer stage accepts only the fixture keys.
    source = source.replace('        prewarm_grass_shells(queues,scheduled,0);\n', '', 1)
    with tempfile.TemporaryDirectory(prefix='pipeline-cache-test-') as td:
        td = Path(td)
        aux_preload_check(render, td)
        material_preload_check(render, td)
        src = td / 'test.m'
        exe = td / 'test'
        def build(production, hook=world_hook):
            src.write_text(PRELUDE + production + '\n' + hook + '\n' + catalogue + MAIN)
            p = subprocess.run(['clang', '-O1', '-Wall', '-Wextra', '-Werror', '-Wno-unused-parameter',
                                '-fobjc-arc', '-I', str(ROOT), str(src), str(ROOT / 'blackbox.c'), str(ROOT / 'blackbox_errors.c'), '-framework', 'Foundation',
                                '-framework', 'Metal', '-o', str(exe)], capture_output=True, text=True)
            assert p.returncode == 0, p.stderr[-4000:]
        build(source)
        for args, expected in [([], 0), (['--prewarm-on'], 0), (['--prewarm-off'], 1), (['--skip-prewarm'], 1)]:
            p = subprocess.run([str(exe), *args], capture_output=True, text=True, timeout=60)
            print(p.stdout.strip())
            if p.returncode == 3:
                return 3
            assert p.returncode == expected, p.stdout + p.stderr
            assert f'pipeline catalogue ready: startup=0 sim_start={0 if expected else 5} started_pending=0' in p.stdout
            assert f'listed frame builds={2 if expected else 0}' in p.stdout
            assert f'pipeline gbuffer: frame builds={3 if expected else 0} variants=3' in p.stdout
            assert f'pipeline ray car contact: frame builds={2 if expected else 0}' in p.stdout
        no_contact = source.replace('    prewarm_car_contact(queues[3]);', '    (void)prewarm_car_contact;', 1)
        assert no_contact != source
        build(no_contact)
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
        print('ray car contact job omitted:', p.stdout.strip())
        assert p.returncode == 1 and 'pipeline ray car contact: frame builds=2' in p.stdout, p.stdout + p.stderr
        fixed_count = source.replace('i<scene_aa_count; ++i) {\n        recipe.samples=',
                                     'i<1; ++i) {\n        recipe.samples=', 1)
        assert fixed_count != source
        build(fixed_count)
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
        if 'pipeline live AA:' in p.stdout:
            print('startup count only:', p.stdout.strip())
            assert p.returncode == 1 and 'pipeline live AA: frame builds=2' in p.stdout, p.stdout + p.stderr
        joined_race = source.replace('resolve_recipe(r),i,PREWARM_BACKGROUND);', 'resolve_recipe(r),i,0);', 1)
        assert joined_race != source
        build(joined_race)
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
        assert p.returncode == 1 and 'world_held=1' in p.stdout, p.stdout + p.stderr
        startup_wait = source.replace('    history_replay(queues,scheduled);',
                                      '    wait_for_test_catalogue(catalogue_jobs);\n    history_replay(queues,scheduled);', 1)
        no_sim_wait = world_hook.replace('if (pipeline_catalogue_ready() &&', 'if (1 &&', 1)
        assert startup_wait != source and no_sim_wait != world_hook
        for label, production, hook, states in [
                ('startup wait restored', startup_wait, world_hook, 'startup=5 sim_start=5 started_pending=0'),
                ('simulation wait removed', source, no_sim_wait, 'startup=0 sim_start=0 started_pending=1')]:
            build(production, hook)
            p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
            print(label + ':', p.stdout.strip())
            assert p.returncode == 1 and f'pipeline catalogue ready: {states}' in p.stdout, p.stdout + p.stderr
        no_texture_wait = world_hook.replace(' && x360_world_textures_ready()', '', 1)
        assert no_texture_wait != world_hook
        build(source, no_texture_wait)
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
        print('world preload gate removed:', p.stdout.strip())
        assert p.returncode == 1 and 'world started with texture reads pending: 1' in p.stdout, p.stdout + p.stderr
        broken = source.replace('return !s || atoi(s);', 'return s && atoi(s);')
        assert broken != source
        build(broken)
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
        print('old unset-Off control:', p.stdout.strip())
        assert p.returncode == 1 and 'enabled()==!disabled' in p.stderr and 'listed frame builds=2' in p.stdout, p.stdout + p.stderr
        broken = source.replace('if (published) p=published; else states[key]=p;', '(void)published; states[key]=p;')
        assert broken != source
        build(broken)
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
        print('overwrite publication control:', p.stdout.strip())
        assert p.returncode == 1 and 'background==demand' in p.stderr, p.stdout + p.stderr
        broken = source.replace('d.stencilAttachmentPixelFormat=r->stencil;', 'd.stencilAttachmentPixelFormat=MTLPixelFormatInvalid;')
        assert broken != source
        build(broken)
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
        print('stencil omitted control:', p.stdout.strip())
        bad_count = 4 * len(re.findall(r'\.stencil=(?!0[,}])\d+', catalogue))
        assert bad_count and p.returncode == 1 and f'bad={bad_count}' in p.stdout, p.stdout + p.stderr
        broken = source.replace('for (int i=1;i<8;++i)', 'for (int i=1;i<1;++i)')
        assert broken != source
        build(broken)
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
        assert p.returncode == 1 and 'mrt && mrt!=third' in p.stderr and 'masked && masked!=mrt' in p.stderr, p.stdout + p.stderr
        print('secondary attachments omitted: 2 identity failures (exit 1)')
        broken = source.replace('frame_scope || pthread_equal(frame_thread,pthread_self())',
                                'pthread_equal(frame_thread,pthread_self())')
        assert broken != source
        build(broken)
        p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
        print('presentation omitted control:', p.stdout.strip())
        assert p.returncode == 1 and 'pipeline counters: presentation=0 background=0' in p.stdout, p.stdout + p.stderr
    return 0


if __name__ == '__main__':
    if len(sys.argv) >= 4 and sys.argv[1] == '--beam-diag':
        baseline, *after = (beam_capture_counts(Path(arg)) for arg in sys.argv[2:])
        assert baseline['beam_surface'] > 0, 'step-1 control has no late surface builds'
        assert all(not any(result[k] for k in ('beam_surface', 'beam_other', 'lamp_pool')) for result in after)
        sys.exit(0)
    sys.exit(main())

#!/usr/bin/env python3
"""F10 public layout controls at 1080 and 2160, before -> after:
24 inaccessible / clipped / outside: 10/2/4 -> 0/0/0. 25 measured comparisons: 1/15 -> 15/15.
32 wrong placements: 65 -> 0. Full controller strip exceeded its margin 28 -> 0 times.
Actual menu tabs: sparse registry draws 4, full registry draws 14.
The forced-true helper draws 14 sparse tabs and must fail the fixture.
The renderer, keyboard/pad navigation, opening and both mouse paths run without
a game. Source dependencies: portmenu.m, settings.c, guide.m, guide_test.m.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / 'runtime'


# Public settings in their intended tabs. Use the production metadata without running
# game constructors or touching preferences. Live values are sample readouts.
def layout_fixture():
    import csv
    import re
    import json
    import os
    values = {}
    if os.getenv("F10_SAMPLE_VALUES"):
        values = json.loads(Path(os.environ["F10_SAMPLE_VALUES"]).read_text())
    files = """settings_port.c pub_discord.c pub_update.m gameplay_opts.c guide.m
    aa_setting.c alpha_to_coverage.c attrib_x360.c chasecam.c clearcoat.c controltype.c
    fe_console.c lampglow.c lighting.c pub_settings.c report_github.m reverbfade.c
    steerresp.c x360_post.m x360_textures.m x360audio.c x360copspeech.c x360nisaudio.c
    car_grip_bridge.c"""
    with (RUNTIME / 'menu_tabs_rows.tsv').open() as f:
        expected = {row['id']: row for row in csv.DictReader(f, delimiter='\t')}
    records = {}
    for filename in files.split():
        src = (RUNTIME / filename).read_text()
        for match in re.finditer(r'\.id\s*=\s*"([\w.]+)"\s*,\s*\.category\s*=\s*(SET_\w+)\s*,\s*\.order\s*=\s*(-?\d+)', src):
            key, cat, order = match.groups()
            body = src[match.end():].split('};', 1)[0].split('},\n    {.id', 1)[0]
            def field(name, pattern, default):
                m = re.search(r'\.' + name + r'\s*=\s*(' + pattern + ')', body)
                return m[1] if m else default
            kind = field('type', r'SET_\w+', 'SET_TOGGLE')
            if key not in expected and (kind != 'SET_HEADING' or key == 'cars.original_models'):
                continue
            label = field('label', r'"[^"]*"', json.dumps(key))
            helptext = field('help', r'"[^"]*"(?:\s*"[^"]*")*', 'NULL')
            helptext = re.sub(r'"\s*"', '', helptext)
            # Registration formats these two descriptions with a percentage.
            if key in ('graphics.brightness', 'controls.steering_dead_zone'):
                buf = field('help', r'\w+', '')
                fmt = src.split(f'snprintf({buf}, sizeof {buf}, ', 1)[1].split('",', 1)[0]
                helptext = json.dumps(re.sub(r'"\s*"', '', fmt[1:]) % 100)
            records[key] = cat, order, label, helptext, kind, field('hidden', r'[01]', '0'), field('restart', r'[01]', '0')
        for macro, key, cat, order, label, helptext in re.findall(
                r'^(HEAD|RTROW)\(\w+, "([\w.]+)", (SET_\w+), (-?\d+), ("[^"]*"),\s*("[^"]*")', src, re.M):
            records[key] = cat, order, label, helptext, 'SET_HEADING' if macro == 'HEAD' else 'SET_TOGGLE', '0', str(int(macro == 'RTROW'))
    assert len(expected) == 153
    assert not set(expected) - records.keys(), set(expected) - records.keys()
    output = []
    for key, (cat, order, label, helptext, kind, hidden, restart) in records.items():
        if key in expected and expected[key]['after_tab'] != '-':
            assert json.loads(label) == expected[key]['after_label'], (key, label)
        if key.startswith('help.'):
            continue
        if kind not in ('SET_HEADING', 'SET_INFO', 'SET_ACTION', 'SET_TEXT'):
            kind = 'SET_CHOICE'
        value = json.dumps(values.get(key, 'On'), ensure_ascii=False)
        output.append(f'{{.id="{key}", .category={cat}, .order={order}, .label={label}, '
                      f'.help={helptext}, .type={kind}, .choices=(const char *const[]){{{value}}}, '
                      f'.nchoices=1, .hidden={hidden}, .restart={restart}}},')
    return '\n'.join(output), '\n'.join('{"%s", "%s"},' % (key, row['after_tab']) for key, row in expected.items())


def run(base, name, source):
    work = base / name
    work.mkdir()
    for filename in ('guide_test.m', 'menu_tabs_test.m'):
        shutil.copyfile(RUNTIME / filename, work / filename)
    if name == 'layout':
        items, expected = layout_fixture()
        (work / 'items.inc').write_text(items)
        (work / 'expected.inc').write_text(expected)
        assert source.count('CTFrameDraw(fr, ctx);') == source.count('CTLineDraw(line, ctx);') == 1
        source = 'static int clipped, spill;\n' + source.replace(
            'CTFrameDraw(fr, ctx);', 'if (CTFrameGetVisibleStringRange(fr).length < (CFIndex)[NSString stringWithUTF8String:s].length) { clipped++; fprintf(stderr,"clip %.40s\\n",s); } CTFrameDraw(fr, ctx);').replace(
            'CTLineDraw(line, ctx);', 'if (px<0 || px+w>PW) { spill++; fprintf(stderr,"edge %.40s\\n",s); } CTLineDraw(line, ctx);')
    (work / 'portmenu.m').write_text(source)
    binary = work / 'tabs'
    command = ['clang', '-O1', '-g', '-Wall', '-Wextra', '-Werror',
               '-Wno-unused-function', '-fobjc-arc', '-I'+str(ROOT/'recomp'),
               '-I'+str(ROOT/'recomp/out'), '-I'+str(RUNTIME),
               str(work/'menu_tabs_test.m'), str(RUNTIME/'blackbox.c'), str(RUNTIME/'settings.c'),
               str(RUNTIME/'text_fit.c'), str(RUNTIME/'offline_stubs.c'),
               str(RUNTIME/'replay_input.c'), '-framework', 'Cocoa',
               '-framework', 'CoreText', '-framework', 'QuartzCore',
               '-framework', 'Metal', '-Wl,-dead_strip', '-o', str(binary)]
    if name == "layout": command.insert(1, "-DLAYOUT_CHECK")
    built = subprocess.run(command, capture_output=True, text=True, timeout=90)
    assert built.returncode == 0, built.stderr[-4000:]
    result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
    print(name + ': ' + result.stdout.strip())
    return result


def main():
    source = (RUNTIME / 'portmenu.m').read_text()
    good_helper = 'return rows(cat, r, 128) > 0;'
    assert source.count(good_helper) == 1
    with tempfile.TemporaryDirectory(prefix='menu-tabs-') as scratch:
        base = Path(scratch)
        layout = run(base, 'layout', source)
        assert layout.returncode == 0, layout.stderr[-3000:]
        good = run(base, 'good', source)
        assert good.returncode == 0, good.stderr[-4000:]
        broken = run(base, 'forced-true', source.replace(
            good_helper, '(void)cat; (void)r; return 1;'))
        assert broken.returncode == 1, broken.stderr[-4000:]
        assert 'sparse shown=14 expected=4' in broken.stdout, broken.stdout
    print('menu_tabs_test PASS: good=4 sparse/14 full; forced-true=14 sparse (rejected)')


if __name__ == '__main__':
    main()

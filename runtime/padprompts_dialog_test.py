#!/usr/bin/env python3
"""Resume Free Roam dialog replay with translated MW mouse processing.

Main and hook-removed control: Yes retained 0/2. Fixed: Yes retained 2/2.
Movement and click hand focus back in 2/2 cases on both paths.
"""
from pathlib import Path
import os
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]

HARNESS = r'''
#include "host.h"
#include "onscreen_keyboard.h"
#include <assert.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <strings.h>

enum {
    YES = 0x0F70E8, NO = 0x0F72C2,
    ENGINE = 0x1000, PACKAGE = 0x2000, MOUSE_STATE = 0x3000, NO_OBJECT = 0x4000,
    INTERFACE = 0x5000, VTABLE = 0x6000, HIT_TEST = 0x7000, STACK = 0x8000
};
uint8_t *G;
int diag_on;
static unsigned focus, clicks;
static int pointer_x;

void user32_hide_pointer(void) {}
void diag_event(const char *fmt, ...) { (void)fmt; }
static int have_art(void) { return 0; }
int portmenu_is_open(void) { return 0; }
uint64_t host_ticks(void) { return 0; }
void prompts_input(int pad);
void prompts_mouse_moved(float points);
int prompts_last_input(void);
void f_005B0B20(Cpu *c);

// Stub FEngGetCenter and the interface hit test for a pointer over No.
void f_00524EE0(Cpu *c) {
    assert(arg(c, 0) == NO_OBJECT);
    MF32(arg(c, 1)) = 0;
    MF32(arg(c, 2)) = 0;
    c->esp += 4;
}
void dispatch(Cpu *c, uint32_t target) {
    assert(target == HIT_TEST && arg(c, 2) == NO_OBJECT);
    c->eax = argf(c, 0) >= 300 && argf(c, 0) <= 320 && argf(c, 1) == 240;
    c->esp += 16;
}

// Replay the decoded Dialog.fng focus response for continuing hover over No.
// Count the translated left-button down/up messages independently of focus.
void f_00516C90(Cpu *c) {
    assert(arg(c, 2) == NO_OBJECT);
    switch (arg(c, 0)) {
    case 0xB30D0683u: focus = NO; break;
    case 0xF459B307u: clicks |= 1; break;
    case 0x7EABCA56u: clicks |= 2; break;
    }
    c->esp += 16;
}

static void mouse_pass(int down) {
    Cpu c = {.ecx = ENGINE, .esp = STACK};
    M32(STACK + 4) = PACKAGE;
    M32(ENGINE + 8) = pointer_x;
    M32(ENGINE + 12) = 240;
    M8(ENGINE + 0x16) = down;
    f_005B0B20(&c);
    assert(c.esp == STACK + 8);
}

static void pad_left(int dpad) {
    // Inject D-pad or stick on the same path that marks physical controller input.
    assert(!osk_pad(0, 0, 0, 0, 0, 0, 0, 0, 1, 0));
    assert(!osk_pad(0, 0, 0, 0, dpad, 0, dpad ? 0 : -.56f, 0, 1, 0));
    assert(prompts_last_input() == 1);
    // Replay the already-delivered FEPad_Left, before the guest mouse pass.
    assert(focus == NO);
    focus = YES;
}

int main(void) {
    G = calloc(1, 16 * 1024 * 1024);
    assert(G);
    M32(ENGINE + 0x108) = INTERFACE;
    M32(INTERFACE) = VTABLE;
    M32(VTABLE + 0x48) = HIT_TEST;
    M32(PACKAGE + 0x20) = 1;
    M8(PACKAGE + 0x28) = 1;
    M32(PACKAGE + 0xAC) = MOUSE_STATE;
    M32(PACKAGE + 0xB0) = 1;
    M32(MOUSE_STATE) = NO_OBJECT;

    unsigned retained = 0, restored = 0;
    for (int dpad = 1; dpad >= 0; --dpad) {
        prompts_input(0);
        focus = NO;
        pointer_x = 300;
        M32(MOUSE_STATE + 0xC) = 1; // already hovering No
        pad_left(dpad);
        mouse_pass(0);
        retained += focus == YES;
        printf("%s Left after mouse pass: %s (0x%06x)\n",
               dpad ? "D-pad" : "stick", focus == YES ? "Yes" : "No", focus);

        if (dpad) {
            pointer_x += 16;
            prompts_mouse_moved(16);
            mouse_pass(0);
            restored += prompts_last_input() == 0 && focus == NO;
        } else {
            prompts_input(0); // user32 mouse-down also hands over without movement
            mouse_pass(1);
            mouse_pass(0);
            restored += prompts_last_input() == 0 && focus == NO && clicks == 3;
        }
    }
    printf("Yes retained %u/2, mouse focus and events restored %u/2\n", retained, restored);
    free(G);
    return restored != 2 ? 2 : retained != 2;
}
'''


def function(source, symbol):
    match = re.search(r'^void ' + symbol + r'\(Cpu \*[^\n]*\) \{', source, re.M)
    assert match, symbol
    return source[match.start():source.index('\n}', match.end()) + 2] + '\n'


def main():
    # Use the original guest body across both pre- and post-hook translations.
    out = ROOT / 'recomp/out'
    translated = out / 'speed_23.c'
    if not translated.is_file():
        print('SKIP: translated MW image absent')
        return 3
    original = translated.read_text()
    symbol = 'f_005B0B20'
    original_symbol = symbol + '_orig' if f'void {symbol}_orig(' in original else symbol
    mouse = function(original, original_symbol)
    update = function(original, 'f_005B0940')
    source = (ROOT / 'runtime/padprompts.c').read_text()
    activity = source[source.index('static int env_mode'):source.index('// The game\'s own pointer')]
    hooks = (ROOT / 'recomp/hooks.txt').read_text()
    registered = bool(re.search(r'^005B0B20\s', hooks, re.M))
    assert registered == (f'void {symbol}(Cpu *c) {{' in source), 'mouse hook registration mismatch'
    hook = function(source, symbol) if registered else ''

    with tempfile.TemporaryDirectory(prefix='padprompts-dialog-') as directory:
        src = Path(directory) / 'dialog.c'
        exe = Path(directory) / 'dialog'
        variants = [('production', hook, 0)]
        if registered:
            variants.insert(0, ('hook removed', '', 1))
        for label, wrapper, expected in variants:
            name = symbol + '_orig' if wrapper else symbol
            src.write_text(HARNESS + activity + update + mouse.replace(original_symbol, name) + wrapper)
            compiled = subprocess.run([
                'clang', '-std=gnu11', '-O1', '-Wl,-dead_strip',
                '-I' + str(ROOT / 'runtime'), '-I' + str(ROOT / 'recomp'), '-I' + str(out),
                str(src), str(ROOT / 'runtime/onscreen_keyboard.c'),
                str(ROOT / 'runtime/text_fit.c'),
                '-o', str(exe),
            ], capture_output=True, text=True)
            assert compiled.returncode == 0, compiled.stderr[-3500:]
            result = subprocess.run([str(exe)], capture_output=True, text=True,
                                    env={**os.environ, 'NFS_BUTTON_PROMPTS': 'pc'})
            print(f'{label}:\n{result.stdout.strip()}')
            assert result.returncode == expected, (result.returncode, result.stderr[-1500:])
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

"""Replay the MW steering windows and slew speed with the production hooks.

Windows: an impulse lasts 150 ms (slew) and 550 ms (input mean) at 60 Hz and
at 120 Hz with the fix. The stock 120 Hz fragments drop it at 75 ms and 275 ms
and fail the lifetime check.
Slew speed: a full-lock reversal adds 35.0 ms of slew boost (mean above 1.0
times step time) at 60 Hz and at 120 Hz with the fix; stock 120 Hz adds 17.5 ms.
A stick held at 0.1 reads 1.099 at both; stock 120 Hz reads 2.172.
At 60 Hz the hooks must match the stock fragments byte for byte in CPU and
guest memory.
On at 120 Hz by default; NFS_SIMRATE_STEER=0 restores stock. Failing first: on main (default Off) the
unset-switch 120 Hz run returns (9, 9, 9, 1) instead of (18, 18, 9, 0).
"""

import hashlib
from pathlib import Path
import re
import subprocess
import tempfile

RT = Path(__file__).resolve().parent
RECOMP = RT.parent / 'recomp'
GENERATED = sorted((RECOMP / 'out').glob('speed_*.c'))
HOOKED = ('0065C5A0', '0068EC70')
FRAGMENTS = {
    '0065C5A0': '4be9ab7f2c024d72066dc88897c1c9cf971809eb76231009c229230d59efe6d3',
    '0065C540': '4701cf74c8df1ae2f9254a561efd8b7f6b232e991aebcdff62dccaef63d31094',
    '006539D0': '3392e8ed3f8ca72ff6f63d54b4b84f0d6c5414d7878cbe29bba051ca54a84d95',
    '00653D10': 'e5f5b2785aa4704ef508248806e85840d0fafcecf7c10cc98210ee9f467361bc',
    '0068EC70': '1eea444664d717c3a73118a67ed156dc2f8cc578bd496d2948bc136a19cbd89b',
    '006533B0': 'b1d0e55f416460a9a0a34a449f78a3f9f86b22848989c7c229544ae7d8f81395',
}

HARNESS = r'''
#include "host.h"
#include <stdlib.h>

enum { WINDOW = 0x1000, STACK = 0x2000, HEAP = 0x3000, CAR = 0x4000, STATE = 0x5000, GUEST_SIZE = 0x900000 };
uint8_t *G;
static uint32_t next_alloc;
static int hz;
int pacing_sim_hz(void) { return hz; }

// Keep the retail constructor and record routines. Stub their allocation and ftol calls.
void f_005D29D0(Cpu *c) {
    c->eax = next_alloc;
    next_alloc += arg(c, 0);
    if (next_alloc > HEAP + 0x1000) abort();
    c->esp += 12;
}
void f_005D0370(Cpu *c) { (void)c; abort(); }
void f_007C4B80(Cpu *c) {
    c->eax = (uint32_t)ST(0);
    x87_pop(c);
    c->esp += 4;
}

static float now;
void f_006E8DE0(Cpu *c) { // Sim::GetTime
    x87_push(c, now);
    c->esp += 4;
}

void f_0065C5A0(Cpu *c);
void f_0065C5A0_orig(Cpu *c);
void f_0068EC70(Cpu *c);
void f_0068EC70_orig(Cpu *c);
void f_0065C540(Cpu *c);
void f_006539D0(Cpu *c);
void f_00653D10(Cpu *c);
void f_006533B0(Cpu *c);

static int play(Cpu *c, uint32_t caller, void (*construct)(Cpu *)) {
    next_alloc = HEAP;
    c->cw = 0x037f;
    c->ecx = WINDOW;
    c->esp = STACK;
    MF32(0x8933D4u) = 0.5f; // Retail AverageWindow constructor rounding bias.
    M32(STACK) = caller;
    MF32(STACK + 4) = caller == 0x0069D949u ? 0.15f : 0.55f;
    MF32(STACK + 8) = 60.0f;
    construct(c);
    if (c->esp != STACK + 12) abort();

    for (int step = -hz; step <= hz; ++step) {
        c->ecx = WINDOW;
        c->esp = STACK;
        MF32(STACK + 4) = step == 0 ? 1.0f : 0.0f;
        MF32(STACK + 8) = 2.0f + (float)step / hz;
        f_00653D10(c);
        if (step == 0 && !(MF32(WINDOW + 0xC) > 0.0f)) abort();
        if (step > 0 && MF32(WINDOW + 0xC) == 0.0f) return step;
    }
    abort();
}

static void table(uint32_t at, uint32_t data, int count, float scale, const float *values) {
    M32(at) = (uint32_t)count;
    MF32(at + 0xC) = scale;
    M32(at + 0x10) = data;
    for (int i = 0; i < count; ++i) MF32(data + 4 * i) = values[i];
}

// One SuspensionRacer::CalculateSteeringSpeed call the way DoHumanSteering makes it.
static float steer(Cpu *c, void (*speed)(Cpu *), float raw, float remapped) {
    now += 1.0f / hz;
    MF32(STATE + 0x8C) = raw;
    c->ecx = CAR;
    c->esp = STACK;
    M32(STACK) = 0;
    M32(STACK + 4) = STATE;
    speed(c);
    if (c->esp != STACK + 8) abort();
    x87_pop(c);
    MF32(CAR + 0x130) = remapped;
    return MF32(CAR + 0x178);
}

// Slew boost of a full-lock reversal (microseconds) and the mean a stick held at 0.1 settles on (x1000).
static void slew(Cpu *c, void (*construct)(Cpu *), void (*speed)(Cpu *), int *boost, int *held) {
    static const float rate[] = {1.0f, 1.05f, 1.1f, 1.5f, 2.2f, 3.1f}, one[] = {1.0f, 1.0f};
    next_alloc = HEAP;
    now = 2.0f;
    c->cw = 0x037f;
    MF32(0x8933D4u) = 0.5f;
    MF32(0x89096Cu) = 1.0f;
    MF32(0x8AAD30u) = 180.0f;
    table(0x8F8F80u, 0x8FA000u, 6, 0.5f, rate);
    table(0x8F8F6Cu, 0x8FA100u, 2, 0.0f, one);
    table(0x8F8F94u, 0x8FA200u, 2, 0.0f, one);
    MF32(STATE + 0xC0) = 1.0f / hz;
    c->ecx = CAR + 0x16C;
    c->esp = STACK;
    M32(STACK) = 0x0069D949u;
    MF32(STACK + 4) = 0.15f;
    MF32(STACK + 8) = 60.0f;
    construct(c);
    double sum = 0;
    for (int step = 0; step < hz; ++step) steer(c, speed, -1.0f, -1.0f);
    for (int step = 0; step < hz; ++step) sum += (steer(c, speed, 1.0f, 1.0f) - 1.0) / hz;
    *boost = (int)(sum * 1e6 + 0.5);
    float mean = 0;
    for (int step = 0; step < 2 * hz; ++step) mean = steer(c, speed, 0.1f, 0.034f);
    *held = (int)(mean * 1000 + 0.5f);
}

int main(int argc, char **argv) {
    if (argc != 3) abort();
    hz = atoi(argv[1]);
    if (!strcmp(argv[2], "slew")) {
        uint8_t *actual = calloc(GUEST_SIZE, 1), *stock = calloc(GUEST_SIZE, 1);
        if (!actual || !stock) abort();
        Cpu current, baseline;
        memset(&current, 0, sizeof current);
        memset(&baseline, 0, sizeof baseline);
        int boost, held, stock_boost, stock_held;
        G = actual;
        slew(&current, f_0065C5A0, f_0068EC70, &boost, &held);
        G = stock;
        slew(&baseline, f_0065C5A0_orig, f_0068EC70_orig, &stock_boost, &stock_held);
        int identical = !memcmp(actual, stock, GUEST_SIZE) && !memcmp(&current, &baseline, sizeof current);
        printf("%d %d %d %d %d\n", boost, held, stock_boost, stock_held, identical);
        return 0;
    }
    uint32_t caller = (uint32_t)strtoul(argv[2], NULL, 16);
    uint8_t *actual = calloc(GUEST_SIZE, 1), *stock = calloc(GUEST_SIZE, 1);
    if (!actual || !stock) abort();
    Cpu current, baseline;
    memset(&current, 0, sizeof current);
    memset(&baseline, 0, sizeof baseline);
    G = actual;
    int actual_steps = play(&current, caller, f_0065C5A0);
    unsigned slots = M8(WINDOW + 5);
    G = stock;
    int stock_steps = play(&baseline, caller, f_0065C5A0_orig);
    int identical = !memcmp(actual, stock, GUEST_SIZE) && !memcmp(&current, &baseline, sizeof current);
    printf("%u %d %d %d\n", slots, actual_steps, stock_steps, identical);
    free(actual);
    free(stock);
}
'''


def fragment(code, address, expected):
    name = f'f_{address}'
    pattern = re.compile(rf'^void {name}(?:_orig)?\([^\n]+\) \{{\n.*?^\}}', re.M | re.S)
    body = next(found[0] for found in map(pattern.search, code) if found)
    instructions = re.findall(r'/\* ([0-9A-F]{8}: .*?) \*/', body)
    digest = hashlib.sha256('\n'.join(instructions).encode()).hexdigest()
    assert digest == expected, (name, digest)
    if address in HOOKED:
        body = re.sub(rf'^void {name}(?:_orig)?\(', f'void {name}_orig(', body)
    return body


def run(executable, hz, settings, caller='0069D949'):
    text = subprocess.check_output([str(executable), str(hz), caller],
                                   env={'PATH': '/usr/bin:/bin', **settings}, text=True)
    return tuple(map(int, text.split()))


def main():
    if not GENERATED:
        print('SKIP: translated MW AverageWindow fragments absent')
        return 3
    code = [path.read_text() for path in GENERATED]
    with tempfile.TemporaryDirectory() as tmp:
        harness, executable = Path(tmp) / 'harness.c', Path(tmp) / 'steer'
        fragments = '\n\n'.join(fragment(code, address, digest) for address, digest in FRAGMENTS.items())
        harness.write_text(HARNESS + '\n' + fragments)
        subprocess.run(['clang', '-std=c11', '-Werror', '-I', str(RT), '-I', str(RECOMP),
                        str(harness), str(RT / 'simrate_steer.c'), '-o', str(executable)], check=True)

        steer, group = 'NFS_SIMRATE_STEER', 'NFS_SIMRATE_ALL'
        native = run(executable, 60, {steer: 'on', group: 'on'})
        fixed = run(executable, 120, {steer: '1'})
        assert native == (9, 9, 9, 1), native
        assert fixed == (18, 18, 9, 0), fixed
        assert fixed[1] / 120 == native[1] / 60
        assert fixed[2] / 120 != native[1] / 60, 'stock 120 Hz unexpectedly met the lifetime check'
        assert run(executable, 120, {group: 'on'}) == fixed
        assert run(executable, 120, {group: '0', steer: 'on'}) == fixed
        for settings in ({}, {'NFS_SIMHZ_PRESET': '120'}):
            assert run(executable, 120, settings) == fixed, settings   # On by default at 120 Hz
        assert run(executable, 60, {}) == native
        for settings in ({group: 'on', steer: 'off'}, {steer: '0'}, {group: '0'}):
            assert run(executable, 120, settings) == (9, 9, 9, 1), settings
        long_native = run(executable, 60, {steer: 'on'}, '0069D92F')
        long_fixed = run(executable, 120, {steer: 'on'}, '0069D92F')
        assert long_native == (33, 33, 33, 1), long_native
        assert long_fixed == (66, 66, 33, 0), long_fixed
        assert long_fixed[2] / 120 != long_native[1] / 60, 'stock 120 Hz unexpectedly kept the input mean 550 ms'
        assert run(executable, 120, {steer: '0'}, '0069D92F') == (33, 33, 33, 1)
        assert run(executable, 120, {}, '0069D92F') == long_fixed

        slew_native = run(executable, 60, {steer: 'on'}, 'slew')
        slew_fixed = run(executable, 120, {steer: 'on'}, 'slew')
        assert slew_native == (35000, 1099, 35000, 1099, 1), slew_native
        assert slew_fixed == (35000, 1099, 17500, 2172, 0), slew_fixed
        assert slew_fixed[2:4] != slew_native[:2], 'stock 120 Hz unexpectedly matched the 60 Hz slew speed'
        assert run(executable, 120, {steer: '0'}, 'slew') == (17500, 2172, 17500, 2172, 1)
        assert run(executable, 120, {}, 'slew') == slew_fixed
        print('Steering windows: 150 and 550 ms at 60 and enabled 120 Hz, stock 120 Hz fails at 75 and 275 ms; '
              'reversal slew boost 35.0 ms at both, stock 120 Hz fails at 17.5 ms')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

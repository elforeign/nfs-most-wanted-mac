"""Execute the CPUID, MW CRT flag and inherited x87 control-word contracts.

Before/after: CX8 advertised 1 -> 0 with no emitter support. At 007C4502
both MW asin entries branch to 007C4504 before the fix and 007C4571 after
it for qNaN. Both go to 007C4504 for 0.5.

Pending inherited RC: an emitter candidate selecting x87_arith_rc from c->cw
returned 0x1.0000000000001p+0 for round-up instead of 0x1p+0. It was dropped
after the full suite rejected pinned native fragments. Device PC=24 is also
pending, with 0x40 currently returning 0x1.000001p+0 instead of 1.0.
"""

import re
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import listing
import recomp
from recomp_edges_test import build, function_body


class ArithmeticPE:
    # fldcw [eax]; call leaf; ret; leaf: fadd qword [edx]; ret
    base = 0x300000
    code = bytes.fromhex("d928 e801000000 c3 dc02 c3")

    def read(self, address, size):
        offset = address - self.base
        return self.code[offset:offset + size]


def arithmetic():
    rc = recomp.Recompiler(pe=ArithmeticPE(), functions={0x300000: 0x300008, 0x300008: 0x30000B})
    rc.calls = True
    caller, why = rc.translate(0x300000, 0x300008)
    assert caller, why
    leaf, why = rc.translate(0x300008, 0x30000B)
    assert leaf, why
    opcode, = rc.md.disasm(bytes.fromhex("0fc708"), 0x300000)
    assert opcode.mnemonic == "cmpxchg8b"
    try:
        rc.insn(opcode, 0x300000, 0x300003)
    except recomp.Unsupported:
        cx8_supported = 0
    else:
        cx8_supported = 1
    return caller + "\n" + leaf, cx8_supported


def mw_asin():
    if not Path(recomp.EXE).is_file():
        return None
    starts = sorted(addr for addr, _ in listing.read_starts())
    limits = dict(zip(starts, starts[1:]))
    rc = recomp.Recompiler(functions=limits)
    rc.calls = True
    bodies = []
    for address in (0x7C44E0, 0x7C44F4, 0x7C44FD, 0x7CE405, 0x7CE448):
        code, why = rc.translate(address, limits[address])
        assert code, why
        bodies.append(code)
    # Record the first instruction on either edge of the actual guest branch.
    # The observer returns before the unrelated CRT math/error callbacks.
    for address in (0x7C4504, 0x7C4571):
        marker = f"    /* {address:08X}: "
        assert bodies[2].count(marker) == 1, marker
        bodies[2] = bodies[2].replace(marker, f"    edge = 0x{address:08X}; return;\n" + marker)
    source = "\n".join(bodies)
    definitions = set(re.findall(r"^void (f_[A-F0-9]+)\(", source, re.M))
    calls = set(re.findall(r"\b(f_[A-F0-9]+)\(c\)", source))
    declarations = [f"void {fn}(Cpu *c);" for fn in sorted(definitions)]
    stubs = [f"void {fn}(Cpu *c) {{ abort(); }}" for fn in sorted(calls - definitions)]
    return "\n".join(declarations + stubs + [source])


HARNESS = r"""
static uint8_t memory[0x1000];
uint8_t *G = memory;
void untranslated(Cpu *c, uint32_t addr) { abort(); }

static double add(Cpu *c, uint16_t cw, double delta) {
    c->esp = 0x800;
    c->eax = 0x100;
    c->edx = 0x200;
    M16(c->eax) = cw;
    MF64(c->edx) = delta;
    ST(0) = 1.0;
    f_00300000(c);
    return ST(0);
}

#if HAS_MW
static int asin_edge(void (*entry)(Cpu *), const char *name, double x, uint32_t expected) {
    Cpu cpu = {.esp = 0x800, .cw = 0x027f}, *c = &cpu;
    ST(0) = x;
    MF64(c->esp + 4) = x;
    edge = 0;
    entry(c);
    printf("MW %s %s: 007C4502 -> %08X (expected %08X) %s\n",
           name, isnan(x) ? "qNaN" : "0.5", edge, expected, edge == expected ? "PASS" : "FAIL");
    return edge != expected;
}
#endif

int main(void) {
    Cpu cpu = {.eax = 1}, *c = &cpu;
    host_cpuid(c);
    unsigned advertised = (c->edx >> 8) & 1;
    int failed = advertised && !CX8_SUPPORTED;
    printf("CX8: advertised=%u emitter=%u %s\n", advertised, CX8_SUPPORTED, failed ? "FAIL" : "PASS");

#if HAS_MW
    failed |= asin_edge(f_007C44E0, "__CIasin", NAN, 0x007C4571);
    failed |= asin_edge(f_007C44E0, "__CIasin", 0.5, 0x007C4504);
    failed |= asin_edge(f_007C44F4, "asin", NAN, 0x007C4571);
    failed |= asin_edge(f_007C44F4, "asin", 0.5, 0x007C4504);
#else
    puts("SKIP: MW asin needs the supported speed.exe");
#endif

    double up = add(c, 0x0a7f, 0x1p-53);
    double nearest = add(c, 0x027f, 0x1p-53);
    int nearest_ok = nearest == 1.0 && c->cw == 0x027f;
    int inherited_ok = up == 0x1.0000000000001p+0 && nearest_ok;
    int local_only = up == 1.0 && nearest_ok;
    printf("Inherited RC pending: up=%a nearest=%a %s\n",
           up, nearest, inherited_ok ? "XPASS" : local_only ? "XFAIL" : "FAIL");
    failed |= !local_only;

    c->cw = 0x027f;
    uint16_t device = device_cw(c, 0x40);
    double device_sum = add(c, device, 0x1p-24);
    c->cw = 0x027f;
    uint16_t preserved = device_cw(c, 0x42);
    double preserved_sum = add(c, preserved, 0x1p-24);
    int pc24 = (device & 0x0300) == 0 && device_sum == 1.0;
    int pc53 = device == 0x027f && device_sum == 0x1.000001p+0;
    int preserve_ok = preserved == 0x027f && preserved_sum == 0x1.000001p+0;
    printf("Device PC=24 pending: 0x40 CW=%04x sum=%a %s, 0x42 CW=%04x sum=%a %s\n",
           device, device_sum, pc24 ? "XPASS" : pc53 ? "XFAIL" : "FAIL",
           preserved, preserved_sum, preserve_ok ? "PASS" : "FAIL");
    failed |= !pc53 || !preserve_ok;
    if (failed) return 1;
    return HAS_MW ? 0 : 3;
}
"""


def main():
    runtime = HERE.parent / "runtime"
    cpuid = function_body((runtime / "boot.c").read_text(), "host_cpuid")
    d3d9 = (runtime / "d3d9.m").read_text()
    create_device = d3d9.split("static int d_CreateDevice(Cpu *c) {", 1)[1].split("\n}", 1)[0]
    policy, = re.findall(r"^    if \(!\(dev\.behavior & 2\)\).*c->cw.*;$", create_device, re.M)
    arithmetic_code, cx8 = arithmetic()
    asin_code = mw_asin()
    source = "\n".join((
        '#include "runtime.h"',
        '#include <stdio.h>',
        '#include <stdlib.h>',
        f'#define HAS_MW {int(asin_code is not None)}',
        f'#define CX8_SUPPORTED {cx8}',
        'static uint32_t edge;',
        cpuid,
        'static uint16_t device_cw(Cpu *c, unsigned behavior) {',
        '    struct { unsigned behavior; } dev = {behavior};',
        policy,
        '    return c->cw;',
        '}',
        'void f_00300008(Cpu *c);',
        arithmetic_code,
        asin_code or "",
        HARNESS,
    ))
    with tempfile.TemporaryDirectory(prefix="recomp-contract-") as scratch:
        exe = build(Path(scratch), "contract", source, HERE)
        return subprocess.run([str(exe)]).returncode


if __name__ == "__main__":
    sys.exit(main())

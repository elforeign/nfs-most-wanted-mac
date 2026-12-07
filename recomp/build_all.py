"""Translate every function of speed.exe to C and compile it for arm64 (one static library).

    tools/.venv/bin/python port/recomp/build_all.py [--jobs N] [--exe path/to/speed.exe]

Inputs: the exe (only the PC v1.3 code, checked by a code fingerprint: exe_fingerprint.py), its .text disassembled with capstone (listing.py) and the
committed function manifest functions_v13.tsv. RECOMP_LISTING=ghidra uses a Ghidra/objdump listing of the exe (developer tooling, not in a public checkout)
instead (same output; kept one release for A/B).

Output in port/recomp/out/: speed_NN.c (chunks), funcs.h (prototypes), table.c (guest address -> function, for
dispatch, and the code fingerprint of speed.exe), speed.a, and report.txt. Functions the translator can't handle yet become stubs that call
untranslated(c, address), so the library links completely.

If present, the separately fingerprinted server.dll beside speed.exe (override:
--server-dll / $NFS_SERVER_DLL) builds to out/server/server.a with private tables.
Absent DLLs skip cleanly; --skip-server disables this optional build entirely.
"""
import argparse
import re
import collections
import concurrent.futures
import os
import subprocess
import sys
from pathlib import Path

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import listing  # noqa: E402
import recomp  # noqa: E402
import build_inputs  # noqa: E402
from traffic_detail import traffic_detail_lod
import hook_coverage  # noqa: E402
from car_render_diag import car_render_diagnostics  # noqa: E402
from difftest import load_functions  # noqa: E402

OUT = os.path.join(HERE, "out")
CHUNK = 800


PADDING = {("nop", ""), ("int3", "")}


def breaker_diagnostic_bodies(bodies):
    """Diagnostic-only copies; off executes the unmodified translated body.

    Sites live beside their read-only observers. Fail closed if translation no
    longer contains a site. No observer calls are added to the original bodies.
    """
    source = (Path(HERE).parent / 'runtime/breaker_diag.c').read_text()
    sites = re.findall(r'case 0x([0-9A-F]{8}):', source)
    result = []
    for addr, name, code in bodies:
        if addr not in (0x00640F00, 0x006F51F0):
            continue
        clone = code.replace(f'void f_{addr:08X}(Cpu *restrict c)',
                             f'static void breaker_{addr:08X}(Cpu *restrict c)', 1)
        for site in sites:
            if not addr <= int(site, 16) < addr + 0x600:
                continue
            needle = f'    /* {site}:'
            if clone.count(needle) != 1:
                raise ValueError(f'breaker diagnostic site missing: {site}')
            clone = clone.replace(needle, f'    breaker_observe(c, 0x{site});\n' + needle)
        result.append(clone)
    if len(result) != 2:
        raise ValueError('breaker diagnostic bodies missing')
    return '\n'.join(result)


def g4_diagnostic_bodies(bodies):
    """Clone only the MW mixer call chain. The retail blocks contain no probes."""
    sites = {
        0x00822990: {0x008229AF: 'g4_voice_return(c, 1);',
                     0x00822B2E: 'g4_live_restore(c);'},
        0x00823104: {},
        0x00823151: {0x00823151: 'g4_mix_start(c);',
                     0x008231D0: 'g4_ramp_due(c);',
                     0x00823205: 'g4_voice_return(c, 0);',
                     0x00823291: 'g4_live_restore(c);',
                     0x00823317: 'headphone_render(M32(c->ebp + 12));'},
        0x008233BC: {0x00823485: 'g4_chunk_pcm(c, c->ebx, M32(c->esp + 16));',
                     0x008234DC: 'g4_chunk_end(c, M32(c->esp + 4));'},
        0x00820DA3: {0x00820EBA: 'g4_wet_accumulate(c, 1);',
                     0x00820EEF: 'g4_wet_accumulate(c, 0);',
                     0x00820F60: 'g4_wet_accumulate(c, 1);',
                     0x00820F97: 'g4_wet_accumulate(c, 0);'},
        0x0082049E: {},
        0x0081A86B: {0x0081A8AF: 'g4_aems_create(c->edi, c->ecx);'},
        0x0081F98A: {},
    }
    clones = []
    for addr, _, code in bodies:
        if addr not in sites:
            continue
        for site, call in sites[addr].items():
            marker = f'    /* {site:08X}: '
            if code.count(marker) != 1:
                raise ValueError(f'G4 render site missing: {site:08X}')
            code = code.replace(marker, f'    {call}\n' + marker)
        if addr == 0x0081F98A:
            marker = 'M32(c->esp) = 0x0081F9ADu; dispatch(c, t);'
            assert code.count(marker) == 1
            code = code.replace(marker, marker.replace('dispatch(c, t)', 'g4_aems_dispatch(c, t)'))
        for target in sites:
            code = code.replace(f'f_{target:08X}(', f'g4_{target:08X}(')
        clones.append('static ' + code)
    if len(clones) != len(sites):
        raise ValueError('G4 mixer function missing')
    declarations = [f'static void g4_{addr:08X}(Cpu *c);' for addr in sites]
    return '\n'.join(declarations + clones)


def plausible_start(t, starts, ends):
    """A real function start: an instruction boundary that ordinary code doesn't fall into. Walks back over
    padding (int3, nop, lea r,[r+0], mov edi,edi) to the last real instruction, which must end control flow."""
    if t not in starts:
        return False
    at, k = t, 0
    while k < 32:
        prev = ends.get(at)
        if prev is None:
            return True                       # data or alignment bytes before it
        a, kind = prev
        if kind == "pad":
            at, k = a, k + 1
            continue
        return kind == "end"
    return True


def add_data_referenced(funcs):
    """Function starts Ghidra missed: code addresses stored in data (static-initializer tables, vtables,
    callbacks). Taken when the pointer targets .text at a 16-byte boundary or right after padding/ret."""
    pe = recomp.PE()
    known = {a for a, _, _ in funcs}
    text_lo, text_hi = 0x401000, 0x401000 + 0x48E2A5
    extra = set()
    lst = listing.load(pe)
    starts, ends = lst.starts, lst.ends
    rejected = 0
    for name, rva, size in recomp.exe_fingerprint.REGIONS:
        if name == '.text':
            continue
        # Scan exactly the loaded, fingerprinted bytes, including zero fill.
        # Raw-section padding and section names are not translation inputs.
        _, sections = recomp.exe_fingerprint._parse(pe.data)
        blob = recomp.exe_fingerprint._region(pe.data, sections, rva, size)
        for k in range(0, len(blob) - 3, 4):
            t = int.from_bytes(blob[k:k + 4], "little")
            if text_lo <= t < text_hi and t not in known:
                prev = pe.read(t - 1, 1)
                before = pe.read(t - 5, 5)
                after_jmp_ret = before[0] == 0xE9 or before[3] == 0xEB or before[2] == 0xC2   # jmp rel32/rel8, ret n
                if t % 16 == 0 or prev in (b"\xcc", b"\xc3", b"\x90") or after_jmp_ret:
                    if plausible_start(t, starts, ends):
                        extra.add(t)
                    else:
                        rejected += 1
    # Every entry of the CRT initializer tables (`push end; push start; call __initterm`): C++ static
    # constructors and atexit registrations, which often sit right after a jmp thunk where the heuristic misses.
    names = {a: n for a, _, n in funcs}
    initterm = {a for a, n in names.items() if "initterm" in n}
    text = pe.read(text_lo, text_hi - text_lo)
    n_init = 0
    for k in range(len(text) - 15):
        if text[k] == 0x68 and text[k + 5] == 0x68 and text[k + 10] == 0xE8:
            call_at = text_lo + k + 10
            tgt = (call_at + 5 + int.from_bytes(text[k + 11:k + 15], "little", signed=True)) & 0xFFFFFFFF
            if tgt not in initterm:
                continue
            end, start = int.from_bytes(text[k + 1:k + 5], "little"), int.from_bytes(text[k + 6:k + 10], "little")
            for a in range(start, end, 4):
                t = int.from_bytes(pe.read(a, 4) or b"\0\0\0\0", "little")
                if text_lo <= t < text_hi and t not in known:
                    extra.add(t)
                    n_init += 1
    print(f"initializer-table entries added: {n_init}")
    # Code addresses used as immediates in code (push offset callback / mov reg, offset): callbacks registered at
    # run time. Taken at the same plausible starts as data pointers.
    n_imm = 0
    for t in lst.imms:
        if text_lo <= t < text_hi and t not in known and t not in extra:
            prev = pe.read(t - 1, 1)
            before = pe.read(t - 5, 5)
            if t % 16 == 0 or prev in (b"\xcc", b"\xc3", b"\x90") or before[2] == 0xC2:
                if plausible_start(t, starts, ends):
                    extra.add(t)
                    n_imm += 1
                else:
                    rejected += 1
    print(f"code-immediate starts added: {n_imm}; candidates rejected (code falls into them): {rejected}")
    starts = sorted([(a, n) for a, _, n in funcs] + [(t, f"data_ref_{t:08X}") for t in extra])
    out = []
    for k, (a, n) in enumerate(starts):
        nxt = starts[k + 1][0] if k + 1 < len(starts) else text_hi
        out.append((a, min(nxt, text_hi), n))
    print(f"added {len(extra)} function starts referenced from data")
    return out


def load_hooks():
    """hooks.txt: guest functions the runtime replaces (address, then a comment naming the owner)."""
    hooks = {}
    for line in open(os.path.join(HERE, "hooks.txt"), encoding="utf-8"):
        line = line.split("#", 1)[0].strip()
        if line:
            a, _, why = line.partition(" ")
            hooks[int(a, 16)] = why.strip()
    return hooks


def water_reflection_gates(addr, code):
    """R18: gate-only reads; never fake Rain.wetness for the rest of the frame.

    These tests are inline, so a whole-function hooks.txt wrapper cannot isolate
    them. Assert the exact instruction/operand to fail closed on translator drift.
    """
    sites = {
        0x006BFDD0: ((0x006BFED6, 'level', None), (0x006BFEE6, 'wetness', 'eax')),
        0x006DE300: ((0x006DE3FA, 'level', None), (0x006DE4E4, 'level', None),
                     (0x006DE4F7, 'wetness', 'edx'), (0x006DE59F, 'wetness', 'edx')),
    }
    for site, kind, reg in sites.get(addr, ()):
        marker = f'    /* {site:08X}: '
        assert code.count(marker) == 1, f'water gate instruction missing: {site:08X}'
        start = code.index(marker)
        end = code.find('    /* ', start + len(marker))
        assert end >= 0
        block = code[start:end]
        if kind == 'level':
            old = 'M32((uint32_t)(0x9017D4u))'
            new = 'x360_water_reflection_level()'
        else:
            old = f'MF32((uint32_t)(c->{reg} + 0x36A0u))'
            new = f'x360_water_reflection_wetness(0x{site:08X}u, {old})'
        assert block.count(old) == 1, f'water gate operand changed: {site:08X}'
        code = code[:start] + block.replace(old, new, 1) + code[end:]
    return code


def split_shadow_operands(addr, code):
    """Per-view operand aliases and current-fit shadow caster culling.

    Assert instruction text as well as operand: a changed decoder must fail closed.
    """
    sites = {
        0x006C5B80: ((0x006C5BD5, 'cmp dword ptr [edx + 4], 1',
                     'M32((uint32_t)(c->edx + 0x4u))', 'split_shadow_id(c->edx)'),),
        0x006C7030: ((0x006C715F, 'cmp dword ptr [edx + 4], 1',
                     'M32((uint32_t)(c->edx + 0x4u))', 'split_shadow_id(c->edx)'),
                    (0x006C71D7, 'mov eax, dword ptr [0x919650]',
                     'M32((uint32_t)(0x919650u))', 'split_shadow_player_plat()')),
        0x006D6AA0: ((0x006D6B68, 'cmp dword ptr [ecx + 4], 1',
                     'M32((uint32_t)(c->ecx + 0x4u))', 'split_shadow_id(c->ecx)'),),
        # Queue insertion and submission must retain the source's shadow
        # technique too; otherwise P2's car shader is forced back to level 0.
        0x006E0200: ((0x006E0289, 'cmp dword ptr [edx + 4], 1',
                     'M32((uint32_t)(c->edx + 0x4u))', 'split_shadow_id(c->edx)'),),
        0x006E0770: ((0x006E089F, 'cmp dword ptr [edx + 4], 1',
                     'M32((uint32_t)(c->edx + 0x4u))', 'split_shadow_id(c->edx)'),),
        0x006E0AB0: ((0x006E0BED, 'cmp dword ptr [edx + 4], 1',
                     'M32((uint32_t)(c->edx + 0x4u))', 'split_shadow_id(c->edx)'),),
        0x0074E160: ((0x0074E812, 'cmp dword ptr [edi + 4], 1',
                     'M32((uint32_t)(c->edi + 0x4u))', 'split_shadow_id(c->edi)'),),
        0x006C83D0: ((0x006C83DE, 'mov ecx, dword ptr [0x9196b8]',
                     'M32((uint32_t)(0x9196B8u))', 'split_shadow_rain()'),),
        0x00731870: ((0x007318AA, 'mov eax, dword ptr [eax + 0x919620]',
                     'M32((uint32_t)(c->eax + 0x919620u))',
                     'split_shadow_section_camera(M32((uint32_t)(c->eax + 0x919620u)))'),),
        0x006E44C0: ((0x006E50C8, 'mov eax, dword ptr [0x982c08]',
                     '    c->eax =', '    x360_shadow_casters(c, M32(c->ebp + 0xCu), c->ebx);\n    c->eax ='),),
    }
    for site, instruction, old, new in sites.get(addr, ()):
        marker = f'    /* {site:08X}: {instruction} */'
        assert code.count(marker) == 1, f'split shadow instruction changed: {site:08X}'
        start = code.index(marker)
        end = code.find('    /* ', start + len(marker))
        assert end >= 0
        block = code[start:end]
        assert block.count(old) == 1, f'split shadow operand changed: {site:08X}'
        code = code[:start] + block.replace(old, new, 1) + code[end:]
    return code


def split_fx_operands(addr, code):
    """Only effects' source operands; real eView IDs and global view mode stay intact."""
    sites = {
        0x00505380: ((0x005056BB, 'call 0x410d40',
                     'f_00410D40(c);', 'f_00410D40(c); c->eax = split_fx_player(c->eax);'),),
        0x00744E20: ((0x00744EFF, 'mov eax, dword ptr [eax + 4]',
                     'M32((uint32_t)(c->eax + 0x4u))', 'split_fx_flare_step(c->eax, c->edi)'),),
        0x00758100: (
            (0x00758203, 'fmul dword ptr [esp + 0xc]',
             'MF32((uint32_t)(c->esp + 0xCu))', 'split_fx_rain_dt(MF32((uint32_t)(c->esp + 0xCu)))'),
            (0x0075838E, 'fmul dword ptr [0x890f14]',
             'MF32((uint32_t)(0x890F14u))', 'split_fx_rain_scale(MF32((uint32_t)(0x890F14u)))'),
            # Paused rain compensates for the old /8. Full-quality split must not multiply it by 8.
            (0x007581B4, 'fmul dword ptr [0x8b2f28]',
             'MF32((uint32_t)(0x8B2F28u))', 'split_fx_rain_scale(MF32((uint32_t)(0x8B2F28u)))'),
        ),
        0x0073CDB0: ((0x0073CE3B, 'mov eax, 0xa',
                      '(uint32_t)0xAu', 'split_fx_drop_count(10)'),),
        0x00507770: (
            (0x005077FD, 'mov eax, dword ptr [0x9196b8]',
             'M32((uint32_t)(0x9196B8u))', 'M32(split_fx_view(0x00919650u) + 0x68)'),
            (0x00507820, 'push 0x919650', '0x919650u', 'split_fx_view(0x00919650u)'),
        ),
        0x006BE940: (
            (0x006BE9AC, 'fimul dword ptr [0x982be4]',
             'M32((uint32_t)(0x982BE4u))', 'split_fx_dimension(M32((uint32_t)(0x982BE4u)), 0)'),
            (0x006BE9C4, 'fimul dword ptr [0x982be8]',
             'M32((uint32_t)(0x982BE8u))', 'split_fx_dimension(M32((uint32_t)(0x982BE8u)), 1)'),
        ),
        0x006D04E0: (
            (0x006D0577, 'fild dword ptr [0x982be4]',
             'M32((uint32_t)(0x982BE4u))', 'split_fx_dimension(M32((uint32_t)(0x982BE4u)), 0)'),
            (0x006D058B, 'fild dword ptr [0x982be8]',
             'M32((uint32_t)(0x982BE8u))', 'split_fx_dimension(M32((uint32_t)(0x982BE8u)), 1)'),
        ),
    }
    for site, instruction, old, new in sites.get(addr, ()):
        marker = f'    /* {site:08X}: {instruction} */'
        assert code.count(marker) == 1, f'split effects instruction changed: {site:08X}'
        start = code.index(marker)
        end = code.find('    /* ', start + len(marker))
        assert end >= 0
        block = code[start:end]
        assert block.count(old) == 1, f'split effects operand changed: {site:08X}'
        code = code[:start] + block.replace(old, new, 1) + code[end:]
    return code


def split_capture_operands(addr, code):
    """Only the capture source operands change; unscoped addresses remain byte-identical.

    UpdateEnvironmentMapCameras selects a mover and an eye; UpdateCameras
    separately copies the basis, and DoCulling separately tests road wetness.
    Keep all four sources tied to the same scope without falsifying any view ID.
    """
    sites = {
        0x00756060: ((0x00756069, 'mov eax, dword ptr [0x919694]',
                      'M32((uint32_t)(0x919694u))', 'M32(split_capture_address(0x00919694u))'),
                     (0x0075606E, 'cmp eax, 0x919694', '(uint32_t)0x919694u', 'split_capture_address(0x00919694u)'),
                     (0x00756080, 'cmp eax, 0x919694', '(uint32_t)0x919694u', 'split_capture_address(0x00919694u)'),
                     (0x007560B9, 'mov ecx, dword ptr [0x919690]',
                      'M32((uint32_t)(0x919690u))', 'M32(split_capture_address(0x00919690u))'),
                     (0x00756159, 'call 0x425200', 'f_00425200(c);',
                      'f_00425200(c); c->eax = split_capture_player(c->eax);')),
        0x006DA350: ((0x006DA590, 'mov esi, dword ptr [0x919690]',
                      'M32((uint32_t)(0x919690u))', 'M32(split_capture_address(0x00919690u))'),),
        0x006BFDD0: ((0x006BFEE1, 'mov eax, dword ptr [0x9196b8]',
                      'M32((uint32_t)(0x9196B8u))', 'M32(split_capture_address(0x009196B8u))'),),
    }
    for site, instruction, old, new in sites.get(addr, ()):
        marker = f'    /* {site:08X}: {instruction} */'
        assert code.count(marker) == 1, f'split capture instruction changed: {site:08X}'
        start = code.index(marker)
        end = code.find('    /* ', start + len(marker))
        assert end >= 0
        block = code[start:end]
        assert block.count(old) == 1, f'split capture operand changed: {site:08X}'
        code = code[:start] + block.replace(old, new, 1) + code[end:]
    return code


def main():
    global OUT
    ap = argparse.ArgumentParser()
    ap.add_argument("--jobs", type=int, default=os.cpu_count())
    ap.add_argument("--exe", "--game-exe", dest="exe", help="speed.exe (default: $NFS_SPEED_EXE)")
    ap.add_argument("--generate-only", action="store_true", help="emit portable speed C/headers/report; no compiler, archive or server build")
    ap.add_argument("--output", type=Path, help="generation output directory (requires --generate-only)")
    ap.add_argument("--server-dll", help="optional server.dll (default: $NFS_SERVER_DLL, else beside speed.exe)")
    ap.add_argument("--skip-server", action="store_true", help="build speed.exe only")
    ap.add_argument("--if-stale", action="store_true", help="reuse outputs only when all production input bytes match")
    args = ap.parse_args()
    if args.output:
        if not args.generate_only:
            ap.error('--output requires --generate-only')
        OUT = str(args.output.resolve())
    if args.generate_only and args.if_stale:
        ap.error('--generate-only does not use the native build cache')
    if args.exe:
        recomp.EXE = args.exe
    os.makedirs(OUT, exist_ok=True)
    fingerprint = None if args.generate_only else build_inputs.recomp_key(
        exe=recomp.EXE, server=args.server_dll, skip_server=args.skip_server)
    stamp = Path(OUT) / 'build-inputs.json'
    if args.if_stale and build_inputs.fresh(stamp, fingerprint, build_inputs.outputs()):
        print('recompiler: production inputs and outputs unchanged')
        return
    if not args.generate_only:
        stamp.unlink(missing_ok=True)
    funcs = add_data_referenced(load_functions())
    pe = recomp.PE()
    build_image(funcs, pe, OUT, "speed", jobs=args.jobs, generate_only=args.generate_only)
    if args.generate_only:
        return
    if not args.skip_server:
        import server_module
        server_path = (args.server_dll or os.environ.get("NFS_SERVER_DLL") or
                       os.path.join(os.path.dirname(recomp.EXE), "server.dll"))
        server_module.build(server_path, args.jobs, speed_pe=pe)
    build_inputs.record(stamp, fingerprint, build_inputs.outputs())


def build_image(funcs, pe, out, prefix, *, jobs=None, mw_patches=True, compile=True,
                generate_only=False, hook_registry=None, game=None):
    """Shared chunk/table/archive pipeline. Private images supply their own PE and starts.

    MW defaults, hooks, fingerprints and emitted bytes are unchanged. Private callers
    must choose an ignored output directory and explicitly disable MW-specific patches.
    Carbon also selects game="carbon" to emit its PE-derived region identity.
    """
    os.makedirs(out, exist_ok=True)
    # A failed translation, compiler launch or archive must never leave an older
    # library looking like the output of this invocation.
    lib = os.path.join(out, prefix + ".a")
    if not generate_only and os.path.exists(lib):
        os.remove(lib)
    private = {}
    if not mw_patches and hook_registry is not None:
        import private_hooks
        private = private_hooks.load_registry(pe, funcs, hook_registry)
    rc = recomp.Recompiler(pe=pe, functions={a: l for a, l, _ in funcs},
                          mw_patches=mw_patches, import_thunks=not mw_patches)
    rc.calls = True
    bodies, reasons, insns = [], collections.Counter(), 0
    for a, limit, name in funcs:
        code, why = rc.translate(a, limit)
        if code is None:
            reasons[why] += 1
            code = (f"void f_{a:08X}(Cpu *c) {{ untranslated(c, 0x{a:08X}u); }} /* {name}: {why} */")
        else:
            insns += code.count("\n    /* ")
        bodies.append((a, name, code))
    if mw_patches:
        (Path(out) / "breaker_diag.inc").write_text(breaker_diagnostic_bodies(bodies))
        (Path(out) / "g4_capture.inc").write_text(g4_diagnostic_bodies(bodies))
    hooks = load_hooks() if mw_patches else {}
    for k, (a, name, code) in enumerate(bodies):
        if mw_patches:
            code = water_reflection_gates(a, code)
            code = split_shadow_operands(a, code)
            code = split_capture_operands(a, code)
            code = split_fx_operands(a, code)
            code = traffic_detail_lod(a, code)
            code = car_render_diagnostics(a, code)
        bodies[k] = (a, name, code)
        if a in hooks:
            # The runtime replaces this function: the translated body becomes f_X_orig, and f_X a weak wrapper that a
            # strong f_X in the runtime overrides (weak functions aren't inlined, so every caller reaches the hook).
            code = code.replace(f"void f_{a:08X}(Cpu *restrict c) {{", f"void f_{a:08X}_orig(Cpu *restrict c) {{", 1)
            code += f"\n__attribute__((weak)) void f_{a:08X}(Cpu *c) {{ f_{a:08X}_orig(c); }}"
            if mw_patches and a == 0x006AA020:
                # Select the recorded wheel loop once per suspension update.
                # The stock loop keeps its direct call to Tire::UpdateFree.
                original, wrapper = code.rsplit("\n", 1)
                assert original.count("f_0068E370(c);") == 1
                recorded = original.replace(
                    "void f_006AA020_orig(Cpu *restrict c)",
                    "void mw_recorded_wheel_forces(Cpu *restrict c, void (*update_free)(Cpu *))", 1
                ).replace("f_0068E370(c);", "update_free(c);")
                code = "\n".join((original, wrapper, recorded))
            bodies[k] = (a, name, code)
        if a in private:
            bodies[k] = (a, name, private_hooks.wrap(a, code, private[a]))
    with open(os.path.join(out, "funcs.h"), "w", newline="\n", encoding="utf-8") as h:
        h.write('#pragma once\n#include "runtime.h"\nvoid untranslated(Cpu *c, uint32_t addr);\n')
        h.write('int traffic_detail_on(void);\n')
        h.write('extern int diag_on;\nvoid diag_car_observe(Cpu *c, uint32_t site);\nvoid diag_car_reject(uint32_t site);\n')
        h.write('uint32_t x360_water_reflection_level(void);\nfloat x360_water_reflection_wetness(uint32_t site, float wetness);\n')
        h.write('uint32_t split_capture_address(uint32_t original);\nuint32_t split_capture_player(uint32_t original);\n')
        h.write('uint32_t split_fx_view(uint32_t original);\nuint32_t split_fx_player(uint32_t original);\n'
                'uint32_t split_fx_flare_step(uint32_t view, uint32_t car);\n'
                'uint32_t split_fx_dimension(uint32_t original, unsigned axis);\n'
                'double split_fx_rain_dt(double dt);\nfloat split_fx_rain_scale(float original);\n'
                'uint32_t split_fx_drop_count(uint32_t original);\n')
        h.write('uint32_t split_shadow_id(uint32_t object);\nuint32_t split_shadow_player_plat(void);\n'
                'uint32_t split_shadow_rain(void);\nuint32_t split_shadow_section_camera(uint32_t original);\n'
                'void x360_shadow_casters(Cpu *c, uint32_t cull, uint32_t light_view);\n')
        h.writelines(f"void f_{a:08X}(Cpu *c);\n" for a, _, _ in bodies)
        h.writelines(f"void f_{a:08X}_orig(Cpu *c);   /* hooked: {hooks[a]} */\n" for a, _, _ in bodies if a in hooks)
        if private:
            h.write(private_hooks.declarations(private))
    with open(os.path.join(out, "table.c"), "w", newline="\n", encoding="utf-8") as t:
        t.write('#include "funcs.h"\n')
        t.write("const uint32_t guest_func_addr[] = {" + ",".join(f"0x{a:08X}u" for a, _, _ in bodies) + "};\n")
        t.write("void (*const guest_func_ptr[])(Cpu *) = {" + ",".join(f"f_{a:08X}" for a, _, _ in bodies) + "};\n")
        t.write(f"const unsigned guest_func_count = {len(bodies)};\n")
        # The runtime only loads an executable with the code these functions were translated from (the game folder
        # check): the code fingerprint and its per-region digests (to name the region that differs), see
        # exe_fingerprint.py. speed_exe_sha256 is the owner's whole-file hash, still accepted as an alias.
        fp = recomp.exe_fingerprint
        if mw_patches or game == "carbon":
            t.write(fp.table_constants(pe.data, game="mw" if mw_patches else game))
        else:
            t.write(f'const char speed_exe_fingerprint[] = "{rc.pe.fingerprint}";\n')
            t.write('const char speed_exe_region_sha256[4][65] = {"","","",""};\n')
            t.write(f'const char speed_exe_sha256[] = "{pe.sha256}";\n')
    files = []
    for k in range(0, len(bodies), CHUNK):
        path = os.path.join(out, f"{prefix}_{k // CHUNK:02d}.c")
        with open(path, "w", newline="\n", encoding="utf-8") as f:
            f.write('#include "funcs.h"\n\n')
            f.write("\n\n".join(code for _, _, code in bodies[k:k + CHUNK]))
        files.append(path)
    files.append(os.path.join(out, "table.c"))
    if mw_patches:
        rows = hook_coverage.generate(out)
        print(f'coverage: {len(rows)} hooks/inline dependencies checked for mac and windows')

    if not compile and not generate_only:
        return {"functions": len(funcs), "translated": len(funcs) - sum(reasons.values()), "insns": insns}

    def compile_one(path):
        obj = path[:-2] + ".o"
        r = subprocess.run(["clang", "-c"] + recomp.CFLAGS + ([] if mw_patches else ["-frounding-math"]) + os.environ.get("RECOMP_CFLAGS", "").split() + ["-I", HERE, "-I", out, path, "-o", obj],
                           capture_output=True, text=True)
        if not mw_patches:
            with open(path + ".log", "w") as log:
                log.write(r.stdout + r.stderr)
        return path, obj, r.returncode, r.stderr[-2000:] if mw_patches else r.stderr

    objs, errors = [], []
    if not generate_only:
        with concurrent.futures.ThreadPoolExecutor(jobs) as ex:
            for path, obj, rc_, err in ex.map(compile_one, files):
                (objs if rc_ == 0 else errors).append(obj if rc_ == 0 else (path, err))
    if not generate_only and not errors:
        pending = lib + ".new"
        try:
            if os.path.exists(pending):
                os.remove(pending)
            subprocess.run(["ar", "rcs", pending] + objs, check=True)
            os.replace(pending, lib)
        finally:
            if os.path.exists(pending):
                os.remove(pending)
    translated = len(funcs) - sum(reasons.values())
    rep = [f"functions: {len(funcs)}, translated: {translated} ({100 * translated / len(funcs):.1f} %), "
           f"stubbed: {sum(reasons.values())}",
           f"instructions translated: {insns}",
           f"C files: {len(files)}, compile errors: {len(errors)}",
           "stub reasons:"] + [f"  {n:5d}  {w}" for w, n in reasons.most_common(30)]
    for path, err in errors[:3]:
        rep.append(f"ERROR {path}:\n{err}")
    with open(os.path.join(out, "report.txt"), "w", newline="\n", encoding="utf-8") as report:
        report.write("\n".join(rep) + "\n")
    print("\n".join(rep[:6]))
    if errors:
        raise SystemExit(1)
    if generate_only:
        print('GENERATED speed sources only; no native tools invoked')
    return {"functions": len(funcs), "translated": translated, "insns": insns,
            "compile_errors": len(errors), "files": len(files)}


if __name__ == "__main__":
    main()

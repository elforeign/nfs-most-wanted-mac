#!/usr/bin/env python3
"""NFS_G4_OBJECTS on the translated MW mixer: the fixture's two voices through the real refill.

The fixture also carries an EA wet return and a declick residual (mode 4 is its Off).
Off vs all-unrouted: byte identical. Routed: LFE byte identical to Off; the change from Off on each
horizontal channel has the energy of an independent model's change (EA dry removed, its level panned
by the 5.1 pair panner at C 0, fronts +-30, surrounds +-110) within 1 dB. The model of the dry-only
mix (mode 0) must match its PCM within 1 LSB.
Measured: routed worst channel 0.00 dB, unrouted byte identical; the control built with EA dry kept
(omission broken) is off by -4.38 dB on FL, +4.44 dB on BL and silent on BR, and fails.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'recomp'))
import recomp

BLOCKS, FRAMES, ORDER = 8, 256, (4, 1, 0, 5, 3, 2)   # output channel k reads EA plane ORDER[k]
RING = ((0, 0), (30, 1), (110, 2), (250, 3), (330, 4))
AZIMUTH = (0x1234, 0xC000)


def build(work, extra):
    translated = (ROOT / 'recomp/out/speed_55.c').read_text()
    addresses = ('0082049E_orig', '00822990', '00823104', '00823151', '008233BC', '00822050', '008251F0',
                 '008226B4', '0082279F', '00825957_orig', '00825C0B')
    bodies = [re.search(r'void f_' + a + r'\(Cpu \*restrict c\) \{.*?\n}', translated, re.S)[0] for a in addresses]
    (work / 'g4_test_guest.inc').write_text('\n'.join(bodies))
    exe = work / ('test' + ''.join(extra).replace('-D', '_'))
    subprocess.run(['clang', '-O2', '-ffunction-sections', '-Wl,-dead_strip', '-Wno-parentheses-equality', *extra,
                    '-I', str(work), '-I', str(ROOT / 'recomp'), '-I', str(ROOT / 'recomp/out'),
                    str(ROOT / 'runtime/g4_capture_test.c'), '-framework', 'Accelerate', '-o', str(exe)], check=True)
    return exe


def pan(azimuth):
    import math
    bearing = azimuth * 360 / 65536
    left = max(i for i, (b, _) in enumerate(RING) if b <= bearing)
    right = (left + 1) % 5
    a, b = RING[left][0], RING[right][0] if right else 360
    x, y = math.sin(math.radians(b - bearing)), math.sin(math.radians(bearing - a))
    gains = [0.0] * 5
    gains[RING[left][1]], gains[RING[right][1]] = x / math.hypot(x, y), y / math.hypot(x, y)
    return gains


def model(routed):
    """EA planes (C FR BR BL FL LFE) for the fixture of g4_capture_test.c, before the converter."""
    import numpy as np
    planes = np.zeros((6, BLOCKS * FRAMES))
    for slot in range(2):
        frame = np.arange(BLOCKS * FRAMES)
        s = ((frame * (slot + 3)) % 821 - 410).astype(np.float64)
        gains = np.empty((6, BLOCKS * FRAMES))
        for block in range(BLOCKS):
            first = block * FRAMES
            for ch in range(6):
                start, to = 0.125, (ch + slot + 1) * 0.125
                gains[ch, first:first + FRAMES] = to
                if slot == block % 2 and start != to:   # 0082279F: 16 steps of 1/17
                    gains[ch, first:first + 16] = start + (to - start) * np.arange(1, 17) / 17
        dry = s * gains
        if routed:
            level = np.copysign(np.sqrt(np.sum(dry[:5] ** 2, axis=0)), s)
            planes[:5] += np.outer(pan(AZIMUTH[slot]), level)
            planes[5] += dry[5]
        else:
            planes += dry
    return planes[list(ORDER)].T


def main():
    import numpy as np
    if not (ROOT / 'recomp/out/g4_capture.inc').exists() or not Path(recomp.EXE).is_file():
        print('G4 live fixture needs the MW executable and translated mixer')
        return 3
    with tempfile.TemporaryDirectory(prefix='g4-live-') as temp:
        work = Path(temp)
        pe = recomp.PE()
        image = bytearray(0x1000000)
        for _, _, va, size, raw in pe.sections:
            image[pe.base + va:pe.base + va + size] = pe.data[raw:raw + size]
        (work / 'image').write_bytes(image)
        good, broken = build(work, []), build(work, ['-DG4_LIVE_KEEP_EA_DRY'])

        def run(exe, mode):
            out = work / f'{exe.name}-{mode}'
            info = subprocess.check_output([str(exe), str(work / 'image'), str(out), str(mode)], text=True)
            pcm = np.frombuffer(out.read_bytes(), dtype='<i2').reshape(-1, 6).astype(np.float64)
            return pcm, info.strip()

        dry_only, _ = run(good, 0)
        off, _ = run(good, 4)
        unrouted, info_u = run(good, 5)
        routed, info_r = run(good, 6)
        control, _ = run(broken, 6)
        assert off.any(), 'silent fixture'
        identical = np.array_equal(off, unrouted)
        print(f'Off vs all-unrouted: {"byte identical" if identical else "DIFFERENT"} ({off.size} samples); {info_u}')
        ea_err = np.max(np.abs(np.rint(model(False)) - dry_only))
        print(f'dry-only Off vs EA model: max {ea_err:.0f} LSB')
        expect = model(True) - model(False)

        names = ('FL', 'FR', 'C', 'LFE', 'BL', 'BR')
        moved = [n for n, e in zip(names, np.sum(expect ** 2, axis=0)) if e > 0]

        def db(pcm):
            with np.errstate(divide='ignore', invalid='ignore'):
                e = np.sum((pcm - off) ** 2, axis=0) / np.sum(expect ** 2, axis=0)
                return 10 * np.log10(np.maximum(np.nan_to_num(e), 1e-30))
        routed_db, control_db = db(routed), db(control)
        print('| Channel | Routed change vs model dB | Omission-broken control dB |')
        print('|---|---:|---:|')
        for name, a, b in zip(names, routed_db, control_db):
            if name not in moved: continue
            print(f'| {name} | {a:+.2f} | {b:+.2f} |')
        lfe_same = np.array_equal(routed[:, 3], off[:, 3])
        print(f'routed: {info_r}; LFE identical to Off: {lfe_same}')
        assert identical, 'all-unrouted output differs from Off'
        assert ea_err <= 1, 'EA model does not reproduce Off'
        assert lfe_same, 'routed LFE changed'
        pick = [names.index(n) for n in moved]
        assert np.max(np.abs(control_db[pick])) > 1, 'control (EA dry kept) did not fail'
        assert np.max(np.abs(routed_db[pick])) <= 1, 'routed energy is off by more than 1 dB'
        print('PASS')
    return 0


if __name__ == '__main__':
    sys.exit(main())

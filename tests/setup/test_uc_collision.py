"""Undercover cars' own collision, tyres and stance, read back from the converted records.

LP 560-4 before/after: 38/16 cloud points, 0/11 enabled boxes.
Resting body height against Undercover's own (13 cars, front and rear, limit 0.3 cm): worst error 0.05 cm. With
Undercover's RIDE_HEIGHT and TRAVEL copied across unchanged 0/13 pass: the Shelby GT500 rests at 37.7/38.2 cm
instead of 13.7/18.7, the Audi S5 at 28.1/28.3 instead of 21.2/19.8. Every run repeats that broken case.
"""
import hashlib
import json
import math
import os
from pathlib import Path
import struct
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tools'))
from setup_kit import car_convert as mw, uc_attrib, ucpc_car, v25_batch
from setup_kit.input_paths import input_path


def check_contact(raw, car):
    count = mw.u32(raw, 4)
    at = 16 + 48 * count
    clouds = mw.u32(raw, at)
    at += 16
    for _ in range(clouds):
        n = mw.u32(raw, at)
        assert 4 <= n <= 16, (car, 'cloud points', n)
        at += 16 + 16*n
    for i in range(1, count):
        flags, = struct.unpack_from('<H', raw, 30 + 48*i)
        assert flags & 0x3f, (car, 'inactive child', i, hex(flags))


def sag(load, stiffness, progression):
    """Spring compression in metres carrying `load` newtons: k*c*(1 + p*c) = load, solved by bisection."""
    low, high = 0.0, 1.0
    for _ in range(60):
        c = (low + high) / 2
        low, high = (c, high) if stiffness * 175.1268 * c * (1 + progression * c) < load else (low, c)
    return low


def source_heights(attrib, bun_root, car):
    """Where Undercover rests the body origin above the road, metres at each axle: physics, then its renderer."""
    tuning = attrib.linked_key('pvehicle', mw.hash32(car.lower()), 'car_tuning')

    def get(*names):
        return attrib.floats('car_tuning', tuning, names)
    ride, stiff, prog = (get(n) for n in ('RIDE_HEIGHT', 'SPRING_STIFFNESS', 'SPRING_PROGRESSION'))
    weight, front, base = get('MASS', 'FRONT_AXLE', 'WHEEL_BASE')
    lift, pitch = attrib.floats('ecar', mw.hash32(car.lower()), (0x5B85FACC, 0xE95257C2))
    half, pivot = (struct.unpack_from('<3f', bun_root, at)[1] for at in (32, 48))
    return [(ride[i] + lift) * .0254 - sag(weight * 9.81 / 4, stiff[i], prog[i]) + half - pivot
            - x * math.sin(math.radians(pitch)) for i, x in enumerate((front, front - base))]


def converted_heights(out, native, donor, copied=None):
    """The same height as Most Wanted computes it from the converted records and the donor's springs."""
    fit, raw = out['WHEELFIT.BIN'], out['COLLISION.BIN'][20:]
    fields = struct.unpack_from('<4f', fit, 164)
    lift, = struct.unpack_from('<f', fit, 116)
    if copied:  # the broken record: source fields as they are, with the donor's drawn offset
        fields = copied
        lift, = native.floats('ecar', mw.hash32(donor.lower()), ('RideHeight',))
    ride, travel = fields[:2], fields[2:]
    chassis = native.linked_key('pvehicle', mw.hash32(donor.lower()), 'chassis')
    stiff, prog = (native.floats('chassis', chassis, (n,)) for n in ('SPRING_STIFFNESS', 'SPRING_PROGRESSION'))
    weight, = struct.unpack_from('<f', out['PERFORMANCE.BIN'], 16)
    half, pivot = (struct.unpack_from('<h', raw, at)[0] / 1000 for at in (34, 42))
    return [(ride[i] + lift) * .0254 - min(sag(weight * 9.81 / 4, stiff[i], prog[i]), travel[i] * .0254)
            + half - pivot for i in (0, 1)]


def height_error(actual, expected):
    return max(abs(a - e) for a, e in zip(actual, expected)) * 100


def main():
    root = input_path('Need for Speed Undercover')
    native = Path(os.environ.get('NFS_GAME', ROOT.parent / 'Need For Speed Most Wanted Black Edition'))
    if not (root / 'GLOBAL/GLOBALB.BUN').is_file() or not (native / 'GLOBAL/attributes.bin').is_file():
        return 3
    bun = (root / 'GLOBAL/GLOBALB.BUN').read_bytes()
    stock = (native / 'GLOBAL/GLOBALB.BUN').read_bytes()
    stock_count = 0
    for cid, off, size in mw.walk(stock):
        if cid == 0x3B901:
            raw = stock[(off + 23) & ~15:off + 8 + size]
            check_contact(raw, hex(mw.u32(raw)))
            stock_count += 1
    assert stock_count == 83, stock_count
    attributes = (root / 'GLOBAL/ATTRIBUTES.BIN').read_bytes()
    shared = (root / 'GLOBAL/GLOBALB.LZC').read_bytes()
    attrib = mw.FitAttributes(attributes, vaults=uc_attrib.vaults(attributes))
    rows = json.loads((ROOT / 'tools/setup_kit/car_selections.json').read_bytes())
    stock_attrib = mw.FitAttributes((native / 'GLOBAL/attributes.bin').read_bytes())
    passed, stances, worst = 0, 0, 0.0
    for row in rows:
        if row['origin']['game'] != 'undercover':
            continue
        car, donor = row['origin']['folder'], row['donors']['model']
        inputs = {'GLOBAL/ATTRIBUTES.BIN': attributes, 'GLOBAL/GLOBALB.LZC': shared}
        files = {'GLOBAL/ATTRIBUTES.BIN': (native / 'GLOBAL/attributes.bin').read_bytes()}
        for name in ('GEOMETRY.BIN', 'TEXTURES.BIN'):
            path = f'CARS/{car}/{name}'
            inputs[path] = (root / path).read_bytes()
            for folder in (donor, 'FORDGT'):
                path = f'CARS/{folder}/{name}'
                files[path] = (native / path).read_bytes()
        out = ucpc_car.convert(car, donor, inputs, files)
        if 'COLLISION.BIN' not in out:
            continue
        raw = out['COLLISION.BIN'][20:]
        check_contact(raw, car)
        key, count = struct.unpack_from('<II', raw)
        assert key == mw.hash32(car)
        start, = [off + 64 for cid, off, _ in mw.walk(bun)
                  if cid == 0x3B901 and mw.u32(bun, off + 64) == key]
        assert count == mw.u32(bun, start + 4) == raw[38] + 1
        # Compare every leaf to the independently located source table, including
        # convex extrema in root space and the box-only Superleggera.
        reloc, types = struct.unpack_from('<II', bun, start - 12)
        links = dict(struct.iter_unpack('<II', bun[start + reloc:start + types]))
        for j in range(count - 1):
            child = start + links[240 + 4*j]
            bound = 64 + 48*j
            assert raw[bound+36:bound+44] == bun[child+88:child+96]
            for src, dst in ((16, 8), (32, 16), (48, 24)):
                values = struct.unpack_from('<3f', bun, child + src)
                actual = struct.unpack_from('<3h', raw, bound + dst)
                assert np.allclose(values, np.array(actual) / 1000, atol=.00051)
            if bun[child+82] == 1:
                assert raw[bound+14] & 0x0e, (car, 'unregistered box', j)
            elif bun[child+82] == 4:
                cloud = 32 + 48*count
                n = mw.u32(raw, cloud)
                assert raw[bound+23] == 0 and n == min(16, mw.u32(bun, child+220))
                points = np.frombuffer(raw, '<f4', 4*n, cloud+16).reshape(n, 4)[:, :3]
                blocks = mw.u32(bun, child+212)
                source = np.frombuffer(bun, '<f4', 12*blocks, start+links[child-start+208])
                vertices = source.reshape(-1, 3, 4).transpose(0, 2, 1).reshape(-1, 3)
                local = struct.unpack_from('<3f', bun, child+16)
                assert all(np.any(np.all(np.isclose(vertices, p+local, atol=1e-6), axis=1))
                           for p in points), car
                extents = struct.unpack_from('<3f', bun, child+176)
                assert np.allclose(points.max(0), extents, atol=.001)
                assert np.allclose(points.min(0), -np.array(extents), atol=.001)
        models = v25_batch.output_models(out['GEOMETRY.BIN'])
        xyz = np.vstack([v['vertices'].view('<f4').reshape(-1, 9)[:, :3]
                         for n, v in models.items() if n.endswith('_A') and
                         not any(k in n for k in ('TIRE', 'BRAKE', 'DRIVER', 'SEAT'))])
        size = np.ptp(xyz, axis=0)[[1, 2, 0]]
        bounds = np.array(struct.unpack_from('<3h', raw, 32)) * .002
        assert np.all(abs(bounds / size - 1) <= .05), (car, bounds, size)
        fit = out['WHEELFIT.BIN']
        if row['id'] == 159:
            assert fit == mw.wheel_sidecar(attributes, car, donor, vaults=uc_attrib.vaults(attributes))
        else:
            tuning = attrib.linked_key('pvehicle', mw.hash32(car.lower()), 'car_tuning')
            own = attrib.floats('car_tuning', tuning, mw.CHASSIS_FIELDS + mw.TIRE_FIELDS)
            # Tyres, track, wheelbase and front axle are the car's own; its ride height is converted and
            # travel stays with the donor's springs.
            assert len(fit) == 380 and struct.unpack_from('<10f', fit, 180) == own[4:]
            chassis = stock_attrib.linked_key('pvehicle', mw.hash32(donor.lower()), 'chassis')
            assert struct.unpack_from('<2f', fit, 172) == stock_attrib.floats('chassis', chassis, ('TRAVEL',))
            want, got = source_heights(attrib, bun[start+96:start+160], car), converted_heights(out, stock_attrib, donor)
            copied = converted_heights(out, stock_attrib, donor, own[:4])
            print(f'{car}: rests at {got[0]*100:.1f}/{got[1]*100:.1f} cm, Undercover {want[0]*100:.1f}/'
                  f'{want[1]*100:.1f}, fields copied unchanged {copied[0]*100:.1f}/{copied[1]*100:.1f}')
            assert height_error(copied, want) > .3, (car, 'broken control passed')
            worst = max(worst, height_error(got, want))
            stances += height_error(got, want) <= .3
        for name in ('WHEELFIT.BIN', 'COLLISION.BIN', 'PERFORMANCE.BIN'):
            assert hashlib.sha256(out[name]).hexdigest() == row['outputs'][name]['sha256']
        passed += 1
    print(f'Undercover stance {stances}/13, worst error {worst:.2f} cm (limit 0.3)')
    print(f'Undercover own collision and fit {passed}/14')
    return int(passed != 14 or stances != 13)


if __name__ == '__main__':
    sys.exit(main())

"""Check driven axles in every approved PERFORMANCE.BIN variant.

Retail sibling copy: 1/8 matches (exit 1). Stock drivetrain overrides: 8/8.
Approved catalog: 89/89 axle matches and output hashes.
With the original GTI and Eclipse GT splits, 86/89 match: the two R32
variants and the Eclipse go FWD.
"""
from contextlib import closing
import hashlib
import os
from pathlib import Path
import struct
import sys
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tools'))
from setup_kit import car_performance, car_selection, car_sources, car_x360_inputs, ps_attrib, uc_attrib
from setup_kit.car_convert import FitAttributes, wheel_sidecar
from setup_kit.car_performance import sibling_record
from setup_kit.input_paths import input_path
from setup_kit.x360 import Source

# CPF3 wire offsets: 16-byte header, 32-byte vehicle, 84-byte engine,
# then the transmission (differential count at +40 and front share at +100).
DIFFERENTIAL = 172
TORQUE_SPLIT = 232

CASES = (
    ('R32', 'A3', .50, (.80, .80, .80)),
    ('ECLIPSE', 'LANCEREVO8', .50, (.50, .50, .70)),
    ('MURCIELAGO640', 'MURCIELAGO', .30, (.70, .70, .70)),
    ('LAM_GAL_560_09', 'GALLARDO', .30, (.80, .80, .80)),
    ('LAM_GAL_SUP_08', 'GALLARDO', .30, (.80, .80, .80)),
    ('S4', 'A4', .40, (.70, .70, .50)),
    ('RS4', 'A4', .40, (.70, .70, .50)),
    ('997TT', '911TURBO', .50, (.80, .80, .80)),
)

# Retail Carbon transmission vaults (PC and Xbox 360); Mitsubishi's 1999
# Eclipse GSX brochure for the Eclipse, whose Carbon record used Eclipse GT.
# The ProStreet and Undercover rows use those games' stock transmission
# vaults. Model variants follow their stock names (e.g. Brera 3.2 Q4).
AXLES = {
    'carbon': {
        'AWD': '997TT BRERA ECLIPSE LANCEREVO9 MURCIELAGO640 R32 R8 SKYLINE',
        'FWD': 'MAZDASPEED3',
        'RWD': ('240SX 300C 997GT3RS CAMARON CCX CHALLENGER71 CHALLENGERN CHARGER06 CHARGER69 '
                'CHEVELLE COROLLA CORVETTEZ06 CUDA EUROPA G35 JAGUARXK MR2 MUSTANGSHLBYN MUSTANGSHLBYO '
                'ROADRUNNER ZONDA'),
    },
    'prostreet': {
        'AWD': 'COSWORTH GTRPROTO LANCEREVOX RS4 S3 S4 SKYLINER35 TTN VEYRON',
        'FWD': 'CIVICHB CIVICSI FOCUSST INTEGRALS INTEGRATYPER LEONCUPRA RSX',
        'RWD': ('997GT2 997GT3 BMWM3E92 BMWMZ4 CORVETTE67 CTSV DBR9 GTO65 IS350 MCLARENF1 '
                'MUSTANG03 NSX S2000 SILVIA SOLSTICEGXP'),
    },
    'undercover': {
        'AWD': 'AUD_S5_STK_08 LAM_GAL_560_09 LAM_GAL_SUP_08',
        'FWD': 'REN_MEG_COU_08 VOL_SCI_STK_08',
        'RWD': ('BMW_M6_STK_08 DOD_CHR_BEE_07 DOD_VIP_SRT_08 FOR_SHL_GT_08 FOR_SHL_TER_08 '
                'LEX_IS_F_08 MER_CLS_55_08 MER_SLR_722_07 NIS_370_Z_09'),
    },
}
EXPECTED_AXLES = {(game, car): axle for game, groups in AXLES.items()
                  for axle, cars in groups.items() for car in cars.split()}


def sibling_splits(native):
    failures = 0
    for car, donor, split, differential in CASES:
        data = sibling_record(native, car, donor)
        assert data[:4] == b'CPF3', car
        if (data[TORQUE_SPLIT:TORQUE_SPLIT + 4] != struct.pack('<f', split) or
                data[DIFFERENTIAL:DIFFERENTIAL + 16] != struct.pack('<I3f', 3, *differential)):
            actual_split, = struct.unpack_from('<f', data, TORQUE_SPLIT)
            count, *actual_diff = struct.unpack_from('<I3f', data, DIFFERENTIAL)
            print(f'{car}: front share {actual_split:.2f}, differential {count} '
                  f'{tuple(round(v, 2) for v in actual_diff)}; expected {split:.2f}, {differential}')
            failures += 1
    print(f'{len(CASES) - failures}/{len(CASES)} serialized drivetrains match')
    return int(bool(failures))


def source_vaults():
    specs = (
        ('carbon', 'NFS_CARBON_PC', 'NFSC', 'attributes.bin'),
        ('prostreet', 'NFS_PROSTREET_PC', 'Need for Speed ProStreet', 'ATTRIBUTES.BIN'),
        ('undercover', 'NFS_UNDERCOVER_PC', 'Need for Speed Undercover', 'ATTRIBUTES.BIN'),
    )
    paths = {game: Path(os.environ.get(variable) or input_path(folder)) / 'GLOBAL' / name
             for game, variable, folder, name in specs}
    x360 = os.environ.get('NFS_CARBON_X360')
    discs = [Path(x360)] if x360 else sorted(input_path('NFSC_X360').glob('*.iso'))
    missing = [game for game, path in paths.items() if not path.is_file()]
    if len(discs) != 1 or not discs[0].exists():
        missing.append('carbon/x360 (set NFS_CARBON_X360 to select a disc or export)')
    if missing:
        print('SKIP: final drivetrain needs source attributes for ' + ', '.join(missing))
        return None
    vaults = {game: path.read_bytes() for game, path in paths.items()}
    with closing(Source(discs[0])) as disc:
        shared = car_sources.recognise(disc.path)['shared']
        vaults['x360'] = car_x360_inputs.LogicalReader(disc, shared).read('GLOBAL/ATTRIBUTES.BIN')
    return vaults


def final_performance(orig, donor, mw, native, vaults):
    game, platform, car = (orig[key] for key in ('game', 'platform', 'folder'))
    source = vaults[game]
    if game == 'prostreet':
        return ps_attrib.sidecars(source, mw, car, donor)['PERFORMANCE.BIN']
    if game == 'undercover':
        return uc_attrib.performance(source, mw, car, donor)
    if platform == 'x360':
        source = car_x360_inputs.normalize_attributes(vaults['x360'], car)
    wheels = wheel_sidecar(source, car, donor, fit=True)
    sibling = sibling_record(native, car, donor, wheels=wheels)
    if sibling is not None:
        return sibling
    if platform == 'x360':
        return car_x360_inputs.performance_metadata(vaults['x360'], car, donor)
    return car_performance.metadata(source, car, donor)


def driven_axle(data):
    assert data[:4] in (b'CPF1', b'CPF3', b'CPF4', b'CPF5'), data[:4]
    front, = struct.unpack_from('<f', data, TORQUE_SPLIT)
    assert 0 <= front <= 1, front
    return 'FWD' if front == 1 else 'RWD' if front == 0 else 'AWD'


def catalog_axles(rows, mw, native, vaults, *, verify_output):
    mismatches = {}
    for row in rows:
        origin = row['origin']
        game, platform, car = (origin[key] for key in ('game', 'platform', 'folder'))
        data = final_performance(origin, row['donors']['model'], mw, native, vaults)
        axle = driven_axle(data)
        wanted = EXPECTED_AXLES[game, car]
        if axle != wanted:
            mismatches[game, platform, car] = axle
            print(f'{game}/{platform}/{car}: {axle}; expected {wanted}')
        elif verify_output:
            actual = dict(size=len(data), sha256=hashlib.sha256(data).hexdigest())
            assert actual == row['outputs']['PERFORMANCE.BIN'], (game, platform, car, actual)
    return mismatches


def main():
    mw = Path(os.environ.get('NFS_GAME') or ROOT.parent / 'Need For Speed Most Wanted Black Edition')
    attributes = mw / 'GLOBAL/attributes.bin'
    if not attributes.is_file():
        print('SKIP: sibling drivetrain needs retail MW attributes')
        return 3
    mw = attributes.read_bytes()
    native = FitAttributes(mw)
    if sibling_splits(native):
        return 1

    rows = car_selection.load()
    roster = {(row['origin']['game'], row['origin']['folder']) for row in rows}
    assert EXPECTED_AXLES.keys() == roster, (EXPECTED_AXLES.keys() - roster, roster - EXPECTED_AXLES.keys())
    vaults = source_vaults()
    if vaults is None:
        return 3
    mismatches = catalog_axles(rows, mw, native, vaults, verify_output=True)
    if mismatches:
        return 1
    print(f'{len(rows)}/{len(rows)} approved performance records match their driven axles and output hashes')

    # Removing the two overrides goes through the original GTI and Eclipse GT
    # donor projections, including the native serializer and platform routing.
    old = {car: fields for car, fields in car_performance.DRIVETRAINS.items()
           if car not in ('R32', 'ECLIPSE')}
    with patch.object(car_performance, 'DRIVETRAINS', old):
        broken = catalog_axles(rows, mw, native, vaults, verify_output=False)
    assert broken == {('carbon', 'pc', 'R32'): 'FWD', ('carbon', 'x360', 'R32'): 'FWD',
                      ('carbon', 'pc', 'ECLIPSE'): 'FWD'}, broken
    print(f'Old FWD control: {len(broken)}/{len(rows)} rejected')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

"""Generate the Combined world-map texture overlay from the two PC installs.

Keep Carbon's texture records intact and translate the locally supplied MW
TRACK_MAP record to Carbon's texture metadata layout. No image assets ship
with this converter.
"""
import argparse
from pathlib import Path
import struct
import sys

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parents[1] / 'tools')]
from setup_kit import car_convert as c
from minimap import case_path, safe_output, tracks_root

TARGET = c.name_hash('TRACK_MAP')
OVERLAYS = ('TRACKS/L5RA/TrackMaps.bin', 'TRACKS/L2RA/TrackMaps.bin')


def inputs(mw, carbon):
    return (case_path(tracks_root(mw), 'L2RA', 'TrackMaps.bin').read_bytes(),
            case_path(tracks_root(carbon), 'L5RA', 'TrackMaps.bin').read_bytes())


def entries(raw):
    return dict(c.texture_blobs(raw))


def translate(mw, carbon):
    """Translate only the map texture record, preserving its compressed pixels."""
    c.require(TARGET in mw, 'MW map texture missing')
    c.require(TARGET not in carbon and carbon, 'unexpected Carbon map texture namespace')
    old = mw[TARGET]
    c.require(len(old) > 156, 'MW map texture tail truncated')
    rec5, plat5, pixels = old[-156:-32], old[-32:], old[:-156]
    c.validate_texture(rec5, plat5, pixels, 5, TARGET)
    template = next(iter(carbon.values()))
    c.require(len(template) > 148, 'Carbon texture tail truncated')
    record, platform = bytearray(template[-148:-24]), bytearray(template[-24:])
    record[12:20] = rec5[36:44]
    record[20:48] = rec5[48:76]
    record[51:60] = rec5[79:88]
    record[50] = 1
    struct.pack_into('<II', record, 20, 0, 0xffffffff)
    record[88:] = bytes(36)
    name = b'TRACK_MAP\0'
    record[88] = len(name)
    record[89:89 + len(name)] = name
    platform[12:16] = plat5[20:24]
    c.validate_texture(bytes(record), bytes(platform), pixels, 8, TARGET)
    return pixels + bytes(record) + bytes(platform)


def pack(carbon, blobs):
    """Emit an uncompressed, 128-byte aligned indexed texture pack."""
    keys = sorted(blobs)
    info = c.payload(carbon, 0x33310001)
    hashes = b''.join(struct.pack('<II', h, 0) for h in keys)

    def header(table):
        return c.chunk(0xb3310000, c.chunk(0x33310001, info) +
                       c.chunk(0x33310002, hashes) + c.chunk(0x33310003, table))

    prefix = c.chunk(0, bytes(48))
    size = len(header(bytes(24 * len(keys))))
    pad = -(8 + len(prefix) + size) % 128
    if pad < 8:
        pad += 128
    gap = c.chunk(0, bytes(pad - 8))
    datahead = c.chunk(0x33320001, c.payload(carbon, 0x33320001))
    pos = 8 + len(prefix) + size + len(gap) + 8 + len(datahead)
    align = -(pos + 8) % 128
    base = pos + 8 + align
    table, data = bytearray(), bytearray()
    for h in keys:
        blob = blobs[h]
        data += bytes(-len(data) % 128)
        table += struct.pack('<6I', h, base + len(data), len(blob), len(blob), 0, 0)
        data += blob
    return c.chunk(0xb3300000, prefix + header(table) + gap +
                   c.chunk(0xb3320000, datahead +
                           c.chunk(0x33320002, b'\x11' * align + data)))


def check_pack(raw, original_mw, original_carbon):
    expected = dict(original_carbon)
    expected[TARGET] = translate(original_mw, original_carbon)
    actual = entries(raw)
    c.require(actual == expected, 'world-map round trip differs')
    c.require(all(row[1] % 128 == 0 for row in c.index(raw, 0x33310003)),
              'unaligned texture data')
    return len(actual)


def convert(mw, carbon, out):
    out = safe_output(out, (mw, carbon))
    mw_raw, carbon_raw = inputs(mw, carbon)
    source_mw, source_carbon = entries(mw_raw), entries(carbon_raw)
    blobs = dict(source_carbon)
    blobs[TARGET] = translate(source_mw, source_carbon)
    raw = pack(carbon_raw, blobs)
    count = check_pack(raw, source_mw, source_carbon)
    for relative in OVERLAYS:
        target = out / relative
        c.require(not any(p.is_symlink() for p in (target, *target.parents)),
                  'world-map output must not use symbolic links')
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(raw)
    return count


def check(mw, carbon, out):
    mw_raw, carbon_raw = inputs(mw, carbon)
    source_mw, source_carbon = entries(mw_raw), entries(carbon_raw)
    count = None
    for relative in OVERLAYS:
        count = check_pack((Path(out) / relative).read_bytes(), source_mw, source_carbon)
    return count


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--mw', required=True, type=Path)
    parser.add_argument('--carbon', required=True, type=Path)
    parser.add_argument('--out', required=True, type=Path)
    args = parser.parse_args()
    print(f'world map: {convert(args.mw, args.carbon, args.out)} checked textures')

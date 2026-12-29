"""Asset-free checks for the Combined map converter (no PC folders needed)."""
import struct
import unittest

import worldmap_pack as w
from setup_kit import car_convert as c


def texture(version, key):
    # One synthetic 4x4 DXT3 tile, enough to exercise both texture layouts.
    pixels = bytes(range(16))
    name = b'TRACK_MAP\0' if key == w.TARGET else b'EXAMPLE\0'
    if version == 5:
        record, platform = bytearray(124), bytearray(32)
        record[12:12 + len(name)] = name
        hash_off, size_off, top_off, dim_off, log_off, fmt_off, platform_off = 36, 56, 64, 68, 72, 74, 20
        record[79] = 1
    else:
        record, platform = bytearray(124), bytearray(24)
        record[88] = len(name)
        record[89:89 + len(name)] = name
        hash_off, size_off, top_off, dim_off, log_off, fmt_off, platform_off = 12, 28, 36, 40, 44, 46, 12
        record[50] = 1
    struct.pack_into('<I', record, hash_off, key)
    struct.pack_into('<I', record, size_off, len(pixels))
    struct.pack_into('<I', record, top_off, len(pixels))
    struct.pack_into('<HH', record, dim_off, 4, 4)
    record[log_off:log_off + 2] = bytes((2, 2))
    record[fmt_off] = 0x24
    platform[platform_off:platform_off + 4] = b'DXT3'
    c.validate_texture(bytes(record), bytes(platform), pixels, version, key)
    return pixels + bytes(record) + bytes(platform)


class WorldMapPackTests(unittest.TestCase):
    def setUp(self):
        self.key = c.name_hash('EXAMPLE')
        self.mw = {w.TARGET: texture(5, w.TARGET)}
        self.carbon = {self.key: texture(8, self.key)}
        self.template = c.chunk(0xb3300000,
            c.chunk(0xb3310000, c.chunk(0x33310001, bytes(16))) +
            c.chunk(0xb3320000, c.chunk(0x33320001, bytes(16))))

    def test_roundtrip(self):
        converted = w.translate(self.mw, self.carbon)
        self.assertEqual(converted[:-148], self.mw[w.TARGET][:-156])
        raw = w.pack(self.template, self.carbon | {w.TARGET: converted})
        self.assertEqual(w.check_pack(raw, self.mw, self.carbon), 2)
        self.assertEqual(w.entries(raw)[self.key], self.carbon[self.key])

    def test_missing_or_conflicting_map(self):
        with self.assertRaises(c.ConversionError):
            w.translate({}, self.carbon)
        with self.assertRaises(c.ConversionError):
            w.translate(self.mw, {w.TARGET: self.carbon[self.key]})

    def test_damaged_pixels(self):
        converted = w.translate(self.mw, self.carbon)
        raw = w.pack(self.template, self.carbon | {w.TARGET: bytes([255]) + converted[1:]})
        with self.assertRaises(c.ConversionError):
            w.check_pack(raw, self.mw, self.carbon)


if __name__ == '__main__':
    unittest.main()

#!/usr/bin/env python3
"""Check the placed and omitted wet-road vehicle IDs at the same held pose."""
from array import array
from collections import Counter
from pathlib import Path
import argparse
import struct
import sys


def read_hits(path):
    raw = path.read_bytes()
    magic, width, height, _frame = struct.unpack_from('<4I', raw)
    if magic != 0x33305450 or (width, height) != (1920, 1080):
        raise ValueError(f'{path} has an invalid PT-3 hit header')
    end = 16 + width * height * 8
    count, = struct.unpack_from('<I', raw, end)
    if len(raw) != end + 4 * (1 + count):
        raise ValueError(f'{path} has an invalid PT-3 owner table')
    hits = array('I', raw[16:end])
    owners = array('I', raw[end + 4:])
    if sys.byteorder != 'little':
        hits.byteswap()
        owners.byteswap()
    return width, height, hits, owners


def owner(owners, hit):
    return owners[hit - 1] if 0 < hit <= len(owners) else 0xffffffff


def compare(placed, omitted):
    width, height, hits, owners = read_hits(placed)
    _, _, control, control_owners = read_hits(omitted)
    player = Counter(owner(owners, hits[2 * (y * width + x)])
                     for y in range(height * 55 // 100, height * 75 // 100)
                     for x in range(width * 45 // 100, width * 65 // 100))
    player.pop(0xffffffff, None)
    if not player:
        raise ValueError('the chase camera box contains no primary vehicle hits')
    player_id, _count = player.most_common(1)[0]
    parts = {i + 1 for i, guest in enumerate(owners) if guest == player_id}
    silhouette = [i for i in range(width * height) if hits[2 * i] in parts]
    left = min(i % width for i in silhouette)
    right = max(i % width for i in silhouette)
    row = max(silhouette) // width + 6
    if row >= height or right - left < 40:
        raise ValueError('the player car leaves too little screen space for 20 reflection samples')
    columns = [round(left + (right - left) * (.25 + j / 38)) for j in range(20)]
    points = [2 * (row * width + x) for x in columns]
    control_primary = Counter(owner(control_owners, control[2 * i]) for i in silhouette)
    control_primary.pop(0xffffffff, None)
    if not control_primary:
        raise ValueError('the omitted capture does not show the car in the same area')
    control_player, overlap = control_primary.most_common(1)[0]
    if overlap < .8 * len(silhouette):
        raise ValueError('the placed and omitted primary silhouettes do not match')
    placed_count = sum(owner(owners, hits[i + 1]) == player_id for i in points)
    omitted_count = sum(owner(control_owners, control[i + 1]) == control_player for i in points)
    return placed_count, omitted_count, row, columns[0], columns[-1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('placed', type=Path)
    parser.add_argument('omitted', type=Path)
    args = parser.parse_args()
    try:
        placed, omitted, row, left, right = compare(args.placed, args.omitted)
    except (OSError, ValueError, struct.error) as exc:
        parser.error(str(exc))
    passed = placed >= 18 and omitted == 0
    print(f'{"PASS" if passed else "FAIL"} placed {placed}/20 omitted {omitted}/20 at y={row}, x={left}–{right}')
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())

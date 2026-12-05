"""The fixed crossing seam, in placed physics (X, Z) metres.

Outline vertices use (Z, -X). The 0.1 m gap avoids touching polygons;
the loader's 0.1 m outline tolerance covers the seam in either direction.
"""
import struct

from formats import Boundary
from visibility import Row

SHIFT = (0., 8192.)
# number: (physics Z limit, keep below)
CUTS = {205: (6599.95, True), 212: (6599.95, True),
        220: (6599.95, True), 533: (6599.95, True),
        326: (6600.05, False), 1238: (6600.05, False),
        1334: (6600.05, False)}
ROW_ADDITIONS = {326: (220, 260), 220: (366,)}

# Coast placement: one straight line between both cities' collision cells (34.2 m clear at this normal).
# Outline frame (Z, -X); Palmont keeps NORMAL.p >= LINE + 0.05, Rockport NORMAL.p <= LINE - 0.05. Only the
# outlines that overlap the other city's at this placement are cut (29 Palmont / 11 Rockport, 48 pairs).
# Palmont's detached outline 1205 (rows: only itself) lies wholly on Rockport's side, 35 m north of Rockport's
# northernmost collision cell; Rockport 1317 and 1318 instead keep -X <= COAST_NORTH (0.1 m below 1205).
COAST_SHIFT = (5056., -1728.)
COAST_NORMAL, COAST_LINE = (0.5187732581, 0.8549118706), 65.7
COAST_PALMONT = (713, 715, 716, 717, 722, 723, 724, 901, 907, 908, 909, 910, 911, 912, 913,
                 914, 915, 919, 920, 922, 923, 924, 925, 927, 928, 929, 935, 937, 938)
COAST_ROCKPORT = (1310, 1317, 1318, 1832, 1833, 1835, 1836, 1838, 1839, 2014, 2019)
COAST_NORTH, COAST_NORTH_CUT = -412.84, (1317, 1318)


def _clip(boundary, inside, crossing):
    ring, polygon = boundary.vertices, []
    for a, b in zip(ring, ring[1:] + ring[:1]):
        a_in, b_in = inside(a), inside(b)
        if a_in:
            polygon.append(a)
        if a_in != b_in:
            polygon.append(crossing(a, b))
    if len(polygon) < 3:
        raise ValueError(f'outline {boundary.number} has no part on its own side of the seam')
    raw = bytearray(boundary.raw[:48])
    raw[10] = len(polygon)
    xs, ys = zip(*polygon)
    low, high = (min(xs), min(ys)), (max(xs), max(ys))
    struct.pack_into('<6f', raw, 24, *low, *high,
                     (low[0]+high[0])/2, (low[1]+high[1])/2)
    raw += b''.join(struct.pack('<2f', *p) for p in polygon)
    cut = Boundary(bytes(raw), True)
    cut.validate()
    return cut


def _coast(boundary):
    side = 1. if boundary.number in COAST_PALMONT else -1.
    level = COAST_LINE + side*.05
    def d(p):
        return side*(COAST_NORMAL[0]*p[0] + COAST_NORMAL[1]*p[1] - level)
    def crossing(a, b):
        t = d(a)/(d(a)-d(b))
        return (a[0] + (b[0]-a[0])*t, a[1] + (b[1]-a[1])*t)
    cut = _clip(boundary, lambda p: d(p) >= 0, crossing)
    if boundary.number in COAST_NORTH_CUT:
        cut = _clip(cut, lambda p: p[1] <= COAST_NORTH, lambda a, b: (
            a[0] + (b[0]-a[0])*(COAST_NORTH-a[1])/(b[1]-a[1]), COAST_NORTH))
    return cut


def apply(boundaries, rows, shift):
    """Keep ring traversal order and untouched records; only these placements cut."""
    if tuple(shift) == COAST_SHIFT:
        coast = set(COAST_PALMONT) | set(COAST_ROCKPORT)
        return [_coast(b) if b.number in coast else b for b in boundaries], rows
    if tuple(shift) != SHIFT:
        return boundaries, rows
    result = []
    for boundary in boundaries:
        if boundary.number not in CUTS:
            result.append(boundary)
            continue
        limit, below = CUTS[boundary.number]
        def inside(p):
            return p[0] <= limit if below else p[0] >= limit
        def crossing(a, b):
            return (limit, a[1] + (b[1]-a[1])*(limit-a[0])/(b[0]-a[0]))
        result.append(_clip(boundary, inside, crossing))
    edited = []
    for row in rows:
        if row.number not in ROW_ADDITIONS:
            edited.append(row)
            continue
        entries = tuple(sorted(set(row.entries) | set(ROW_ADDITIONS[row.number])))
        header = bytearray(row.header)
        header[15] = len(entries)
        struct.pack_into('<h', header, 16, len(entries))
        edited.append(Row(bytes(header), entries, bytes(2)))
    return result, edited

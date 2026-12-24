"""Bake local-XY shoreline distance from indexed Carbon WATER surfaces."""
from collections import Counter
import math
from pathlib import Path
import struct
import sys
import zlib

TOOLS = Path(__file__).resolve().parents[1] / 'tools_snapshot/worldmerge'
sys.path.insert(0, str(TOOLS))
from c3_link import solid_key, solids
from convert import aligned_payload
from formats import FormatError, chunks, require, u32
from merge import load_index, read_section
from region import children, one

# Resident ocean 999 is copied into 1940 with the same two solid IDs.
# Group adjacent dam and park pieces before finding open edges.
BODIES = (
    ('ocean', 120, ((999, 0x4f89f10a),)),
    ('ocean', 120, ((999, 0x0225786c),)),
    ('ocean', 120, ((2089, 0x12cf9705),)),
    ('ocean', 120, ((2096, 0x19a9e980),)),
    ('ocean', 120, ((2099, 0xf5373567),)),
    ('river', 24, ((153, 0x7bb8d820), (153, 0xf2d3e0b2), (174, 0x7bb9f523),
                   (174, 0x7bb9f524), (174, 0x7bb9f525), (174, 0x7bb9f526),
                   (174, 0x7bb9f527), (175, 0x7bb9f964), (176, 0x7bb9fda5))),
    ('lake', 24, ((441, 0xd45f212d), (441, 0x60434b5f), (448, 0xd45f3ef4),
                  (448, 0x60472206), (454, 0x60429621), (465, 0x68a803b5),
                  (575, 0x6055cba5), (575, 0x6055cba6), (575, 0x6055cba7),
                  (575, 0x6b0f44d7), (576, 0x6055cfe6))),
    ('lake', 32, ((2424, 0x3cb12c96),)),
    ('lake', 32, ((2095, 0x57c45c42),)),
)


def water_triangles(solid):
    mesh = children(one(children(solid), 0x80134100))
    rows = aligned_payload(one(mesh, 0x134b02))
    require(len(rows) % 144 == 0, 'truncated WATER material table')
    header = aligned_payload(one(mesh, 0x134900))
    indices = struct.unpack_from(f'<{u32(header,44)}H', aligned_payload(one(mesh, 0x134b03)))
    vertices = aligned_payload(one(mesh, 0x134b01))
    vertex_count = 0
    triangles = []
    for offset in range(0, len(rows), 144):
        require(u32(rows,offset+48) == 26, 'selected solid has a non-WATER material')
        vertex_count += u32(rows,offset+64)
        first, count = u32(rows,offset+100), u32(rows,offset+96)
        require(first + count*3 <= len(indices), 'WATER indices outside buffer')
        for start in range(first, first + 3*count, 3):
            triangle = tuple(tuple(round(x,2) for x in struct.unpack_from('<2f', vertices, i*36))
                             for i in indices[start:start+3])
            if len(set(triangle)) == 3:
                triangles.append(triangle)
    require(vertex_count*36 <= len(vertices) < vertex_count*36 + 16, 'WATER FLOAT3 stride 36 moved')
    return triangles


def boundary(triangles):
    # The position weld removes duplicated vertices at material and grid seams.
    edges = Counter(tuple(sorted((a,b))) for tri in set(tuple(sorted(t)) for t in triangles)
                    for a,b in zip(tri, tri[1:]+tri[:1]))
    return sorted(edge for edge, count in edges.items() if count == 1)


def bake(edges, distance):
    require(edges, 'WATER surface has no open edges')
    x0 = min(p[0] for edge in edges for p in edge)
    y0 = min(p[1] for edge in edges for p in edge)
    xs = max(p[0] for edge in edges for p in edge) - x0
    ys = max(p[1] for edge in edges for p in edge) - y0
    require(xs > 0 and ys > 0, 'water footprint has no surface area')
    # Half-texel centres and a two-way physical falloff keep an outside vertex
    # on the same contour as one just inside the sampled footprint.
    step = max(max(xs,ys)/512, distance/12)
    nx, ny = math.ceil(xs/step), math.ceil(ys/step)
    pixels = bytearray([255]) * (nx*ny)
    for a,b in edges:
        dx,dy = b[0]-a[0],b[1]-a[1]
        length2 = dx*dx+dy*dy
        left = max(0, int((min(a[0],b[0])-distance-x0)/step))
        right = min(nx, math.ceil((max(a[0],b[0])+distance-x0)/step))
        bottom = max(0, int((min(a[1],b[1])-distance-y0)/step))
        top = min(ny, math.ceil((max(a[1],b[1])+distance-y0)/step))
        for j in range(bottom,top):
            py = y0 + (j+.5)*step - a[1]
            for i in range(left,right):
                px = x0 + (i+.5)*step - a[0]
                t = min(1,max(0,(px*dx+py*dy)/length2))
                value = round(255*math.hypot(px-t*dx,py-t*dy)/distance)
                offset = j*nx+i
                if value < pixels[offset]:
                    pixels[offset] = value
    return (x0,y0,1/(nx*step),1/(ny*step)), nx, ny, pixels


def masks(tracks):
    index, stream, _ = load_index(tracks, 'L5RA')
    sections = {s.number:s for s in index.sections}
    wanted = {}
    for _, _, models in BODIES:
        for section, key in models:
            wanted.setdefault(section, set()).add(key)
    geometry = {}
    for section, keys in wanted.items():
        require(section in sections, f'WATER provider section {section} absent')
        for solid in solids(chunks(read_section(stream, sections[section]))):
            key = solid_key(solid)
            if key in keys:
                geometry[key] = water_triangles(solid)
        require(keys <= geometry.keys(), f'section {section} WATER solid identity moved')
    for kind, distance, models in BODIES:
        keys = tuple(key for _, key in models)
        edges = boundary(tri for key in keys for tri in geometry[key])
        yield kind, keys, len(edges), bake(edges, distance)


def source(tracks):
    rows, blob = [], bytearray()
    files = (tracks / 'L5RA.BUN', tracks / 'STREAML5RA.BUN')
    baked = []
    if all(path.is_file() for path in files):
        try:
            baked = list(masks(tracks))
        except (FormatError, struct.error, OSError) as error:
            print(f'Palmont water masks unavailable: {error}', file=sys.stderr)
    for kind, keys, _, (bounds,nx,ny,pixels) in baked:
        compressed = zlib.compress(pixels,9)
        limits = ', '.join(f'{x:.9e}f' for x in bounds)
        for key in keys:
            rows.append(f'    {{0x{key:08x}u, WATER_{kind.upper()}, {nx}, {ny}, '
                        f'{len(blob)}, {len(compressed)}, {{{limits}}}}},\n')
        blob.extend(compressed)
    chunks = ['    "'+''.join(f'\\x{x:02x}' for x in blob[i:i+32])+'"\n'
              for i in range(0,len(blob),32)]
    return ('/* Generated from indexed WATER triangles. */\n'
            'static const unsigned char carbon_water_shore_bytes[] =\n' +
            (''.join(chunks) if chunks else '    ""\n') + ';\n'
            'static const CarbonWaterMask carbon_water_masks[] = {\n' +
            ''.join(rows) + '    {0}\n};\n')

"""The coast-placement link: Palmont road node 1014 to Rockport road node 784.

One shipped 32 x 40 m road piece (scene 1207 instance 185, solid in 1247,
collision pack 1512 instance 8) is copied along the straight between the nodes.
Each copy follows H(s, l): measured nonplanar end profiles, a Hermite centreline
and broad corrections matching the roads' fitted tangents. Render triangles
are refined on that surface; collision samples it on a shared world grid.
Materials, UVs and collision surface attributes come from the shipped donor.
"""
from dataclasses import replace
import math
import struct

from convert import Builder, aligned_payload
from formats import Chunk, chunks, require, u32
import c1_grid as grid
import c1_roads as roads
import c3_link as link
from c3_link import add, sub, mean, unit, render, physics, bounds
from ground import Pack, cross, dot
from region import children, collision_body, collision_tags, one

PALMONT, ROCKPORT = 1014, 5387        # merged road-graph nodes (Rockport's 784)
HOST = 965                            # native beach host, before extracting the deck scene
END_INSET = 6.                        # Palmont cut, on its road
ROCKPORT_INSET = -1.                  # asphalt beyond the curb, one metre past the native node
END_BLEND = 300.                      # tangent correction; curvature stays below gravity / (60 m/s)^2
END_DETAIL = 32.                      # short native asphalt tangent residual, not a long curb ridge
LINK_ROWS = (924, 925, 913, 2014, 1833)
KEY_BASE = 0xc3c0a500                 # solid keys of the copies (checked unused)
LATERALS = [x/2 for x in range(-32, 33)]
WALL_HALF = 17.                      # walls are opened 1 m beyond each deck edge
# Scenery with mesh triangles in the deck's driving volume (deck s0..s1, |l| <= 16 m, deck +0.3 to +4 m;
# props_tri, triangle-level): scene -> {instance: model name}. Palmont beach railings, benches and a palm at
# node 1014; Rockport windbreak trees, a tree filler, guard rails and the Speed60 sign at node 784.
DROP = {924: {7: 'XTu_PalmTallA', 114: 'XWu_BeachRailing8MA', 131: 'XWu_BeachRailing8MA'},
        925: {59: 'XOs_BenchParkWoodA', 61: 'XOs_BenchParkWoodA', 178: 'XWu_BeachRailing8MA',
              181: 'XWu_BeachRailing8MA'},
        1833: {56: 'XT_CT_Tree_Windbreak1', 205: 'XW_IronGuardRailA8m', 206: 'XW_IronGuardRailA8m',
               207: 'XW_IronGuardRailA8m', 208: 'XW_IronGuardRailA8m',
               211: 'XT_CT_FallTreeFillerB', 221: 'XT_CT_Tree_Windbreak1', 222: 'XT_CT_Tree_Windbreak1',
               223: 'XT_CT_Tree_Windbreak1', 243: 'XS_Speed60', 295: 'XW_IronGuardRailA8m',
               296: 'XW_IronGuardRailA8m', 297: 'XW_IronGuardRailA8m', 298: 'XW_IronGuardRailA8m',
               299: 'XW_IronGuardRailA8m'}}
DROP_SECTIONS = {964: (924,), 965: (925,), 1873: (1833,)}   # section -> its scenes in DROP
# This resident reflection sky must remain available by model key, but its fixed-world
# scenery draw is a second dome above the moving sky. Both native scenery gates exclude it.
HIDE = {2600: {1: 'SKY_SPECULAR'}}
# Native road/curb and shadow faces poking above the lowered approach. Clip just the deck footprint;
# retain their surrounding coast, material bindings and scene instances.
FLOOR_CUTS = {924: {82: 'TD_MU_Runoff_20_CHOP_I2', 87: 'RD_MU_Road_16_CHOP_I24_'},
              925: {79: 'TD_MU_Runoff_20_CHOP_I2', 81: 'RD_MU_Road_16_CHOP_I25_'},
              964: {4: 'TN_VeniceTerrain_09_CHO', 8: 'TN_VeniceTerrain_09_CHO'},
              1873: {2: 'TRN_CP_OilRefineryA_CHO', 17: 'TRN_CP_OilRefineryA_CHO'},
              1833: {88: 'TRN_CP_FishingVillage_R', 99: 'SHD_CP_FishingVillage_R', 244: 'TRN_CP_FishingVillage_R',
                     252: 'SHD_CP_FishingVillage_R'}}
# Mid-link zone 2014 (s 194-531) also draws Rockport's coast at node 784 (1873, with 2178/2320 from row 1833)
# and Palmont's beach terrain (978). The beach's texture sections remain in the middle row.
# Full coast prop providers do not fit the Palmont rows' world allowance; the far-view
# pass below selects the closed native panorama set instead.
# Side rails: Palmont's 4 m railing barrier XWu_RailingBarrier4M_1b (solid in the always-resident 2400: local
# x 0..4.062 along, y +-0.29 across, z 0..1.289 up), one instance every ~4 m on each deck edge.
RAIL_KEY, RAIL_LENGTH, RAIL_LATERAL = 0x5b2dad40, 4.062, 15.5
# The rails' collision: walls at the rail's inner face, 1 m under the deck to 3 m over it (the rail stands
# 1.29 m), flags 0x200 as 41,607 shipped barriers have (surface 0 of the deck copy's article).
RAIL_WALL, WALL_BELOW, WALL_ABOVE, WALL_FLAGS = 15.2, -1., 3., 0x200
# Rockport's coast panorama terrain PAN_TerrainFishV_02 (section 1597, 143 KB) is the ground of the coast trees,
# bushes and fishing-village props at node 784 (MW's own rows list it only from zones 1831/1832/1834/1837); rows
# 2014 and 1833 draw those props without it, so seen from the deck they float with nothing under them.
GROUND = 1597
SEAM_ROWS = {2014: (978, GROUND, 1873, 2178, 2211, 2214, 2320, 2407, 2450, 2454, 2507, 2550, 2554), 1833: (GROUND,)}
DECK_SECTION = 1900                  # unused scenery identity, no native beach props
CARBON_FAR = (998, 1094, 1095, 1096, 1097)
SHORE_SECTION, LANDMARK_SECTION = 1908, 1916
COAST_ROWS = (*LINK_ROWS, 1835, 1838)
OCEAN_SECTION, PALMONT_SHORE = 1940, 1989
PALMONT_HORIZON_ROWS = (1337, 1636)
# Scenes the next row draws. A section in a row is only loaded: its scenes are drawn when their own numbers are
# in the row too, so without these the far shore appears at once at the row change.
NEXT_ROW_SCENES = {2014: (292, 1591, 1592, 1594, 1595, 1799, 1833, 1839, 1879, 925, 938),
                   **{n: (292, 1591, 1592, 1594) for n in (924, 925, 913)}}
# Only these native panorama/ocean instances belong in the borrowed skyline.
PANORAMAS = {1591: (1980, (0, 1, 2)), 1592: (1982, (0, 1)),
             1594: (1983, (0, 1, 2, 3, 4)), 1595: (1984, (0, 1, 2, 4, 5)),
             1799: (1985, (1, 2, 3, 4, 5)), 1888: (1986, (0,)),
             1891: (1987, (2, 3, 4, 5, 6, 7, 8)), 1894: (1988, (0, 1, 2, 3, 4))}


def far_scenes(number):
    """The opposite shore stays detailed only while it is far from the current road row."""
    selected = {998, OCEAN_SECTION, 1094, 1096, LANDMARK_SECTION,
                *(dest for dest, _ in PANORAMAS.values())}
    if number in (924, 925, 913):
        selected.add(1597)
    else:
        selected.add(PALMONT_SHORE)
        if number in (2014, 1833):
            selected.add(SHORE_SECTION)
        if number != 2014:
            selected.add(1095)  # the muscle landmarks are now on the opposite shore
    if number in LINK_ROWS:
        # Keep the native downtown panorama visible from both approaches and the deck.
        selected.update({DECK_SECTION, 1897, 1898})
    return selected


def resource_inventory(index, stream):
    """Decode every LOD slot and texture directory; unresolved keys remain errors."""
    import c1_world as w
    from merge import read_section
    textures, solids, scenes = {}, {}, {}
    for section in index.sections:
        roots = chunks(read_section(stream, section))
        for root in roots:
            if root.kind == 0xb3300000:
                header = children(one(children(root), 0xb3310000))
                keys = [key for key, _ in struct.iter_unpack('<2I', one(header, 0x33310002).payload)]
                records = one(header, 0x33310004).payload
                position = 0
                for key in keys:
                    require(position+89 <= len(records) and u32(records, position+12) == key,
                            'far texture directory/record identity differs')
                    position += 89+records[position+88]
                    textures.setdefault(key, set()).add(section.number)
                require(position == len(records), 'far texture record extent differs')
            elif root.kind == w.SCENE:
                sc = w.scene_data(root)
                # All four native model slots, including the very-far LOD.
                keys = {u32(sc.models, m+offset) for m in range(0, len(sc.models), 72)
                        for offset in (24, 28, 32, 36)} - {0, 0xbe43edbb, 0x90f70174}
                scenes[sc.number] = (section.number, keys)
            elif root.kind == 0x80134000:
                directory = one(children(one(children(root), 0x80134001)), 0x134003).payload
                indexed = {key for key, _ in struct.iter_unpack('<2I', directory)}
                require(indexed == {link.solid_key(s) for s in link.solids([root])},
                        'far solid directory/object identity differs')
        for solid in link.solids(roots):
            key = link.solid_key(solid)
            table = [k for k, _ in struct.iter_unpack('<2I', one(children(solid), 0x134012).payload)]
            records = aligned_payload(one(children(one(children(solid), 0x80134100)), 0x134b02))
            # Diffuse effect 0 samples only +24. Its opacity-table slot can name
            # an absent, unused source texture. Other declarations retain all five slots.
            tex = {table[slot] for p in range(0, len(records), 144)
                   for slot in records[p+24:p+(25 if u32(records, p+48) == 0 else 29)]}
            solids.setdefault(key, {})[section.number] = tex
    return textures, solids, scenes


def dependency_closure(entries, scene_numbers, inventory, sizes):
    """Close selected scenes against decoded providers, without treating a miss as a hit."""
    textures, solids, scenes = inventory
    have = set(entries) | {2400, 2500, 2600}
    for number in scene_numbers:
        require(number in scenes, f'far scene {number}: no decoded scene')
        home, models = scenes[number]
        require(home in have and number in entries, f'far scene {number}: not selected')
        for key in sorted(models):
            providers = solids.get(key, {})
            require(providers, f'far scene {number}: unresolved model {key:08X}')
            home = min(providers, key=lambda n: (n not in have, sizes[n], n))
            have.add(home)
            for texture in sorted(providers[home]):
                homes = textures.get(texture, set())
                require(homes, f'far scene {number}: unresolved texture {texture:08X}')
                have.add(min(homes, key=lambda n: (n not in have, sizes[n], n)))
    return have - {2400, 2500, 2600}


def known_provider_misses(entries, inventory):
    """Count absent known providers separately from pre-existing unindexed native keys."""
    textures, solids, scenes = inventory
    have = set(entries) | {2400, 2500, 2600}
    models, maps = set(), set()
    for home, keys in scenes.values():
        if home not in have:
            continue
        for key in keys:
            providers = solids.get(key, {})
            loaded = providers.keys() & have
            if providers and not loaded:
                models.add(key)
            for provider in loaded:
                for texture in providers[provider]:
                    homes = textures.get(texture, set())
                    if homes and not homes & have:
                        maps.add(texture)
    return len(models)+len(maps)


def scene_subset(scene, keep, number):
    """Move only chosen instances, their LOD rows and their own native sidecars."""
    trimmed = link.drop_scene(scene, set(range(len(scene.instances)//96))-set(keep))
    instances = bytearray(trimmed.instances)
    used = sorted({struct.unpack_from('<h', instances, p+84)[0]
                   for p in range(0, len(instances), 96)})
    remap = {old: new for new, old in enumerate(used)}
    for p in range(0, len(instances), 96):
        old = struct.unpack_from('<h', instances, p+84)[0]
        struct.pack_into('<h', instances, p+84, remap[old])
    header = bytearray(trimmed.header)
    struct.pack_into('<I', header, 12, number)
    return replace(trimmed, header=bytes(header), instances=bytes(instances),
                   models=b''.join(scene.models[m*72:(m+1)*72] for m in used))


def split_deck(index, stream):
    """Extract deck copies/rails; retain beach scenery and collision in their native homes."""
    import c1_world as w
    from merge import read_section
    require(DECK_SECTION not in {s.number for s in index.sections}, 'deck scene identity occupied')
    host = next(s for s in index.sections if s.number == HOST)
    beach, deck = Builder(0), Builder(0)
    moved = set()
    for root in chunks(read_section(stream, host)):
        if root.kind == w.SCENE and w.scene_data(root).number == HOST:
            sc = w.scene_data(root)
            selected = []
            for i in range(len(sc.instances)//96):
                row = sc.instances[i*96:(i+1)*96]
                key = u32(sc.models, struct.unpack_from('<h', row, 84)[0]*72+24)
                if KEY_BASE <= key < KEY_BASE+64 or key == RAIL_KEY:
                    selected.append(i)
                    moved.add(key)
            require(selected and RAIL_KEY in moved, 'deck copies/rails absent from beach host')
            native = scene_subset(sc, set(range(len(sc.instances)//96))-set(selected), HOST)
            isolated = scene_subset(sc, selected, DECK_SECTION)
            beach.pad(128)
            beach.data += link.scene_chunk(native, beach.position).encode()
            deck.pad(128)
            deck.data += link.scene_chunk(isolated, deck.position).encode()
        elif root.kind == 0x80134000 and any(KEY_BASE <= link.solid_key(s) < KEY_BASE+64
                                               for s in link.solids([root])):
            require(all(KEY_BASE <= link.solid_key(s) < KEY_BASE+64 for s in link.solids([root])),
                    'mixed native/deck solid pack')
            w.append_at_residue(deck, root)
        else:
            w.append_at_residue(beach, root)
    index.sections.append(host.replace(number=DECK_SECTION, size=len(deck.data)))
    return {HOST: bytes(beach.data), DECK_SECTION: bytes(deck.data)}


def subset_section(scenes, solids, position=0):
    """Serialize only the selected scenes' LOD solids, with a closed local directory."""
    import c1_world as w
    out = Builder(position)
    keys = {u32(sc.models, p+off) for sc in scenes
            for p in range(0, len(sc.models), 72) for off in (24, 28, 32, 36)} - {0, 0xbe43edbb, 0x90f70174}
    require(keys <= solids.keys(), 'borrowed scenery has unresolved local solids')
    for sc in scenes:
        out.pad(128)
        out.data += link.scene_chunk(sc, out.position).encode()
    out.pad(128)
    body = Builder(out.position+8)
    info = bytearray(144)  # the game writes a 144-byte struct here; a shorter header corrupts the next chunks
    struct.pack_into('<2I', info, 8, 29, len(keys))
    body.pad(16)
    body.add(0x80134001, b''.join(c.encode() for c in (
        Chunk(0x134002, bytes(info)),
        Chunk(0x134003, b''.join(struct.pack('<2I', k, 0) for k in sorted(keys))),
        Chunk(0x80134008, b''))))
    for key in sorted(keys):
        w.append_at_residue(body, solids[key])
    out.data += Chunk(0x80134000, bytes(body.data), out.position).encode()
    return bytes(out.data)


def borrowed_scenery(index, stream):
    """Native skyline, ocean without flare cards, and the bounded Palmont shore."""
    import c1_world as w
    from merge import read_section
    scenes, solids = {}, {}
    for section in index.sections:
        roots = chunks(read_section(stream, section))
        for root in roots:
            if root.kind == w.SCENE:
                sc = w.scene_data(root)
                scenes[sc.number] = sc
        for solid in link.solids(roots):
            solids.setdefault(link.solid_key(solid), solid)
    template = next(s for s in index.sections if s.number == 999)
    replacements = {}
    selections = [(999, OCEAN_SECTION, (3, 5)),  # buoy and fog; the crossing's one sea is Rockport's (1986)
                  *((source, dest, keep) for source, (dest, keep) in PANORAMAS.items())]
    for source, dest, keep in selections:
        require(dest not in scenes and dest not in {s.number for s in index.sections},
                'borrowed scene/archive identity occupied')
        sc = scenes[source]
        if source == 999:
            require(all(model_name(sc, i).startswith('PAN_Lights_Island') for i in (0, 1)),
                    'island flare identities moved')
        else:
            require(all(model_name(sc, i).startswith(('PAN_', 'TRN_Ocean')) for i in keep),
                    'panorama subset identity moved')
        replacements[dest] = subset_section([scene_subset(sc, keep, dest)], solids)
        index.sections.append(template.replace(number=dest, size=len(replacements[dest])))
    shore = []
    for source in (965, 978, 924, 925):
        sc = scenes[source]
        keep = set(range(len(sc.instances)//96)) if source in (965, 978) else {
            i for i in range(len(sc.instances)//96)
            if u32(sc.models, struct.unpack_from('<h', sc.instances, i*96+84)[0]*72+24)
            in (0xe9a19c1a, 0xe9a10fb9)}
        require(len(keep) == {965: 16, 978: 13, 924: 1, 925: 1}[source], 'shore subset identity moved')
        trimmed = scene_subset(sc, keep, PALMONT_SHORE)
        require(all(c.kind == 0x3410d or not c.payload for c in trimmed.extras),
                'borrowed shore has undecoded scene bindings')
        shore.append(trimmed)
    require(PALMONT_SHORE not in scenes and PALMONT_SHORE not in {s.number for s in index.sections},
            'shore scene/archive identity occupied')
    # The borrowed road has no physics spawns. Keep its per-instance lighting rows;
    # all model transforms/heights stay native. Rebuild the tree after concatenation.
    combined = w.scene_data(w.combine_scenes([replace(sc, extras=()) for sc in shore], PALMONT_SHORE, 0))
    extras = (Chunk(0x3410d, b''.join(one(sc.extras, 0x3410d).payload for sc in shore)),)
    combined = replace(combined, extras=extras, precull=bytes(len(combined.precull)))
    replacements[PALMONT_SHORE] = subset_section([combined], solids)
    index.sections.append(template.replace(number=PALMONT_SHORE, size=len(replacements[PALMONT_SHORE])))
    return replacements


def split_far_scenery(index, stream):
    """Keep native archives unchanged for native rows; borrow terrain without near walls/cards."""
    import c1_world as w
    from merge import read_section
    replacements = borrowed_scenery(index, stream)
    # 1097's PAN_Muscle_Landmarks02 is 37 flat building fronts whose feet end 14-43 m above the sea. Carbon shows them
    # only over nearer buildings; from the bridge nothing hides the feet, so they hang in the air (seen 2026-12-24).
    for source, destination, excluded in ((1597, SHORE_SECTION, {3: 'PAN_CP_FishVillage_01'}),
                                           (1097, LANDMARK_SECTION, {0: 'PAN_Muscle_Docklights',
                                                                     1: 'PAN_Muscle_Landmarks02'})):
        require(destination not in {s.number for s in index.sections}, 'far subset identity occupied')
        section = next(s for s in index.sections if s.number == source)
        out = Builder(0)
        for root in chunks(read_section(stream, section)):
            if root.kind == w.SCENE:
                scene = w.scene_data(root)
                for i, name in excluded.items():
                    require(model_name(scene, i) == name, 'far subset model identity moved')
                keep = set(range(len(scene.instances)//96))-excluded.keys()
                out.pad(128)
                out.data += link.scene_chunk(scene_subset(scene, keep, destination), out.position).encode()
            else:
                w.append_at_residue(out, root)
        index.sections.append(section.replace(number=destination, size=len(out.data)))
        replacements[destination] = bytes(out.data)
    return replacements


def corridor_nodes(index):
    """Read the serialized road endpoints, rather than relying on an allocation plan."""
    import c1_world as w
    raw = collision_body(one(index.parts, w.MAP))
    return roads._reader(raw)[2]


def corridor_cells(index, start=-32):
    """Precull camera cells (32 m, on the native 1024 m torus) from a station to past Rockport's end."""
    origin, length, along, across = frame(corridor_nodes(index))
    cells = set()
    # Cover the full road width, chase-camera displacement and end-camera overhang.
    for station in range(start, math.ceil(length)+33):
        for lateral in range(-40, 41):
            px = origin[0]+along[0]*station+across[0]*lateral
            pz = origin[2]+along[2]*station+across[2]*lateral
            cells.add(((int(-px) >> 5) & 31)*32+((int(pz) >> 5) & 31))
    return cells


def open_far_precull(index, stream):
    """Retain the far shore across the corridor's camera cells on the native torus."""
    import c1_world as w
    from merge import read_section
    cells = corridor_cells(index)
    section = next(s for s in index.sections if s.number == 1597)
    out = Builder(0)
    for root in chunks(read_section(stream, section)):
        if root.kind == w.SCENE:
            scene = w.scene_data(root)
            require(scene.number == 1597, 'unexpected far terrain scene')
            masks = bytearray(scene.precull)
            selectors = {struct.unpack_from('<h', scene.instances, p+28)[0]
                         for p in range(0, len(scene.instances), 96)}
            for selector in selectors:
                require(0 <= selector < len(masks)//128, 'far precull selector outside rows')
                for cell in cells:
                    masks[selector*128+cell//8] &= ~(1 << (cell & 7))
            out.pad(128)
            out.data += link.scene_chunk(replace(scene, precull=bytes(masks)), out.position).encode()
        else:
            w.append_at_residue(out, root)
    return {1597: bytes(out.data)}


def precull_hidden(scene, points):
    """Native 0079FA60's bit test, applied independently to sampled render camera points."""
    hidden = 0
    for p in range(0, len(scene.instances), 96):
        selector = struct.unpack_from('<h', scene.instances, p+28)[0]
        require(0 <= selector < len(scene.precull)//128, 'far precull selector outside rows')
        for x, y in points:
            bit = ((int(y) >> 5) & 31)*32+((int(x) >> 5) & 31)
            hidden += bool(scene.precull[selector*128+bit//8] & (1 << (bit & 7)))
    return hidden


def check_far_precull(index, stream):
    import c1_world as w
    from merge import read_section
    nodes = corridor_nodes(index)
    a, b = nodes[1014], nodes[5387]
    distance = math.hypot(b[0]-a[0], b[2]-a[2])
    dx, dz = (b[0]-a[0])/distance, (b[2]-a[2])/distance
    points = [(a[2]+dz*s+dx*l, -(a[0]+dx*s-dz*l))
              for s in range(math.ceil(distance)+1) for l in range(-24, 25, 2)]
    hidden = {}
    for section in index.sections:
        if section.number not in (1597, 1908, 998, 1094, 1095, 1096, 1916, 1900,
                                  1940, 1989, 1980, 1982, 1983, 1984, 1985, 1986, 1987, 1988):
            continue
        for root in chunks(read_section(stream, section)):
            if root.kind == w.SCENE:
                scene = w.scene_data(root)
                hidden[scene.number] = precull_hidden(scene, points)
    require(len(hidden) == 18 and not any(hidden.values()), f'far corridor precull hides samples: {hidden}')
    return dict(camera_points=len(points), hidden=hidden)


def far_view(tracks, step=3):
    """Ordered native far-shore build; step is used only for intermediate proof artifacts."""
    import c1_world as w
    from merge import load_index
    index, stream, _ = load_index(tracks, 'L5RA')
    replacements = open_far_precull(index, stream)
    if step >= 2:
        replacements.update(split_deck(index, stream))
    # The extracted deck has the same complete provider set as its former host.
    # Re-read its serialized bytes before computing texture closure.
    link.rewrite(tracks, index, stream, replacements, {})
    index, stream, _ = load_index(tracks, 'L5RA')
    if step >= 3:
        replacements = split_far_scenery(index, stream)
        link.rewrite(tracks, index, stream, replacements, {})
        index, stream, _ = load_index(tracks, 'L5RA')
    inventory = resource_inventory(index, stream)
    sizes = {s.number: s.size for s in index.sections}
    table = w.vis.read(w.vis.payload_of(index))
    changes = {}
    for row in table.rows:
        if step >= 3 and row.number in PALMONT_HORIZON_ROWS:
            entries = set(row.entries) | {PALMONT_SHORE}
            required = {PALMONT_SHORE}
            closed = dependency_closure(entries, required, inventory, sizes)
            # Later providers can also supply textures that the greedy pass loaded
            # earlier. Drop redundant archives (including their scenery) from these rows.
            for number in sorted(closed-entries, key=lambda n: (-sizes[n], n)):
                smaller = closed-{number}
                if dependency_closure(smaller, required, inventory, sizes) == smaller:
                    closed = smaller
            require(sum(sizes.get(n, 0) for n in closed | {2400, 2600} if n != 2500)
                    <= w.POOL_BYTES, f'far row {row.number}: exceeds world pool')
            changes[row.number] = closed
        elif row.number in COAST_ROWS:
            entries = set(row.entries)
            required = {1597} if row.number in LINK_ROWS else set()
            entries.update(required)
            if step >= 2:
                if row.number in LINK_ROWS:
                    entries.add(DECK_SECTION)
                    required.add(DECK_SECTION)
                if row.number == 1833:
                    entries.discard(HOST)
            if step >= 3:
                entries.difference_update({1597, 999, 1888, *CARBON_FAR})  # 1888 is the same sheet as 1986
                required = far_scenes(row.number)
                entries.update(required)
                entries.update(NEXT_ROW_SCENES.get(row.number, ()))
            closed = dependency_closure(entries, required, inventory, sizes)
            if row.number in (1833, 1835, 1838):
                # Close known dependencies of incidental provider scenes too.
                # Pre-existing unindexed native keys remain separately classified.
                textures, solids, scenes = inventory
                while True:
                    have = closed | {2400, 2500, 2600}
                    additions = set()
                    for home, keys in scenes.values():
                        if home not in have:
                            continue
                        for key in keys:
                            providers = solids.get(key, {})
                            loaded = providers.keys() & have
                            if providers and not loaded:
                                additions.add(min(providers, key=lambda n: (sizes[n], n)))
                            for provider in loaded:
                                for texture in providers[provider]:
                                    homes = textures.get(texture, set())
                                    if homes and not homes & have:
                                        additions.add(min(homes, key=lambda n: (sizes[n], n)))
                    if not additions:
                        break
                    closed.update(additions)
            require(sum(sizes.get(n, 0) for n in closed | {2400, 2600}) <= w.POOL_BYTES,
                    f'far row {row.number}: exceeds world pool')
            changes[row.number] = closed
    replacements = {}
    if step >= 3:
        replacements, entries = far_beach(index, stream, inventory, sizes, changes[2014])
        changes[2014] = entries
        for number in (924, 925, 913):
            changes[number] = changes[number] | {FAR_BEACH}
            require(sum(sizes.get(n, 0) for n in changes[number] | {2400, 2600})+len(replacements[FAR_BEACH])
                    <= w.POOL_BYTES, f'far row {number}: exceeds world pool')
    link.rewrite(tracks, index, stream, replacements,
                 {w.vis.CONTAINER: rows_replaced(w.vis.payload_of(index), changes)})


# Palmont's shore as seen from mid-bridge: row 2014 has no room for its archives (about 11 MB), so without this the
# beach appears 200 m ahead at the row change. Street furniture is left out.
FAR_BEACH, FAR_BEACH_SCENES = 1990, (908, 913, 915, 920, 924, 928, 948, 953, 955, 960, 964, 968)
FAR_BEACH_SKIP, FAR_BEACH_MARGIN, FAR_BEACH_END = ('XO', 'XS'), 120000, 130


def far_beach(index, stream, inventory, sizes, entries):
    """Lowest-LOD copy of the shore whose textures the row already loads, largest shapes per byte first."""
    import c1_world as w
    from merge import read_section
    textures, providers, _ = inventory
    require(FAR_BEACH not in {s.number for s in index.sections}, 'far beach identity occupied')
    have = set(entries) | {2400, 2500, 2600}
    scenes, solids, weight = {}, {}, {}
    for section in index.sections:
        roots = chunks(read_section(stream, section))
        for root in roots:
            if root.kind == w.SCENE:
                sc = w.scene_data(root)
                if sc.number in FAR_BEACH_SCENES:
                    scenes[sc.number] = sc
        for solid in link.solids(roots):
            key = link.solid_key(solid)
            solids.setdefault(key, solid)
            weight.setdefault(key, len(solid.payload)+160)
    def closed(key):
        maps = next(iter(providers[key].values()))
        return all(textures.get(t, set()) & have for t in maps)
    choice, extent = {}, {}
    for number, sc in scenes.items():
        for i in range(len(sc.instances)//96):
            m = struct.unpack_from('<h', sc.instances, i*96+84)[0]
            keys = [k for k in struct.unpack_from('<4I', sc.models, m*72+24) if k in solids]
            if not keys or model_name(sc, i).upper().startswith(FAR_BEACH_SKIP):
                continue
            low = min(keys, key=lambda k: weight[k])
            if closed(low):
                box = struct.unpack_from('<6f', sc.instances, i*96)
                choice[number, i] = low
                extent[low] = extent.get(low, 0.)+math.dist(box[:3], box[3:])
    room = w.POOL_BYTES-sum(sizes.get(n, 0) for n in (set(entries) | {2400, 2600}))-FAR_BEACH_MARGIN
    taken = set()
    for key in sorted(extent, key=lambda k: (-extent[k]/weight[k], k)):
        cost = weight[key]+sum(200 for k in choice.values() if k == key)
        if cost <= room:
            taken.add(key)
            room -= cost
    parts = []
    for number in FAR_BEACH_SCENES:
        keep = {i for (n, i), key in choice.items() if n == number and key in taken}
        if not keep:
            continue
        sc = scene_subset(scenes[number], keep, FAR_BEACH)
        models = bytearray(sc.models)
        for p in range(0, len(models), 72):
            low = min((k for k in struct.unpack_from('<4I', models, p+24) if k in solids), key=lambda k: weight[k])
            struct.pack_into('<4I', models, p+24, low, low, low, low)
        instances = bytearray(sc.instances)
        for p in range(0, len(instances), 96):
            struct.pack_into('<I', instances, p+92, 0)  # no per-instance lighting sidecar on this copy
        parts.append(replace(sc, models=bytes(models), instances=bytes(instances), extras=()))
    while len(parts) > 1:
        parts = [w.scene_data(w.combine_scenes(parts[i:i+5], FAR_BEACH, 0)) for i in range(0, len(parts), 5)]
    # The next row (from station 194) needs about half a second to load the real shore. The copy stays drawn until
    # FAR_BEACH_END, then is hidden for every other camera cell so the two never overlap close up.
    mask = bytearray(b'\xff'*128)
    for cell in corridor_cells(index, FAR_BEACH_END):
        mask[cell//8] &= ~(1 << (cell & 7))
    scene = replace(parts[0], precull=bytes(mask)*(len(parts[0].precull)//128))
    data = subset_section([scene], solids)
    template = next(s for s in index.sections if s.number == 999)
    index.sections.append(template.replace(number=FAR_BEACH, size=len(data)))
    entries = set(entries) | {FAR_BEACH}
    cost = sum(sizes.get(n, 0) for n in entries | {2400, 2600})+len(data)
    require(cost <= w.POOL_BYTES, f'far beach: {cost} exceeds world pool')
    print(f'COAST far beach: {len(scene.instances)//96} of {len(choice)} instances, {len(taken)} models, {len(data)} bytes, row {cost}')
    return {FAR_BEACH: data}, entries


def rows_replaced(payload, changes):
    """Replace complete row memberships (including removals), preserving native capacities."""
    import visibility as vis
    table = vis.read(payload)
    rows = []
    for row in table.rows:
        if row.number in changes:
            entries = tuple(sorted(changes[row.number]))
            require(len(entries) <= 127, 'far row exceeds signed cap')
            header = bytearray(row.header)
            header[15] = max(row.cap, len(entries))
            struct.pack_into('<h', header, 16, len(entries))
            # Spare bytes fill the original capacity when a dependency is removed.
            spare = bytes(2+2*(header[15]-len(entries)))
            row = replace(row, header=bytes(header), entries=entries, spare=spare)
        rows.append(row.encode())
    out = Builder(8)
    for part in table.parts:
        if part.kind == vis.SELECTORS:
            out.add(part.kind, b''.join(table.selectors), 16)
        else:
            out.add(part.kind, b''.join(rows) if part.kind == vis.ROWS else part.payload)
    return bytes(out.data)


def check_next_rows(index):
    """A scene first listed in the next row pops up at the row change."""
    import c1_world as w
    rows = {r.number: set(r.entries) for r in w.vis.read(w.vis.payload_of(index)).rows}
    drawn = {2014: {292, 1591, 1592, 1594, 1595, 1799, 1833, 1839, 1879, 925, 938},
             **{n: {292, 1591, 1592, 1594} for n in (924, 925, 913)}}
    for number, wanted in drawn.items():
        require(wanted <= rows[number], f'far row {number}: scenes appear at the row change {sorted(wanted-rows[number])}')


def check_one_sea(index, stream):
    """Two sea sheets at one height show as two tones of water with an edge between them."""
    import c1_world as w
    from merge import read_section
    seas = {}
    for section in index.sections:
        for root in chunks(read_section(stream, section)):
            if root.kind == w.SCENE:
                sc = w.scene_data(root)
                seas[sc.number] = sum('_Ocean_' in model_name(sc, i) for i in range(len(sc.instances)//96))
    rows = {r.number: set(r.entries) for r in w.vis.read(w.vis.payload_of(index)).rows}
    for number in (924, 925, 913, 2014, 1833, 1835, 1838):
        count = sum(seas.get(n, 0) for n in rows[number])
        require(count == 1, f'far row {number}: {count} seas drawn')


def check_far_rows(index, stream):
    """Independent written-row proof: draw selection, all LOD providers, deck keys and pool."""
    import c1_world as w
    textures, solids, scenes = resource_inventory(index, stream)
    sizes = {s.number: s.size for s in index.sections}
    rows = {r.number: set(r.entries) for r in w.vis.read(w.vis.payload_of(index)).rows}
    # Fixed acceptance set, independent of the writer's additions and closure choices.
    expected = {n: {998, 1940, 1094, 1096, 1916, 1980, 1982, 1983, 1984, 1985, 1986, 1987, 1988} for n in (924, 925, 913, 2014, 1833, 1835, 1838)}
    for number in (924, 925, 913):
        expected[number].update({1597, 1897, 1898, 1900})
    expected[2014].update({1897, 1898, 1900, 1908, 1989})
    expected[1833].update({1095, 1897, 1898, 1900, 1908, 1989})
    for number in (1835, 1838):
        expected[number].update({1095, 1989})
    expected.update({1337: {1989}, 1636: {1989}})
    result = {}
    for number, wanted in expected.items():
        entries = rows[number]
        missing = wanted-entries
        require(not missing, f'far row {number}: missing scenes {sorted(missing)}')
        if number == 1833:
            require(965 not in entries, 'far row 1833: still depends on native beach host 965')
        require(999 not in entries, f'far row {number}: borrowed island-flare cards')
        require(1097 not in entries, f'far row {number}: borrowed dock-light cards')
        if number in (924, 925, 913, 2014):
            require(1095 not in entries, f'far row {number}: near muscle panorama walls')
        if number in (2014, 1833, 1835, 1838):
            require(1597 not in entries, f'far row {number}: near fishing-village panorama walls')
        have = entries | {2400, 2500, 2600}
        model_count, texture_count = 0, 0
        for scene in sorted(wanted):
            home, keys = scenes[scene]
            require(home in have, f'far row {number}: scene {scene} archive missing')
            for key in keys:
                loaded = set(solids.get(key, {})) & have
                require(loaded, f'far row {number}: missing model {key:08X}')
                model_count += 1
                for home in loaded:
                    for texture in solids[key][home]:
                        require(textures.get(texture, set()) & have,
                                f'far row {number}: missing texture {texture:08X}')
                        texture_count += 1
        deck_keys = scenes[1900][1]
        require({0xc3c0a500+i for i in range(19)} | {0x5b2dad40} <= deck_keys,
                f'far row {number}: deck copies/rails missing')
        beach_keys = scenes[965][1]
        require(not any(0xc3c0a500 <= key < 0xc3c0a540 for key in beach_keys),
                'beach still contains deck model rows')
        cost = sum(sizes.get(n, 0) for n in have if n != 2500)
        require(cost <= 71680000, f'far row {number}: {cost} exceeds 71680000-byte world allowance')
        misses = known_provider_misses(entries, (textures, solids, scenes))
        if number in (1833, 1835, 1838):
            require(misses == 0, f'far row {number}: {misses} known-provider misses')
        result[number] = dict(bytes=cost, margin=71680000-cost,
                              models=model_count, textures=texture_count, known_provider_misses=misses)
    return result


def frame(nodes):
    a, b = nodes[PALMONT], nodes[ROCKPORT]
    d = math.hypot(b[0]-a[0], b[2]-a[2])
    x = ((b[0]-a[0])/d, 0., (b[2]-a[2])/d)
    return a, d, x, (x[2], 0., -x[0])


def ground_profile(world, origin, x, z, s, ref):
    """Collision height across the deck end at station s, for every lateral."""
    out = []
    for l in LATERALS:
        p = (origin[0]+x[0]*s+z[0]*l, origin[2]+x[2]*s+z[2]*l)
        hit = world.find_face_below(p[0], p[1], ref+8.)
        require(hit is not None, 'link end has no road across the deck width')
        out.append(hit.height)
    return out


def ground_grades(world, origin, x, z, s, ref):
    """Fit the road face tangents across the width, without differentiating across a curb step.

    Extending a 10 cm curb's one-metre finite difference over a long vertical curve creates a
    narrow multi-metre ridge. An affine tangent field follows the road's broad crossfall instead.
    """
    grades = []
    for l in LATERALS:
        px, pz = origin[0]+x[0]*s+z[0]*l, origin[2]+x[2]*s+z[2]*l
        hit = world.find_face_below(px, pz, ref+8.)
        require(hit is not None, 'link tangent has no road')
        if hasattr(hit, 'face'):
            a, b, c = hit.face.vertices
            u, v = sub(b, a), sub(c, a)
            nx, ny, nz = (u[1]*v[2]-u[2]*v[1], u[2]*v[0]-u[0]*v[2], u[0]*v[1]-u[1]*v[0])
            require(abs(ny) > 1e-9, 'link tangent is vertical')
            grades.append(-(nx*x[0]+nz*x[2])/ny)
        else:                       # asset-free analytic road fixtures
            a = world.find_face_below(px-.5*x[0], pz-.5*x[2], ref+8.)
            b = world.find_face_below(px+.5*x[0], pz+.5*x[2], ref+8.)
            grades.append(b.height-a.height)
    mean_grade = sum(grades)/len(grades)
    cross = sum(l*g for l, g in zip(LATERALS, grades))/sum(l*l for l in LATERALS)
    return [mean_grade+cross*l for l in LATERALS]


def interp(values, l):
    k = min(max(int(math.floor((l-LATERALS[0])*2)), 0), len(LATERALS)-2)
    t = (l-LATERALS[k])*2
    return values[k]+(values[k+1]-values[k])*t


class Deck:
    """H(s, l): measured road heights and tangents, joined by broad vertical curves."""

    def __init__(self, world, nodes, grades=None):
        self.origin, self.length, self.x, self.z = frame(nodes)
        # The old Rockport cut was on the sidewalk, six metres before the road node:
        # its centre crossed a 10 cm curb immediately beyond the end of the deck.
        self.s0, self.s1 = END_INSET, self.length-ROCKPORT_INSET
        self.a = ground_profile(world, self.origin, self.x, self.z, self.s0, nodes[PALMONT][1])
        self.b = ground_profile(world, self.origin, self.x, self.z, self.s1, nodes[ROCKPORT][1])
        self.ha, self.hb = interp(self.a, 0.), interp(self.b, 0.)
        self.grades = grades or (.06, -.06)
        self.ga = ground_grades(world, self.origin, self.x, self.z, self.s0, nodes[PALMONT][1])
        self.gb = ground_grades(world, self.origin, self.x, self.z, self.s1, nodes[ROCKPORT][1])
        self.rail_ranges = {side: (self.s0, self.s1) for side in (-1, 1)}
        self.mouths = ([self.s0]*len(LATERALS), [self.s1]*len(LATERALS))
        self.rail_joins = {}
        self.gb_local = [0.]*len(LATERALS)

    def cut(self, end, l):
        return interp(self.mouths[end], l)

    def station(self, s, l):
        """Warp only the end copies to the decoded kerbs; interior seams stay square."""
        span = pieces(self)[1]
        for end, cut, sign in ((0, self.s0, 1), (1, self.s1, -1)):
            distance = (s-cut)*sign
            if distance < span:
                return s+(self.cut(end, l)-cut)*(1-distance/span)
        return s

    def parameter(self, s, l):
        span = pieces(self)[1]
        for end, cut, sign in ((0, self.s0, 1), (1, self.s1, -1)):
            boundary = self.cut(end, l)
            seam = cut+sign*span
            if (s-seam)*sign < 0:
                return cut+(s-boundary)*span/(span-sign*(boundary-cut))
        return s

    def centre(self, s):
        span = self.s1-self.s0
        t = (s-self.s0)/span
        h00, h10, h01, h11 = 2*t**3-3*t**2+1, t**3-2*t**2+t, -2*t**3+3*t**2, t**3-t**2
        return h00*self.ha+h10*span*self.grades[0]+h01*self.hb+h11*span*self.grades[1]

    def height(self, s, l):
        s = self.parameter(s, l)
        # Collision overlaps extend beyond the render kerb. Continue the fitted
        # native tangent there; the Hermite's uncorrected exterior would reintroduce
        # the old fixed-grade break over that overlap.
        if s < self.s0:
            return interp(self.a, l)+(s-self.s0)*interp(self.ga, l)
        if s > self.s1:
            return interp(self.b, l)+(s-self.s1)*(interp(self.gb, l)+interp(self.gb_local, l))
        w = (s-self.s0)/(self.s1-self.s0)
        cross = ((interp(self.b, l)-self.hb)-(interp(self.a, l)-self.ha))/(self.s1-self.s0)
        h = (self.centre(s)+(1-w)*(interp(self.a, l)-self.ha)
             + w*(interp(self.b, l)-self.hb))
        # Quintic correction: endpoint value and second derivative zero, first
        # derivative one; value and both derivatives zero at the inner end.
        for distance, delta in ((s-self.s0, interp(self.ga, l)-self.grades[0]-cross),
                                (self.s1-s, self.grades[1]+cross-interp(self.gb, l))):
            if 0. <= distance < END_BLEND:
                t = distance/END_BLEND
                h += delta*END_BLEND*(t-6*t**3+8*t**4-3*t**5)
        distance = self.s1-s
        if 0. <= distance < END_DETAIL:
            t = distance/END_DETAIL
            h -= interp(self.gb_local, l)*END_DETAIL*(t-6*t**3+8*t**4-3*t**5)
        return h

    def point(self, s, l, h=0.):
        o = self.origin
        return (o[0]+self.x[0]*s+self.z[0]*l, self.height(s, l)+h, o[2]+self.x[2]*s+self.z[2]*l)

    def normal(self, s, l):
        e = .05
        ds = (self.height(s+e, l)-self.height(s-e, l))/(2*e)
        dl = (self.height(s, l+e)-self.height(s, l-e))/(2*e)
        n = (-ds*self.x[0]-dl*self.z[0], 1., -ds*self.x[2]-dl*self.z[2])
        return unit(n)


class Donor:
    """Donor physics point -> (fraction along, lateral, residual height)."""

    def __init__(self, high, low):
        self.lc, hc = mean(low), mean(high)
        self.x = unit((hc[0]-self.lc[0], 0., hc[2]-self.lc[2]))
        self.z = (self.x[2], 0., -self.x[0])
        self.rise = hc[1]-self.lc[1]
        def line(cut):
            (ua, la), (ub, lb) = (self.ul(cut[0]), self.ul(cut[-1]))
            return lambda l: ua+(l-la)*(ub-ua)/(lb-la)
        self.low, self.high = line(low), line(high)

    def ul(self, p):
        d = sub(p, self.lc)
        return dot(d, self.x), dot(d, self.z)

    def canonical(self, p):
        u, l = self.ul(p)
        lo, hi = self.low(l), self.high(l)
        f = (u-lo)/(hi-lo)
        return f, l, p[1]-self.lc[1]-self.rise*f


def pieces(deck):
    count = math.ceil((deck.s1-deck.s0)/40.)
    step = (deck.s1-deck.s0)/count
    return [deck.s0+i*step for i in range(count)], step


def mapper(deck, donor, start, step):
    def move(p):
        f, l, h = donor.canonical(p)
        # Continuous flattening at the donor's slightly irregular cuts, also for new edge midpoints.
        f = min(1., max(0., (f-.01)/.98))
        return deck.point(deck.station(start+f*step, l), l, h)
    move.deck = deck
    if any(abs(deck.station(s, l)-s) > 1e-8 for s in (start, start+step) for l in LATERALS):
        move.lateral = lambda p: donor.canonical(p)[1]
    return move


def collision_mapper(deck, donor, start, step, vertices):
    """Collision vertices exactly on H(s, l), without the donor's residual height.

    The donor's collision strips store a shared vertex up to 1/128 m apart (its own
    grid), which the residual carried onto the deck as an 8-9 mm step every quarter
    piece. Here each vertex snaps to the first donor vertex within 2 cm (strips that
    share it get one identical world point and quantize alike), and the cut rows snap
    to fractions 0/1 and whole-metre laterals (the donor's cut vertices lie within 0.15 m
    of them): consecutive copies share their seam vertices, and the end rows sit on the
    measured road."""
    reps = []
    for v in vertices:
        if not any(abs(v[0]-r[0]) < .02 and abs(v[2]-r[2]) < .02 for r in reps):
            reps.append(v)

    def move(p):
        rep = next((r for r in reps if abs(p[0]-r[0]) < .02 and abs(p[2]-r[2]) < .02), p)
        f, l, _ = donor.canonical(rep)
        if min(abs(f), abs(f-1.)) < .01:    # a cut row: both copies at a seam take one integer lateral
            f, l = round(f), float(round(l))
        return deck.point(deck.station(start+f*step, l), l)
    return move


def close_edges(lists, near=.002):
    """Give each triangle every other vertex that lies on its edges.

    A triangle that refines on its own error leaves its neighbour's edge straight. Once bent onto the
    deck that is a slit (28 mm at worst), through which the sea shows as a blue line on the road.
    """
    cells = {}
    for v in {v[:3] for tris in lists for tri in tris for v in tri}:
        cells.setdefault((math.floor(v[0]), math.floor(v[1])), []).append(v)
    def on_edge(a, b):
        d = [b[k]-a[k] for k in range(3)]
        length = math.hypot(*d)
        if length < 2*near:
            return []
        steps = math.ceil(length*2)
        around = {(math.floor(a[0]+d[0]*i/steps)+x, math.floor(a[1]+d[1]*i/steps)+y)
                  for i in range(steps+1) for x in (-1, 0, 1) for y in (-1, 0, 1)}
        found = {}
        for v in (v for cell in around for v in cells.get(cell, ())):
            t = sum((v[k]-a[k])*d[k] for k in range(3))/length**2
            if near < t*length < length-near and math.dist(v, [a[k]+d[k]*t for k in range(3)]) < near:
                found[round(t*length/near)] = (t, v)
        # This triangle's own attributes, at exactly the neighbour's position.
        return [(*v, *(p+(q-p)*t for p, q in zip(a[3:], b[3:]))) for t, v in sorted(found.values())]
    result = []
    for tris in lists:
        out = []
        for tri in tris:
            ring = []
            for i in range(3):
                ring += [tri[i], *on_edge(tri[i], tri[(i+1)%3])]
            if len(ring) == 3:
                out.append(tri)
                continue
            centre = tuple(sum(v[k] for v in tri)/3 for k in range(len(tri[0])))
            out += [(ring[i], ring[(i+1) % len(ring)], centre) for i in range(len(ring))]
        result.append(out)
    return result


def refine_mesh(parts, row, move):
    """Split the donor's long triangles until the mapped surface differs by at most 1 cm.

    Preserve material records and interpolate the native float attributes and packed RGBA. Reuse
    identical vertices within each material so the extra sampling fits the existing streaming pool.
    """
    from validate import STRIDES
    header = bytearray(aligned_payload(one(parts, 0x134900)))
    records = bytearray(aligned_payload(one(parts, 0x134b02)))
    indices = struct.unpack_from(f'<{u32(header, 44)}H', aligned_payload(one(parts, 0x134b03)))
    buffers = iter(aligned_payload(p) for p in parts if p.kind == 0x134b01)
    output, groups, previous, refined = [], [], None, []
    for off in range(0, len(records), 144):
        effect = u32(records, off+48)
        require(effect == 0x10001, 'coast donor vertex declaration changed')
        stride = STRIDES[effect]
        if previous != effect:
            vb = next(buffers)
            groups.append(bytearray())
            previous = effect
        def vertex(k):
            raw = vb[k*stride:(k+1)*stride]
            return (*struct.unpack_from('<6f', raw), *raw[24:28], *struct.unpack_from('<6f', raw, 28))
        def mapped(v):
            return move(physics(v[:3], row))
        def split(tri, depth=0):
            points = [mapped(v) for v in tri]
            mids = [tuple((a+b)/2 for a, b in zip(tri[i], tri[(i+1)%3])) for i in range(3)]
            errors = [abs(mapped(mids[i])[1]-(points[i][1]+points[(i+1)%3][1])/2) for i in range(3)]
            centre = tuple(sum(v[k] for v in tri)/3 for k in range(len(tri[0])))
            error = abs(mapped(centre)[1]-sum(p[1] for p in points)/3)
            if max(*errors, error) <= .01:
                yield tri
                return
            require(depth < 16, f'coast draw refinement did not converge: {points}, {errors}, {error}')
            i = max(range(3), key=lambda j: math.dist(points[j], points[(j+1)%3]))
            a, b, c = tri[i], tri[(i+1)%3], tri[(i+2)%3]
            yield from split((a, mids[i], c), depth+1)
            yield from split((mids[i], b, c), depth+1)
        first = u32(records, off+100)
        tris = []
        for k in range(u32(records, off+96)):
            tri = [vertex(i) for i in indices[first+3*k:first+3*k+3]]
            polygons = lateral_slices(tri, lambda v: move.lateral(physics(v[:3], row))) if hasattr(move, 'lateral') else [tri]
            tris += (t for poly in polygons for j in range(1, len(poly)-1)
                     for t in split((poly[0], poly[j], poly[j+1])))
        refined.append((off, groups[-1], stride, tris))
    # Every material together: neighbours split apart, so close their shared edges before writing.
    closed = iter(close_edges([tris for *_, tris in refined]))
    for off, group, stride, _ in refined:
        first, base, cache = len(output), len(group)//stride, {}
        for tri in next(closed):
            for v in tri:
                raw = (struct.pack('<6f4B', *v[:6], *(max(0, min(255, round(x))) for x in v[6:10]))
                       + struct.pack('<6f', *v[10:]))
                if raw not in cache:
                    cache[raw] = len(group)//stride
                    group += raw
                output.append(cache[raw])
        struct.pack_into('<I', records, off+64, len(group)//stride-base)
        struct.pack_into('<2I', records, off+96, (len(output)-first)//3, first)
        struct.pack_into('<I', records, off+124, len(output)-first)
    require(max(output) < 65536, 'coast refined vertex index width')
    struct.pack_into('<I', header, 20, sum(len(vb)//52 for vb in groups))
    struct.pack_into('<I', header, 44, len(output))
    ib = struct.pack(f'<{len(output)}H', *output)
    groups = iter(groups)
    return [Chunk(p.kind, b'\x11'*(-(p.offset+8)%16)+(bytes(header) if p.kind == 0x134900 else bytes(records) if p.kind == 0x134b02
                  else ib+bytes(-len(ib)%4) if p.kind == 0x134b03 else bytes(next(groups))), p.offset)
            if p.kind in (0x134900, 0x134b02, 0x134b03, 0x134b01) else p for p in parts]


# One bent under the middle of each 39 m deck piece: a cap beam on two square columns that end below the sea bed.
BENT_MIN_HEIGHT, BENT_FOOT = 7., -8.
BENT_COLUMN, BENT_LATERAL = 1.3, 9.5          # half width; distance from the centreline
CAP_HALF, CAP_LENGTH, CAP_DEPTH = 1.6, 14., 2.2


def deck_supports(deck, centre):
    """Render-space quads (four corners, outward normal) of a deck piece's underside and its bent."""
    middle = _sl(deck, (-centre[1], centre[2], centre[0]))[0]
    half = (deck.s1-deck.s0)/len(pieces(deck)[0])/2
    def at(s, l, h=0.):
        return render(deck.point(min(deck.s1, max(deck.s0, s)), l, h))
    quads, count = [], 10
    for i in range(count):
        a, b = middle-half+2*half*i/count, middle-half+2*half*(i+1)/count
        quads.append(((at(a, -16., -1.2), at(b, -16., -1.2), at(b, 16., -1.2), at(a, 16., -1.2)), (0., 0., -1.)))
    if at(middle, 0.)[2] < BENT_MIN_HEIGHT:
        return quads
    along = unit(tuple(q-p for p, q in zip(at(middle-1, 0.)[:2]+(0.,), at(middle+1, 0.)[:2]+(0.,))))
    across = (-along[1], along[0], 0.)
    origin = at(middle, 0.)
    low, high = at(middle, -CAP_LENGTH), at(middle, CAP_LENGTH)
    side = 1. if sum(a*(q-p) for a, p, q in zip(across, low, high)) > 0 else -1.
    def under(v):
        # The deck is banked: the cap beam follows it, or daylight shows over its high side.
        return at(middle, side*v)[2]-1.
    def box(l, hs, hl, high, low):
        def p(u, v, z):
            return tuple(origin[k]+along[k]*u+across[k]*(l+v) for k in (0, 1))+(z(l+v),)
        ring = [(-hs, -hl), (hs, -hl), (hs, hl), (-hs, hl)]
        for i, n in enumerate((tuple(-v for v in across), along, across, tuple(-v for v in along))):
            (a, b), (c, d) = ring[i], ring[(i+1) % 4]
            quads.append(((p(a, b, high), p(c, d, high), p(c, d, low), p(a, b, low)), n))
        quads.append((tuple(p(u, v, low) for u, v in ring), (0., 0., -1.)))
    box(0., CAP_HALF, CAP_LENGTH, under, lambda v: under(v)-CAP_DEPTH)
    for l in (-BENT_LATERAL, BENT_LATERAL):
        box(l, BENT_COLUMN, BENT_COLUMN, lambda v: under(v)-CAP_DEPTH+.1, lambda v: BENT_FOOT)
    return quads


def deck_sides(records, buffers, indices, centre, deck):
    """Close the donor's exposed lateral boundary with its own edge material/UVs."""
    # All donor materials share the converted 52-byte declaration. Count geometric
    # boundary edges across material splits, rather than extruding interior UV seams.
    require(len(buffers) == 1, 'deck skin donor effect groups changed')
    vb = buffers[0]
    edges = {}
    def point(k):
        return struct.unpack_from('<3f', vb, k*52)
    def edge_key(a, b):
        return tuple(sorted(tuple(round(v, 6) for v in point(k)) for k in (a, b)))
    for off in range(0, len(records), 144):
        first, count = u32(records, off+100), u32(records, off+96)
        for j in range(first, first+3*count, 3):
            a, b, c = indices[j:j+3]
            for u, v in ((a, b), (b, c), (c, a)):
                edges.setdefault(edge_key(u, v), []).append((off, u, v))
    exposed = {}
    for found in edges.values():
        if len(found) != 1:
            continue
        off, a, b = found[0]
        world = [(-r[1], r[2], r[0]) for r in (add(point(k), centre) for k in (a, b))]
        sl = [_sl(deck, p) for p in world]
        if sl[0][1]*sl[1][1] > 0 and min(abs(p[1]) for p in sl) > 15.9 and abs(sl[0][0]-sl[1][0]) > 1e-5:
            exposed.setdefault(off, []).append((a, b))
    new, output = bytearray(), []
    for off in range(0, len(records), 144):
        base, first = len(new)//52, len(output)
        remap = {}
        def original(k):
            if k not in remap:
                remap[k] = len(new)//52
                new.extend(vb[k*52:(k+1)*52])
            return remap[k]
        begin, count = u32(records, off+100), u32(records, off+96)
        output.extend(original(k) for k in indices[begin:begin+3*count])
        for a, b in exposed.get(off, ()):
            pa, pb = point(a), point(b)
            # 1.25 m overlaps the one-metre-below side probes, without altering
            # the driving surface, native rail or any collision face.
            normal = unit((pb[1]-pa[1], pa[0]-pb[0], 0.))
            skin = []
            for k, lower in ((a, False), (b, False), (a, True), (b, True)):
                raw = bytearray(vb[k*52:(k+1)*52])
                if lower:
                    struct.pack_into('<f', raw, 8, point(k)[2]-1.25)
                struct.pack_into('<3f', raw, 12, *normal)
                skin.append(len(new)//52)
                new.extend(raw)
            a0, b0, a1, b1 = skin
            output.extend((b0, a0, a1, b0, a1, b1))
        if exposed and off == max(exposed, key=lambda o: len(exposed[o])):
            template = vb[exposed[off][0][0]*52:exposed[off][0][0]*52+52]
            for corners, normal in deck_supports(deck, centre):
                corners = [tuple(c[k]-centre[k] for k in range(3)) for c in corners]
                u, v = (tuple(b-a for a, b in zip(corners[0], corners[i])) for i in (1, 3))
                face = (u[1]*v[2]-u[2]*v[1], u[2]*v[0]-u[0]*v[2], u[0]*v[1]-u[1]*v[0])
                if sum(a*b for a, b in zip(face, normal)) < 0:
                    corners = corners[::-1]
                quad = len(new)//52
                for c in corners:
                    raw = bytearray(template)
                    struct.pack_into('<6f', raw, 0, *c, *normal)
                    flat = abs(normal[2]) > .5
                    # A narrow patch of the pavement picture beside the edge: its full width has seams that read as stripes.
                    u, v = struct.unpack_from('<2f', template, 28)
                    struct.pack_into('<2f', raw, 28, u+(c[0] if flat or abs(normal[1]) > .7 else c[1])/400,
                                     v+(c[1] if flat else c[2])/400)
                    new.extend(raw)
                output.extend((quad, quad+1, quad+2, quad, quad+2, quad+3))
        struct.pack_into('<I', records, off+64, len(new)//52-base)
        struct.pack_into('<2I', records, off+96, (len(output)-first)//3, first)
        struct.pack_into('<I', records, off+124, len(output)-first)
    require(max(output) < 65536, 'deck skin vertex index width')
    return [new], output


def copy_solid(solid, row, move, normal, key, centre_render, position):
    """The donor solid with every position moved; bounds and key rewritten."""
    from validate import STRIDES
    parts = refine_mesh(children(one(children(solid), 0x80134100)), row, move)
    records = bytearray(aligned_payload(one(parts, 0x134b02)))
    effects = []
    for p in range(0, len(records), 144):
        if not effects or effects[-1][0] != u32(records, p+48):
            effects.append((u32(records, p+48), []))
        effects[-1][1].append(p)
    buffers = [bytearray(aligned_payload(c)) for c in parts if c.kind == 0x134b01]
    require(len(buffers) == len(effects), 'link copy effect groups')
    ib = aligned_payload(one(parts, 0x134b03))
    header = aligned_payload(one(parts, 0x134900))
    indices = struct.unpack_from(f'<{u32(header, 44)}H', ib)
    everything = []
    for (effect, recs), vb in zip(effects, buffers):
        stride = STRIDES[effect]
        moved = []
        for j in range(len(vb)//stride):
            v = struct.unpack_from('<3f', vb, j*stride)
            world = move(physics(v, row))
            local = sub(render(world), centre_render)
            struct.pack_into('<3f', vb, j*stride, *local)
            n = struct.unpack_from('<3f', vb, j*stride+12)
            if n[2] > .99:
                struct.pack_into('<3f', vb, j*stride+12, *render(normal(world)))
            moved.append(local)
        everything += moved
        for p in recs:
            first, count = u32(records, p+100), u32(records, p+96)
            used = [moved[k] for k in indices[first:first+3*count]]
            lo, hi = bounds(used)
            struct.pack_into('<6f', records, p, *lo, *hi)
    if hasattr(move, 'deck'):
        buffers, indices = deck_sides(records, buffers, indices, centre_render, move.deck)
        header = bytearray(header)
        struct.pack_into('<I', header, 20, sum(len(vb)//52 for vb in buffers))
        struct.pack_into('<I', header, 44, len(indices))
        ib = struct.pack(f'<{len(indices)}H', *indices)
        everything = []
        for vb in buffers:
            everything.extend(struct.unpack_from('<3f', vb, p) for p in range(0, len(vb), 52))
        for p in range(0, len(records), 144):
            first, count = u32(records, p+100), u32(records, p+96)
            lo, hi = bounds([everything[k] for k in indices[first:first+3*count]])
            struct.pack_into('<6f', records, p, *lo, *hi)
    lo, hi = bounds(everything)
    out = Builder(position+8)
    buffers = iter(buffers)
    for part in children(solid):
        if part.kind == 0x80134100:
            mesh = Builder(out.position+8)
            for c in parts:
                data = (bytes(records) if c.kind == 0x134b02 else
                        bytes(header) if c.kind == 0x134900 else
                        ib+bytes(-len(ib)%4) if c.kind == 0x134b03 else
                        bytes(next(buffers)) if c.kind == 0x134b01 else None)
                if data is None:
                    import c1_world as w
                    w.append_at_residue(mesh, c)
                else:
                    mesh.add(c.kind, data, 16)
            out.data += Chunk(part.kind, bytes(mesh.data), out.position).encode()
        elif part.kind == 0x134011:
            sh = bytearray(aligned_payload(part))
            struct.pack_into('<I', sh, 16, key)
            struct.pack_into('<I', sh, 20, len(indices)//3)
            struct.pack_into('<3f', sh, 32, *lo)
            struct.pack_into('<3f', sh, 48, *hi)
            out.add(part.kind, bytes(sh), 16)
        else:
            import c1_world as w
            w.append_at_residue(out, part)
    return Chunk(solid.kind, bytes(out.data), position), (lo, hi)


def instance_row(source, centre_render, box, model, precull):
    row = bytearray(source)
    lo, hi = box
    struct.pack_into('<3f', row, 0, *add(lo, centre_render))
    struct.pack_into('<3f', row, 16, *add(hi, centre_render))
    struct.pack_into('<3f9f', row, 32, *centre_render, 1., 0., 0., 0., 1., 0., 0., 0., 1.)
    struct.pack_into('<h', row, 84, model)
    struct.pack_into('<h', row, 28, precull)
    row[88:96] = bytes(8)
    return bytes(row)


def rail_walls(deck, start, step):
    """Collision walls along both deck edges at the rails' inner face, one per <= 4.1 m (physics points).

    Each is (a, b, bottom, top): a -> b runs with the deck centre on its right, the side 87 % of the shipped
    barriers next to a road face it (47,022 of 54,239 edges within 15 m of a road node)."""
    out = []
    for side in (-1., 1.):
        l = side*RAIL_WALL
        first, last = deck.station(start, l), deck.station(start+step, l)
        count = math.ceil((last-first)/4.1)
        for i in range(count):
            low_s, high_s = deck.rail_ranges[side]
            sa, sb = max(first+(last-first)*i/count, low_s), min(first+(last-first)*(i+1)/count, high_s)
            if sb <= sa:
                continue
            a, b = deck.point(sa, l), deck.point(sb, l)
            c = deck.point((sa+sb)/2, 0.)
            if (b[0]-a[0])*(c[2]-a[2])-(b[2]-a[2])*(c[0]-a[0]) > 0:
                a, b = b, a
            low, high = min(a[1], b[1]), max(a[1], b[1])
            out.append((a, b, low+WALL_BELOW, high+WALL_ABOVE))
        for end, anchor in enumerate(deck.rail_joins.get(side, ())):
            s, _ = _sl(deck, anchor)
            if first <= s < last:
                a, b = deck.point(s, l), anchor
                c = deck.point(s+(1 if end == 0 else -1), 0.)
                if (b[0]-a[0])*(c[2]-a[2])-(b[2]-a[2])*(c[0]-a[0]) > 0:
                    a, b = b, a
                out.append((a, b, min(a[1], b[1])+WALL_BELOW, max(a[1], b[1])+WALL_ABOVE))
    return out


def with_walls(inst, article, walls_):
    """The baked copy with barrier records (+0 a xyz, +12 flags, +16 b xyz, +28 1/xz length) after its strips.

    Article +2 is the barrier offset past the 16-byte header, +4/+6 their count and bytes, the tail follows.
    The records' Y range is min..max of the two Y values (bottom at a, top at b); the instance's extents
    and radius grow to hold them."""
    header = bytearray(article[:16])
    _, at, count, size = struct.unpack_from('<4H', header)
    require(count == 0 and size == 0, 'link copy already carries barriers')
    translation = struct.unpack_from('<3f', inst, 48)
    records = []
    for a, b, bottom, top in walls_:
        pa = (a[0]+translation[0], bottom+translation[1], a[2]+translation[2])
        pb = (b[0]+translation[0], top+translation[1], b[2]+translation[2])
        records.append(struct.pack('<3fI3ff', *pa, WALL_FLAGS, *pb, 1/math.hypot(pb[0]-pa[0], pb[2]-pa[2])))
    struct.pack_into('<2H', header, 4, len(records), 32*len(records))
    out = bytes(header)+article[16:16+at]+b''.join(records)+article[16+at:]
    row = bytearray(inst)
    extent = [struct.unpack_from('<f', row, p)[0] for p in (12, 20, 44)]
    for r in records:
        for p in (0, 16):
            v = struct.unpack_from('<3f', r, p)
            extent = [max(e, abs(v[k])) for k, e in enumerate(extent)]
    for p, e in zip((12, 20, 44), extent):
        struct.pack_into('<f', row, p, link.float_up(e))
    radius = max(struct.unpack_from('<f', row, 60)[0], math.hypot(extent[0], extent[2]))
    struct.pack_into('<f', row, 60, link.float_up(radius))
    return bytes(row), out


def surface_copy(template, strips, article_id):
    """Serialize sampled strips on one shared world grid, retaining the donor's surface/tail."""
    vertices = [p for points, _ in strips for p in points]
    lo, hi = bounds(vertices)
    centre = tuple(round((a+b)*64)/128 for a, b in zip(lo, hi))
    spheres, data, relative = bytearray(), bytearray(), []
    for points, words in strips:
        qs = [tuple(round(p[k]*128)-round(centre[k]*128) for k in range(3)) for p in points]
        require(all(-32768 <= q <= 32767 for p in qs for q in p), 'link sampled strip exceeds s16')
        radius = math.ceil(max(math.hypot(p[0], p[2])/128 for p in qs)*16)
        offset = 16*len(strips)+len(data)
        require(offset <= 65535, 'link sampled article exceeds strip offset')
        spheres += struct.pack('<3f2H', 0., 0., 0., radius, offset)
        for p, word in zip(qs, words):
            data += struct.pack('<3hH', *p, word)
            relative.append(tuple(v/128 for v in p))
    body = spheres+data
    body += bytes(-len(body)%16)
    require(len(body) <= 65535, 'link sampled article exceeds barrier offset')
    header = bytearray(template[:16])
    old_end = 16+struct.unpack_from('<H', template, 2)[0]
    struct.pack_into('<4H', header, 0, len(strips), len(body), 0, 0)
    row = bytearray(64)
    struct.pack_into('<3f', row, 0, 1., 0., 0.)
    struct.pack_into('<3f', row, 32, 0., 0., 1.)
    extent = tuple(max(abs(v[k]) for v in relative) for k in range(3))
    for p, e in zip((12, 20, 44), extent):
        struct.pack_into('<f', row, p, link.float_up(e))
    struct.pack_into('<H', row, 26, article_id)
    struct.pack_into('<3f', row, 48, *(-v for v in centre))
    struct.pack_into('<f', row, 60, link.float_up(math.hypot(extent[0], extent[2])))
    return bytes(row), bytes(header)+body+template[old_end:]


def sampled_copy(source, donor, deck, start, step, article_id):
    """Two-metre longitudinal rows and half-metre laterals preserve the road crown and end tangent.

    The old donor has four-metre lateral gaps: interpolating its end vertices leaves a 24 mm lip at
    Palmont's centre. Triangle surface attributes still come from the shipped donor at each triangle.
    """
    faces = list(source.faces(8))
    row = source.instances[8*64:9*64]
    template = source.articles[struct.unpack_from('<H', row, 26)[0]]
    require(len({f.two_sided for f in faces}) == 1, 'link donor sidedness varies')
    side = 2 if faces[0].two_sided else 0
    count = math.ceil(step/2.)
    strips = []
    for i in range(count):
        points, canonical = [], []
        for j in range(65):
            l = -16.+j*.5
            for k in (i, i+1):
                f = k/count
                s = deck.station(start+f*step, l)
                # Cover the ideal outer cut despite the collision grid's XZ rounding. Without
                # this overlap a curb-edge sliver can expose the lower native face at the cut.
                if k == 0 and abs(start-deck.s0) < 1e-6:
                    s -= .02
                if k == count and abs(start+step-deck.s1) < 1e-6:
                    s += .3  # reach native asphalt beyond the wider collision curb
                points.append(deck.point(s, l))
                canonical.append((f, l))
        words = [len(points), side]
        for j in range(2, len(points)):
            f = sum(canonical[k][0] for k in (j-2, j-1, j))/3
            l = sum(canonical[k][1] for k in (j-2, j-1, j))/3
            u = (1-f)*donor.low(l)+f*donor.high(l)
            p = add(donor.lc, add(tuple(v*u for v in donor.x), tuple(v*l for v in donor.z)))
            face = next((face for face in faces if face.height(p[0], p[2]) is not None), None)
            require(face is not None, 'link sampled surface misses donor')
            words.append(face.flags)
        strips.append((points, words))
    return surface_copy(template, strips, article_id)


def make_pack(source, donor, deck, starts, step, key):
    copies = [sampled_copy(source, donor, deck, s, step, i) for i, s in enumerate(starts)]
    copies = [with_walls(inst, art, rail_walls(deck, s, step))
              for (inst, art), s in zip(copies, starts)]
    body = link.carp([(grid.CI, len(copies), b''.join(v[0] for v in copies)),
                      (0x636f0000, 0, b''),
                      *((0x63610000+i, 1, v[1]) for i, v in enumerate(copies))])
    return struct.pack('<4I', len(body), key, 0, 0)+body


def road_map(raw, deck, starts, step):
    """A plain node chain on the deck centreline, tied into both road nodes.
    Returns the road map, the chain's centres and its segments as (id, end a, end b)."""
    _, counts, arrays = roads._source(raw)
    nodes, segments = bytearray(arrays[roads.NODES]), bytearray(arrays[roads.SEGMENTS])
    n0, s0, r0 = counts['nodes'], counts['segments'], counts['roads']
    template_node = nodes[PALMONT*32:PALMONT*32+32]
    template = next(i for i in range(s0) if PALMONT in struct.unpack_from('<2H', segments, i*22))
    centres = [deck.point(s, 0.) for s in [*starts, starts[-1]+step]]
    # A cut at the native road node uses that node directly, not a zero-length extra segment.
    native_end = struct.unpack_from('<3f', nodes, ROCKPORT*32)
    if dot(sub(centres[-1], native_end), deck.x) >= -.01:
        centres.pop()
    for i, xyz in enumerate(centres, n0):
        node = bytearray(template_node)
        struct.pack_into('<3fH', node, 0, *xyz, i)
        node[16] = 0
        struct.pack_into('<7H', node, 18, *([0xaaaa]*7))
        nodes += node
    chain = [PALMONT, *range(n0, n0+len(centres)), ROCKPORT]
    link_segments = []
    for sid, (a, b) in enumerate(zip(chain, chain[1:]), s0):
        pa, pb = struct.unpack_from('<3f', nodes, a*32), struct.unpack_from('<3f', nodes, b*32)
        link_segments.append((sid, pa, pb))
        direction = unit(sub(pb, pa))
        segment = bytearray(segments[template*22:(template+1)*22])
        length = round(math.dist(pa, pb)*65535/1000)
        require(length <= 65535, 'link segment length encoding')
        struct.pack_into('<3Hh', segment, 0, a, b, length, r0)
        struct.pack_into('<H', segment, 8, sid)
        handle = round(math.dist(pa, pb)/3*65535/500)
        struct.pack_into('<2H', segment, 12, handle, handle)
        struct.pack_into('<6b', segment, 16, *(round(v*127) for v in (*(-v for v in direction), *direction)))
        segments += segment
        for node in (a, b):
            degree = nodes[node*32+16]
            require(degree < 7, 'link node adjacency full')
            struct.pack_into('<H', nodes, node*32+18+degree*2, sid)
            nodes[node*32+16] += 1
    # The native frontier stores one record per road index and arrival orientation.
    # Split each shore leg that would reuse a popped record during expansion.
    road_rows = bytearray(arrays[roads.ROADS])
    palmont_road = struct.unpack_from('<h', segments, 1031*22+6)[0]
    rockport_road = struct.unpack_from('<h', segments, 10211*22+6)[0]
    counts['roads'] += 3
    roads._limits(counts)
    for new_road, source_road, members in (
        (r0, palmont_road, ()),
        (r0+1, palmont_road, (1031, 1032)),
        (r0+2, rockport_road, (10211, 9759, 9760, 9761, 9762)),
    ):
        require(0 <= source_road < r0, 'coast road donor outside graph')
        road_rows += road_rows[source_road*8:(source_road+1)*8]
        for sid in members:
            require(sid < s0 and struct.unpack_from('<h', segments, sid*22+6)[0] == source_road,
                    'coast approach segment differs')
            struct.pack_into('<h', segments, sid*22+6, new_road)
    lengths = dict.fromkeys((palmont_road, rockport_road, r0, r0+1, r0+2), 0)
    for _, _, length, road, *_ in struct.iter_unpack('<3Hh4H6b', segments):
        if road in lengths:
            lengths[road] += length
    for road, length in lengths.items():
        # RNsg uses 1000 m over 65535 ticks, RNrd uses 4000 m.
        struct.pack_into('<H', road_rows, road*8+4, round(length/4))
    arrays[roads.NODES], arrays[roads.SEGMENTS] = bytes(nodes), bytes(segments)
    arrays[roads.ROADS] = bytes(road_rows)
    header = bytearray(arrays[roads.HEADER])
    struct.pack_into('<2H', header, 2, len(nodes)//32, len(segments)//22)
    struct.pack_into('<H', header, 8, counts['roads'])
    arrays[roads.HEADER] = bytes(header)
    return link.replace_road_arrays(raw, arrays), centres, link_segments


def rows_with(payload, additions):
    import visibility as vis
    table = vis.read(payload)
    rows = []
    for row in table.rows:
        extra = additions.get(row.number, ())
        if extra:
            entries = tuple(sorted(set(row.entries) | set(extra)))
            require(len(entries) <= 127, 'link row exceeds signed cap')
            header = bytearray(row.header)
            header[15] = max(header[15], len(entries))
            struct.pack_into('<h', header, 16, len(entries))
            row = replace(row, header=bytes(header), entries=entries)
        rows.append(row.encode())
    out = Builder(8)
    for part in table.parts:
        if part.kind == vis.SELECTORS:
            out.add(part.kind, b''.join(table.selectors), 16)
        else:
            out.add(part.kind, b''.join(rows) if part.kind == vis.ROWS else part.payload)
    return bytes(out.data)


def rail_source(index, stream):
    """A shipped instance of the rail: (row, model record, sidecar record)."""
    import c1_world as w
    from merge import read_section
    for section in index.sections:
        for c in chunks(read_section(stream, section)):
            if c.kind != w.SCENE:
                continue
            scene = w.scene_data(c)
            for i in range(len(scene.instances)//96):
                m = struct.unpack_from('<h', scene.instances, i*96+84)[0]
                if u32(scene.models, m*72+24) == RAIL_KEY:
                    sidecar = next((x.payload[i*32:i*32+32] for x in scene.extras if x.kind == 0x3410d), bytes(32))
                    return scene.instances[i*96:i*96+96], scene.models[m*72:m*72+72], sidecar
    require(False, 'link rail model not found')


def rail_rows(deck, source, model, precull):
    """One rail every ~4 m along both deck edges, base on the deck, posts vertical (render rows)."""
    rows = []
    segments = []
    for side in (-1., 1.):
        l = side*RAIL_LATERAL
        start, end = deck.rail_ranges[side]
        count = math.ceil((end-start)/RAIL_LENGTH)
        step = (end-start)/count
        for i in range(count):
            segments.append((deck.point(start+i*step, l), deck.point(start+(i+1)*step, l)))
        for anchor in deck.rail_joins.get(side, ()):
            s, _ = _sl(deck, anchor)
            segments.append((deck.point(s, l), anchor))
    for a, b in segments:
        a, b = render(a), render(b)
        along = tuple((q-p)/RAIL_LENGTH for p, q in zip(a, b))
        flat = math.hypot(along[0], along[1])
        across = (-along[1]/flat, along[0]/flat, 0.)
        row = bytearray(source)
        struct.pack_into('<3f9f', row, 32, *a, *along, *across, 0., 0., 1.)
        corners = [tuple(a[k]+along[k]*x+across[k]*y+(k == 2)*z for k in range(3))
                   for x in (0., RAIL_LENGTH) for y in (-.29, .29) for z in (0., 1.29)]
        lo, hi = bounds(corners)
        struct.pack_into('<3f', row, 0, *lo)
        struct.pack_into('<3f', row, 16, *hi)
        struct.pack_into('<h', row, 84, model)
        struct.pack_into('<h', row, 28, precull)
        row[88:96] = bytes(8)
        rows.append(bytes(row))
    return rows


def used_keys(index, stream):
    from merge import read_section
    keys = set()
    for section in index.sections:
        for c in chunks(read_section(stream, section)):
            if c.kind == 0x80134000:
                for s in children(c):
                    if s.kind == 0x80134010:
                        keys.add(link.solid_key(s))
    return keys


def walls(deck, packs):
    """Collision wall edges crossing the deck: (pack key, article, edges, cut), cut across the deck.

    Barrier edges are 32-byte records after the article header (+4 count),
    endpoints at +0/+16 less the instance translation (trim_barriers)."""
    found = {}
    for key, raw in packs.items():
        pack = Pack(raw)
        rows = {struct.unpack_from('<H', pack.instances, i*64+26)[0]: pack.instances[i*64:i*64+64]
                for i in range(len(pack.instances)//64)}
        for aid, article in pack.articles.items():
            translation = struct.unpack_from('<3f', rows[aid], 48)
            for e in range(struct.unpack_from('<H', article, 4)[0]):
                a, b = (sub(struct.unpack_from('<3f', article, 16+32*e+o), translation) for o in (0, 16))
                for k in range(21):
                    q = tuple(a[j]+(b[j]-a[j])*k/20 for j in range(3))
                    d = sub(q, deck.origin)
                    st, l = dot(d, deck.x), dot(d, deck.z)
                    if min(deck.mouths[0])-2 <= st <= max(deck.mouths[1])+2 and abs(l) < WALL_HALF-.05:
                        found.setdefault((key, aid), []).append((e, st))
                        break
    out = []
    for (key, aid), edges in sorted(found.items()):
        st = sum(v for _, v in edges)/len(edges)
        cut = [deck.point(st, -WALL_HALF), deck.point(st, WALL_HALF)]
        out.append((key, aid, tuple(e for e, _ in edges), cut))
    return out


def inventory(index, stream, extra=()):
    from merge import read_section
    return {s.number: list(chunks(read_section(stream, s))) for s in index.sections
            if s.number in (1207, 1247, HOST, 2600) or s.number in extra}


def build_parts(index, stream, grades=None):
    """Every new object of the link, before serialization (also used by check)."""
    import c1_world as w
    roots = inventory(index, stream)
    world = w.ground.World(index, stream)
    deck = Deck(world, w.ground.road_nodes(index), grades)
    fit_mouths(deck, world, mouth_outlines(index, stream, deck))
    road_openings(deck, world)
    join_shore_barriers(deck, grid.read_city(index, stream).packs)
    source_scene, source_row, solid, local, high, low, model = link.geometry(roots)
    donor = Donor(high, low)
    starts, step = pieces(deck)
    moves = [mapper(deck, donor, s, step) for s in starts]
    return dict(roots=roots, world=world, deck=deck, donor=donor, starts=starts, step=step,
                moves=moves, source=(source_scene, source_row, solid, local, model))


def line_interval(triangle, lateral):
    """Intersect a material triangle in (station, lateral) with a lateral sample."""
    hits = []
    for a, b in zip(triangle, (*triangle[1:], triangle[0])):
        if abs(a[1]-lateral) < 1e-8:
            hits.append(a[0])
        if (a[1]-lateral)*(b[1]-lateral) < 0:
            hits.append(a[0]+(b[0]-a[0])*(lateral-a[1])/(b[1]-a[1]))
    return (min(hits), max(hits)) if hits else None


def lateral_slices(poly, lateral, cuts=LATERALS[1:-1]):
    """Split at every kerb-profile knot so triangle cuts and deck boundaries share exact lines."""
    low, high = min(map(lateral, poly)), max(map(lateral, poly))
    for cut in cuts:
        if not low+1e-8 < cut < high-1e-8:
            continue
        values = [lateral(p) for p in poly]
        if min(values) < cut-1e-8 and max(values) > cut+1e-8:
            lower = link.clip_values(poly, lambda p: cut-lateral(p))
            if len(lower) >= 3:
                yield lower
            poly = link.clip_values(poly, lambda p: lateral(p)-cut)
    if len(poly) >= 3:
        yield poly


def join_floor(poly, deck, position, move, height):
    """Fit the retained native floor to the deck at the two mouths and Palmont shoulders."""
    coords = lambda v: _sl(deck, position(v))
    points = [coords(v) for v in poly]
    if min(l for _, l in points) >= 18. or max(l for _, l in points) <= -18.:
        yield poly
        return
    low, high = min(s for s, _ in points), max(s for s, _ in points)
    if low < deck.s0+27. and high > deck.s0-3.:
        end = 0
        mouth_cuts = (-2., -1., -.10, .10, 1., 2.)
        side_cuts = (*mouth_cuts, 3., 4., 5., 6., 7., 8., 10., 12., 14.,
                     18., 20., 21., 21.5, 22., 24., 26.)
    elif high > deck.s1-18. and low < deck.s1+21.:
        end = 1
        mouth_cuts = (-2.65, -1.4, -.15, .35, 1.6, 2.85)
        side_cuts = (-22., -20., -18., -16., -14., -12., -10., -8., -6., -4., *mouth_cuts)
    else:
        yield poly
        return

    def offset(v):
        s, l = coords(v)
        return s-deck.cut(end, l)

    def fade(t):
        t = min(1., max(0., t))
        return 1.-t*t*(3.-2.*t)

    def conform(v):
        s, l = coords(v)
        d = s-deck.cut(end, l)
        edge = abs(l)
        across = fade(max((15.94-edge)/1.94, (edge-16.04)/1.96))
        if end == 0:
            mouth = fade(max(-.10-d, d-.10)/1.9)*fade(edge-17.)
            shoulder = fade((d-22.)/4.)*fade((.10-d)/2.)*across
        else:
            mouth = fade(max(-.15-d, d-.35)/2.5)*fade(edge-17.)
            coast = 16. if l < 0. else 5.
            shoulder = fade((-coast-d)/6.)*fade((d-.35)/2.5)*across
        if max(mouth, shoulder) == 0.:
            return v
        delta = height(s, l)-position(v)[1]
        # The submerged terrain and retaining walls are below the road/grass surface.
        limit = fade((abs(delta)-.25)/.25)
        if end == 1 and l < 0.:
            # The fishing road's rising bank reaches the left edge well ahead of
            # the mouth. Round off its crest without lifting the lower bank.
            radius = .30
            crest = max(0., radius-abs(delta))
            bank_delta = min(0., delta)-crest**2/(4.*radius)
            change = mouth*delta+(1.-mouth)*shoulder*bank_delta
        else:
            change = max(mouth, shoulder)*delta
        return move(v, change*limit)

    across = (-18., -17., -16.5, -16.04, -16., -15.94, -15., *LATERALS[3:-3],
              15., 15.94, 16., 16.04, 16.5, 17., 18.)
    for strip in lateral_slices(poly, lambda v: coords(v)[1], across):
        # Use the longer taper only along the shoreline beside the deck.
        limits = side_cuts if min(abs(coords(v)[1]) for v in strip) >= 14. else mouth_cuts
        if min(map(offset, strip)) < limits[-1] and max(map(offset, strip)) > limits[0]:
            for patch in lateral_slices(strip, offset, limits):
                yield [conform(v) for v in patch]
        else:
            yield strip


def mouth_outlines(index, stream, deck):
    """Decode the beach sidewalk edge and fishing-road asphalt edge, not a rectangular inset.

    At the left fishing-road edge the asphalt starts beyond the old deck end:
    the apparent 19 m opening is outside its carriageway and needs a rail.
    """
    from merge import read_section
    targets, homes = floor_sources(index, stream)
    triangles = [[], []]
    for section in index.sections:
        if section.number not in homes:
            continue
        for solid in link.solids(chunks(read_section(stream, section))):
            key = link.solid_key(solid)
            if key not in targets:
                continue
            parts = children(one(children(solid), 0x80134100))
            records = aligned_payload(one(parts, 0x134b02))
            names = [p.payload.split(b'\0')[0].decode('ascii') for p in parts if p.kind == 0x134c02]
            mesh = iter(link.mesh(solid))
            for offset, name in zip(range(0, len(records), 144), names):
                for _ in range(u32(records, offset+96)):
                    tri = [_sl(deck, physics(v, targets[key])) for v in next(mesh)]
                    for end, word, low, high in ((0, 'Sidewalk', deck.s0-5, deck.s0+25),
                                                 (1, 'Pavement', deck.s1-55, deck.s1+40)):
                        if word in name and min(p[0] for p in tri) < high and max(p[0] for p in tri) > low:
                            triangles[end].append(tri)
    outlines = []
    for end, tris in enumerate(triangles):
        samples = []
        for l in LATERALS:
            intervals = [line_interval(t, l) for t in tris]
            hits = [v[0] for v in intervals if v and v[1]-v[0] > 1e-7]
            require(hits, f'coast mouth {end}: material boundary absent at lateral {l}')
            samples.append(min(hits))
        outlines.append(samples)
    return tuple(outlines)


def fit_mouths(deck, world, outlines):
    """Keep the fitted Hermite/tangent surface, sampling its end profiles on the actual kerbs."""
    deck.mouths = outlines
    deck.s0, deck.s1 = interp(outlines[0], 0.), interp(outlines[1], 0.)
    span = pieces(deck)[1]
    profiles, tangents = [], []
    for end, sign in ((0, 1), (1, -1)):
        heights, grades = [], []
        for l, cut in zip(LATERALS, outlines[end]):
            # The fishing-road collision curb extends up to 15 cm past the
            # render kerb. Sample the asphalt, then extrapolate its plane.
            offset = -.03 if end == 0 else .5
            q = deck.point(cut+offset, l)
            hit = world.find_face_below(q[0], q[2], q[1]+8.)
            require(hit is not None, 'decoded mouth has no native road collision')
            a, b, c = hit.face.vertices
            u, v = sub(b, a), sub(c, a)
            nx, ny, nz = (u[1]*v[2]-u[2]*v[1], u[2]*v[0]-u[0]*v[2], u[0]*v[1]-u[1]*v[0])
            require(abs(ny) > 1e-9, 'decoded mouth road is vertical')
            grade = -(nx*deck.x[0]+nz*deck.x[2])/ny
            heights.append(hit.height-offset*grade)
            nominal = deck.s0 if end == 0 else deck.s1
            grades.append(grade*(span-sign*(cut-nominal))/span)
        average = sum(grades)/len(grades)
        cross = sum(l*g for l, g in zip(LATERALS, grades))/sum(l*l for l in LATERALS)
        profiles.append(heights)
        tangents.append([average+cross*l for l in LATERALS])
        if end == 1:
            # The angled mouth samples several native asphalt faces with different
            # slopes. Smooth their residual across the whole width before applying
            # the short correction; native mouth heights remain unchanged.
            residual = [g-fit for g, fit in zip(grades, tangents[-1])]
            # Fit a smooth quartic across the width. Orthogonal discrete bases
            # keep the existing constant/linear tangent fit and native mouth heights.
            mean2 = sum(l*l for l in LATERALS)/len(LATERALS)
            mean4 = sum(l**4 for l in LATERALS)/len(LATERALS)
            q2 = [l*l-mean2 for l in LATERALS]
            q3 = [l**3-mean4/mean2*l for l in LATERALS]
            fourth = sum(l**4*q for l, q in zip(LATERALS, q2))/sum(q*q for q in q2)
            q4 = [l**4-mean4-fourth*q for l, q in zip(LATERALS, q2)]
            basis = (q2, q3, q4)
            fitted = [sum(q*r for q, r in zip(values, residual))/sum(q*q for q in values)
                      for values in basis]
            deck.gb_local = [sum(c*values[i] for c, values in zip(fitted, basis))
                             for i in range(len(LATERALS))]
    deck.a, deck.b = profiles
    deck.ha, deck.hb = interp(deck.a, 0.), interp(deck.b, 0.)
    deck.ga, deck.gb = tangents


def join_shore_barriers(deck, packs):
    """Use endpoints of the very same serialized retained barriers as the four rail anchors."""
    retained = []
    for key, aid, edges, cut in walls(deck, packs):
        pack = Pack(link.trim_barriers(packs[key], ((aid, edges, cut),)))
        row = pack.instances[aid*64:(aid+1)*64]
        translation = struct.unpack_from('<3f', row, 48)
        article = pack.articles[aid]
        for i in range(struct.unpack_from('<H', article, 4)[0]):
            for offset in (0, 16):
                q = sub(struct.unpack_from('<3f', article, 16+32*i+offset), translation)
                s, l = _sl(deck, q)
                if abs(abs(l)-WALL_HALF) < .001:
                    retained.append((s, l, q))
    for side in (-1, 1):
        anchors = []
        for end, target in enumerate(deck.rail_ranges[side]):
            candidates = [(s, l, q) for s, l, q in retained if l*side > 0 and abs(s-target) < 40]
            require(candidates, 'coast rail has no retained shore barrier')
            s, l, q = min(candidates, key=lambda v: abs(v[0]-target))
            anchors.append(deck.point(s, l))
        deck.rail_joins[side] = tuple(anchors)
        deck.rail_ranges[side] = tuple(_sl(deck, q)[0] for q in anchors)


def road_openings(deck, world):
    """End the generated rails at the native road's outer edge, opening its driving lanes."""
    for side in (-1, 1):
        cuts = []
        for cut, inward in ((deck.s0, 1), (deck.s1, -1)):
            supported = []
            for i in range(161):
                s = cut+inward*i*.25
                p = deck.point(s, side*RAIL_LATERAL)
                hit = world.find_face_below(p[0], p[2], p[1]+2.)
                if hit is not None and hit.height >= p[1]-2.:
                    supported.append(s)
            require(supported, 'link rail opening has no native road')
            cuts.append((max(supported)+.25) if inward == 1 else (min(supported)-.25))
        deck.rail_ranges[side] = tuple(cuts)


def clear_road_collision(raw, deck):
    """Retain native road faces outside the deck, avoiding curbs poking through its approaches.

    Heights agree at the end cuts. The beach overlaps by three centimetres;
    the fishing-road collision extends past its wider curb to native asphalt.
    Retained triangles keep their surface word, sidedness and article tail/barriers.
    Quantization can collapse a triangle. The chassis cache can reuse that face
    as a horizontal contact long after leaving its source cell.
    """
    pack = Pack(raw)
    changed = {}
    shaped = any(max(cuts)-min(cuts) > 1e-8 for cuts in deck.mouths)
    planes = (lambda p: _sl(deck, p)[0]-deck.cut(0, _sl(deck, p)[1])-.03,
              lambda p: deck.cut(1, _sl(deck, p)[1])+.27-_sl(deck, p)[0],
              lambda p: _sl(deck, p)[1]+15.97,
              lambda p: 15.97-_sl(deck, p)[1])
    for instance in range(len(pack.instances)//64):
        row = pack.instances[instance*64:(instance+1)*64]
        aid = struct.unpack_from('<H', row, 26)[0]
        article = pack.articles[aid]
        output, altered = [], False
        for face in pack.faces(instance):
            slices = lateral_slices(face.vertices, lambda p: _sl(deck, p)[1]) if shaped else [face.vertices]
            polys, face_altered = [], False
            for polygon in slices:
                inside, outside = list(polygon), []
                for fn in planes:
                    if not inside:
                        break
                    part = link.clip_values(inside, lambda p: -fn(p))
                    if len(part) >= 3 and link.triangle_area(part) > 1e-7:
                        outside.append(part)
                    inside = link.clip_values(inside, fn)
                if len(inside) >= 3 and link.triangle_area(inside) > 1e-7:
                    face_altered = True
                    polys.extend(outside)
                else:
                    polys.append(polygon)
            if not face_altered:
                polys = [face.vertices]
            fitted = [part for poly in polys for part in join_floor(
                list(poly), deck, lambda p: p, lambda p, dy: (p[0], p[1]+dy, p[2]), deck.height)]
            altered |= face_altered or fitted != [list(poly) for poly in polys]
            for poly in fitted:
                for i in range(1, len(poly)-1):
                    tri = (poly[0], poly[i], poly[i+1])
                    if link.triangle_area(tri) > 1e-7:
                        output.append((tri, face))
        if not altered:
            continue
        translation = struct.unpack_from('<3f', row, 48)
        encoded = []
        for tri, face in output:
            centre = struct.unpack_from('<3f', article, 16+16*face.strip)
            qs = [tuple(round((p[k]+translation[k]-centre[k])*128) for k in range(3)) for p in tri]
            a, b, c = qs
            if any(cross(sub(b, a), sub(c, a))):
                encoded.append((centre, qs, face))
        spheres, strips = bytearray(), bytearray()
        for centre, qs, face in encoded:
            offset = 16*len(encoded)+len(strips)
            require(offset <= 65535, f'link road clip exceeds strip offset: {pack.key}/{aid}, {len(encoded)} faces')
            radius = math.ceil(max(math.hypot(q[0], q[2])/128 for q in qs)*16)
            spheres += struct.pack('<3f2H', *centre, radius, offset)
            for q, word in zip(qs, (3, 2 if face.two_sided else 0, face.flags)):
                strips += struct.pack('<3hH', *q, word)
        body = spheres+strips
        body += bytes(-len(body)%16)
        require(len(body) <= 65535, 'link road clip exceeds barrier offset')
        header = bytearray(article[:16])
        struct.pack_into('<2H', header, 0, len(encoded), len(body))
        old_end = 16+struct.unpack_from('<H', article, 2)[0]
        changed[0x63610000+aid] = bytes(header)+body+article[old_end:]
    return link.replace_articles(raw, changed) if changed else raw


def model_name(scene, i):
    m = struct.unpack_from('<h', scene.instances, i*96+84)[0]
    return scene.models[m*72:m*72+24].split(b'\0')[0].decode('ascii', 'replace')


def drop_scenery(scene):
    """Remove the DROP instances of a link-end scene (each must still carry its decoded model)."""
    drop = DROP.get(scene.number)
    if not drop:
        return scene
    for i, name in drop.items():
        require(model_name(scene, i).startswith(name), f'link drop scene {scene.number} instance {i} moved')
    return link.drop_scene(scene, set(drop))


def hide_scenery(scene):
    instances = bytearray(scene.instances)
    for i, name in HIDE.get(scene.number, {}).items():
        require(model_name(scene, i) == name, 'link hidden scenery identity moved')
        flags = u32(instances, i*96+12)
        require(not flags & 0x100, 'link hidden scenery bypasses sky gates')
        struct.pack_into('<I', instances, i*96+12, flags | 0xc0000)
    return replace(scene, instances=bytes(instances))


def floor_sources(index, stream):
    """Decoded native approach floors: solid keys, their instance transforms and owning sections."""
    import c1_world as w
    from merge import read_section
    targets, homes = {}, set()
    for section in index.sections:
        if section.number not in (964, 965, 1873):
            continue
        for root in chunks(read_section(stream, section)):
            if root.kind != w.SCENE:
                continue
            scene = w.scene_data(root)
            for i, name in FLOOR_CUTS.get(scene.number, {}).items():
                require(model_name(scene, i).startswith(name), 'link approach floor identity moved')
                row = scene.instances[i*96:(i+1)*96]
                key = u32(scene.models, struct.unpack_from('<h', row, 84)[0]*72+24)
                require(key not in targets, 'link approach floor is instanced twice')
                targets[key] = row
    found = set()
    for section in index.sections:
        keys = {link.solid_key(s) for s in link.solids(chunks(read_section(stream, section)))}
        if keys & targets.keys():
            homes.add(section.number)
            found.update(keys & targets.keys())
    require(found == targets.keys(), 'link approach floor solid missing')
    return targets, homes


def clip_floor_solid(solid, row, deck, position, join_height=None):
    """Clip the native road's overlapping render triangles, interpolating normals, RGBA and UVs."""
    from validate import STRIDES
    parts = children(one(children(solid), 0x80134100))
    header = bytearray(aligned_payload(one(parts, 0x134900)))
    records = aligned_payload(one(parts, 0x134b02))
    indices = struct.unpack_from(f'<{u32(header,44)}H', aligned_payload(one(parts, 0x134b03)))
    buffers = iter(aligned_payload(p) for p in parts if p.kind == 0x134b01)
    names = [p for p in parts if p.kind == 0x134c02]
    groups, rows, kept_names, output_indices, positions = [], [], [], [], []
    shaped = any(max(cuts)-min(cuts) > 1e-8 for cuts in deck.mouths)
    previous = None
    world = lambda v: physics(v[:3], row)
    up = struct.unpack_from('<9f', row, 44)[2::3]

    def move(v, dy):
        return tuple(p+dy*n for p, n in zip(v, up))+v[3:]

    def outside(poly):
        point = lambda v: _sl(deck, world(v))
        # Keep 2 mm at the mouths/right cut; the donor left edge retreats 15.716 mm.
        # Retain 20 mm there so the native ground reaches beneath it.
        planes = (lambda v: point(v)[0]-deck.cut(0, point(v)[1])-.002,
                  lambda v: deck.cut(1, point(v)[1])-.002-point(v)[0],
                  lambda v: point(v)[1]+15.98, lambda v: 15.998-point(v)[1])
        for fn in planes:
            if not poly:
                break
            part = link.clip_values(poly, lambda v: -fn(v))
            if len(part) >= 3:
                yield part
            poly = link.clip_values(poly, fn)
    for j, offset in enumerate(range(0, len(records), 144)):
        rec = bytearray(records[offset:offset+144])
        effect = u32(rec, 48)
        require(effect in (0, 1, 3, 0x10001), 'link approach floor vertex declaration changed')
        stride = STRIDES[effect]
        if effect != previous:
            vb = next(buffers)
            groups.append(bytearray())
            previous = effect
        def vertex(k):
            raw = vb[k*stride:(k+1)*stride]
            return (*struct.unpack_from('<6f', raw), *raw[24:28],
                    *struct.unpack_from(f'<{(stride-28)//4}f', raw, 28))
        output = []
        for k in range(u32(rec, 96)):
            tri = [vertex(i) for i in indices[u32(rec,100)+3*k:u32(rec,100)+3*k+3]]
            # A straight edge crossing several kerb knots must be split before
            # clipping: interpolation of a nonlinear signed distance leaves a gap.
            slices = lateral_slices(tri, lambda v: _sl(deck, physics(v[:3], row))[1]) if shaped else [tri]
            clipped = (part for section in slices for part in outside(section))
            if join_height is not None:
                clipped = (patch for poly in clipped for patch in join_floor(
                    poly, deck, world, move, join_height))
            for poly in clipped:
                for n in range(1, len(poly)-1):
                    if link.triangle_area([v[:3] for v in (poly[0], poly[n], poly[n+1])]) > 1e-8:
                        output.extend((poly[0], poly[n], poly[n+1]))
        if not output:
            continue
        base = len(groups[-1])//stride
        require(base+len(output) < 65536, 'link approach floor vertex index width')
        struct.pack_into('<I', rec, 64, len(output))
        struct.pack_into('<2I', rec, 96, len(output)//3, len(output_indices))
        struct.pack_into('<I', rec, 124, len(output))
        lo, hi = bounds([v[:3] for v in output])
        struct.pack_into('<6f', rec, 0, *lo, *hi)
        output_indices.extend(range(base, base+len(output)))
        for v in output:
            groups[-1] += struct.pack('<6f4B', *v[:6], *(max(0, min(255, round(x))) for x in v[6:10]))
            groups[-1] += struct.pack(f'<{len(v)-10}f', *v[10:])
            positions.append(v[:3])
        rows.append(bytes(rec))
        kept_names.append(names[j])
    groups = [vb for vb in groups if vb]
    counts = [r for i, r in enumerate(rows) if not i or u32(r,48) != u32(rows[i-1],48)]
    struct.pack_into('<3I', header, 16, len(rows), sum(len(vb)//STRIDES[u32(r,48)] for vb,r in zip(groups,counts)), len(groups))
    struct.pack_into('<I', header, 44, len(output_indices))
    out = Builder(position+8)
    for part in children(solid):
        if part.kind == 0x80134100:
            mesh = Builder(out.position+8)
            mesh.add(0x134900, bytes(header), 16)
            mesh.add(0x134b02, b''.join(rows), 16)
            ib = struct.pack(f'<{len(output_indices)}H', *output_indices)
            mesh.add(0x134b03, ib+bytes(-len(ib)%4), 16)
            for vb in groups:
                mesh.add(0x134b01, bytes(vb), 16)
            for name in kept_names:
                mesh.add(name.kind, name.payload)
            out.data += Chunk(part.kind, bytes(mesh.data), out.position).encode()
        elif part.kind == 0x134011:
            sh = bytearray(aligned_payload(part))
            struct.pack_into('<I', sh, 20, len(output_indices)//3)
            limit = float.fromhex('0x1.fffffep+127')
            lo, hi = bounds(positions) if positions else ((limit,)*3, (-limit,)*3)
            struct.pack_into('<3f', sh, 32, *lo)
            struct.pack_into('<3f', sh, 48, *hi)
            out.add(part.kind, bytes(sh), 16)
        else:
            import c1_world as w
            w.append_at_residue(out, part)
    return Chunk(solid.kind, bytes(out.data), position)


def clip_floor_root(root, targets, deck, position, join_height):
    import c1_world as w
    body = Builder(position+8)
    for part in children(root):
        if part.kind == 0x80134010 and link.solid_key(part) in targets:
            body.pad(128)
            body.data += clip_floor_solid(part, targets[link.solid_key(part)], deck, body.position, join_height).encode()
        else:
            w.append_at_residue(body, part)
    return Chunk(root.kind, bytes(body.data), position)


def render_join_height(deck, end_meshes):
    """Extend the baked top surface into the native floor at the edge of each end copy."""
    from ground import Face

    height = height_sampler(
        [Face(tuple((-p[1]-centre[1], p[2]+centre[2], p[0]+centre[0]) for p in tri),
              0, 0, 0, 0, 0)
         for solid, centre in end_meshes for tri in link.mesh(solid)])

    def at(s, l):
        inner_l = min(15.97, max(-15.97, l))
        inner_s = min(deck.cut(1, inner_l)-.005, max(deck.cut(0, inner_l)+.005, s))
        x, h, z = deck.point(inner_s, inner_l)
        drawn = height(x, z, h+.05)
        return deck.height(s, l)+(drawn-h if drawn is not None else 0.)-.002

    return at


def drop_spawns(root, override_rows):
    """Remove the 64-byte scenery physics spawns (0x34027) bound to a dropped instance.

    Count at +10; each record's +40 is a global override row (scene, instance)
    (008179B0/00817250, the c3_link pattern)."""
    raw = aligned_payload(root)
    count = struct.unpack_from('<H', raw, 10)[0]
    require(len(raw) == 16+64*count, 'scenery physics record stride')
    keep = []
    for p in range(16, len(raw), 64):
        override = u32(raw, p+40)
        require(override < len(override_rows)//6, 'scenery physics override index')
        scene, instance = struct.unpack_from('<2H', override_rows, 6*override)
        if instance not in DROP.get(scene, ()):
            keep.append(raw[p:p+64])
    header = bytearray(raw[:16])
    struct.pack_into('<H', header, 10, len(keep))
    pad = -(root.offset+8) % 16
    return Chunk(root.kind, root.payload[:pad]+header+b''.join(keep), root.offset)


def rebased_overrides(payload):
    """Override IDs stay stable; rows of dropped instances point at the absent scene 0, whose
    lookup slot is null (Carbon 007A2D50 skips it), the others shift down past the dropped."""
    out = bytearray(payload)
    for p in range(0, len(out)//6*6, 6):
        scene, instance = struct.unpack_from('<2H', out, p)
        drop = DROP.get(scene)
        if drop:
            if instance in drop:
                struct.pack_into('<2H', out, p, 0, 0)
            else:
                struct.pack_into('<H', out, p+2, instance-sum(i < instance for i in drop))
    return bytes(out)


def apply(tracks, grades=None):
    """Called once, after the ordinary coast-placement pair is complete."""
    import c1_world as w
    from merge import load_index, read_section
    index, stream, _ = load_index(tracks, 'L5RA')
    require(all(s.number != 0 for s in index.sections), 'override tombstone scene is occupied')
    p = build_parts(index, stream, grades)
    roots, deck, moves, starts, step = p['roots'], p['deck'], p['moves'], p['starts'], p['step']
    source_scene, source_row, solid, local, model = p['source']
    taken = used_keys(index, stream)
    keys = [KEY_BASE+i for i in range(len(moves))]
    require(not taken & set(keys), 'link solid keys already used')
    sidecar = next((c.payload[185*32:186*32] for c in source_scene.extras if c.kind == 0x3410d), bytes(32))
    normal = lambda q: deck.normal(dot(sub(q, deck.origin), deck.x), dot(sub(q, deck.origin), deck.z))
    centres = [tuple(round(v*16)/16 for v in render(deck.point(s+step/2, 0.))) for s in starts]
    boxes, end_meshes = [], []
    for i, (move, key, centre) in enumerate(zip(moves, keys, centres)):
        baked, box = copy_solid(solid, source_row, move, normal, key, centre, 0)
        boxes.append(box)
        if i in (0, len(moves)-1):
            end_meshes.append((baked, centre))
    join_height = render_join_height(deck, end_meshes)
    override_rows = one(index.parts, 0x34108).payload
    rail_row, rail_model, rail_sidecar = rail_source(index, stream)
    floor_targets, floor_homes = floor_sources(index, stream)

    def host_scene(scene):
        first_model = len(scene.models)//72
        precull = len(scene.precull)//128
        models, instances = bytearray(scene.models), bytearray(scene.instances)
        for i, (key, centre, box) in enumerate(zip(keys, centres, boxes)):
            m = bytearray(model)
            struct.pack_into('<3I', m, 24, key, key, key)
            models += m
            instances += instance_row(source_row, centre, box, first_model+i, precull)
        rails = rail_rows(deck, rail_row, first_model+len(keys), precull)
        models += rail_model
        instances += b''.join(rails)
        extras = []
        for c in scene.extras:
            require(c.kind == 0x3410d, 'undecoded host scenery sidecar')
            extras.append(Chunk(c.kind, c.payload+sidecar*len(moves)+rail_sidecar*len(rails)))
        return replace(scene, models=bytes(models), instances=bytes(instances),
                       tree=link.tree(bytes(instances)), precull=scene.precull+bytes(128),
                       extras=tuple(extras))

    def host_solids(out):
        # One solid pack holding the copies, after the host's own roots.
        template = next(r for r in roots[1247] if r.kind == 0x80134000 and solid in children(r))
        out.pad(128)
        position = out.position
        body = Builder(position+8)
        hp = children(one(children(template), 0x80134001))
        info = bytearray(one(hp, 0x134002).payload)
        struct.pack_into('<I', info, 12, len(keys))
        body.pad(16)
        body.add(0x80134001, b''.join(c.encode() for c in
                 (Chunk(0x134002, bytes(info)), Chunk(0x134003, b''.join(struct.pack('<2I', k, 0) for k in keys)),
                  Chunk(0x80134008, b''))))
        for move, key, centre in zip(moves, keys, centres):
            body.pad(128)
            body.data += copy_solid(solid, source_row, move, normal, key, centre, body.position)[0].encode()
        out.data += Chunk(0x80134000, bytes(body.data), position).encode()

    # Collision: one pack (lowest free key) and the tile cells under it; walls across the deck opened.
    map_raw = collision_body(one(index.parts, w.MAP))
    city = grid.read_city(index, stream)
    pack_key = next(i for i in range(1, grid.PACK_LIMIT) if i not in city.packs)
    source_pack = Pack(city.packs[1512])
    raw_pack = make_pack(source_pack, p['donor'], deck, starts, step, pack_key)
    descriptor = grid.tag_data(map_raw, collision_tags(map_raw, grid.CDAT)[grid.CGRD])
    # The chain's segments go into the grid's road selectors too (family 3): every native
    # segment is listed in the cells under it, and AI cars find their road through them.
    graph, _, link_segments = road_map(map_raw, deck, starts, step)
    homes = {}
    for section in index.sections:
        for c in chunks(read_section(stream, section)):
            if c.kind == w.PACK:
                homes[u32(collision_body(c), 4)] = section.number
    road_keys = set()
    for cut, inward in ((deck.s0, 1), (deck.s1, -1)):
        for i in range(21):
            for l in range(-16, 17, 2):
                q = deck.point(cut+inward*i, l)
                hit = p['world'].find_face_below(q[0], q[2], q[1]+2.)
                if hit is not None and hit.height > q[1]-3.:
                    road_keys.add(hit.face.pack)
    trims = {}
    for key, aid, edges, cut in walls(deck, city.packs):
        trims.setdefault(homes[key], {}).setdefault(key, []).append((aid, edges, cut))
    replacements = {}
    for number in sorted({HOST, 2600, *DROP_SECTIONS, *trims, *floor_homes, *(homes[k] for k in road_keys)}):
        per_pack = trims.get(number, {})
        out = Builder(0)
        for root in inventory(index, stream, (number,))[number]:
            body = collision_body(root) if root.kind == w.PACK else None
            if root.kind == 0x80134000 and number in floor_homes:
                out.pad(128)
                out.data += clip_floor_root(root, floor_targets, deck, out.position, join_height).encode()
            elif root.kind == w.SCENE:
                scene = w.scene_data(root)
                if number == HOST and scene.number == HOST:
                    scene = host_scene(scene)
                elif scene.number in DROP:
                    require(scene.number in DROP_SECTIONS.get(number, ()), 'link drop scene in another section')
                    scene = drop_scenery(scene)
                elif scene.number in HIDE:
                    scene = hide_scenery(scene)
                else:
                    w.append_at_residue(out, root)
                    continue
                out.pad(128)
                out.data += link.scene_chunk(scene, out.position).encode()
            elif root.kind == 0x34027 and number in DROP_SECTIONS:
                w.append_at_residue(out, drop_spawns(root, override_rows))
            elif body is not None and (u32(body, 4) in per_pack or u32(body, 4) in road_keys):
                out.pad(16)
                key = u32(body, 4)
                if key in road_keys:
                    body = clear_road_collision(body, deck)
                if key in per_pack:
                    body = link.trim_barriers(body, per_pack[key])
                out.add(w.PACK, body, 16)
            elif number == 2600 and root.kind == w.TILE:
                out.pad(16)
                out.add(w.TILE, link.cells(collision_body(root), descriptor, Pack(raw_pack), link_segments), 16)
            else:
                w.append_at_residue(out, root)
        if number == HOST:
            host_solids(out)
        if number == 2600:
            out.pad(16)
            out.add(w.PACK, raw_pack, 16)
        replacements[number] = bytes(out.data)
    additions = {row: (HOST,) for row in LINK_ROWS}
    for row, extra in SEAM_ROWS.items():
        additions[row] = (*additions.get(row, ()), *extra)
    for row in (1833, 1835, 1838):
        additions[row] = (*additions.get(row, ()), 2161, 2162, 2177, 2319)
    parts = {w.MAP: graph, w.vis.CONTAINER: rows_with(w.vis.payload_of(index), additions),
             0x34108: rebased_overrides(override_rows)}
    link.rewrite(tracks, index, stream, replacements, parts)
    far_view(tracks)


def measure(index, stream, base_index, base_stream):
    """Acceptance numbers from the written pair against the pair without the link."""
    import c1_world as w
    world, base = w.ground.World(index, stream), w.ground.World(base_index, base_stream)
    new_keys = world.packs.keys()-base.packs.keys()
    require(len(new_keys) == 1, 'link pack count differs')
    key = next(iter(new_keys))
    pack = world.packs[key]
    p = build_parts(base_index, base_stream)
    deck, starts, step = p['deck'], p['starts'], p['step']
    count = len(pack.instances)//64
    require(count == len(starts), 'link pack instance count differs')
    faces = [list(pack.faces(i)) for i in range(count)]
    everything = sum(faces, [])
    height_at = height_sampler(everything)

    def deck_at(s, l, piece=None):
        q = deck.point(s, l)
        return height_at(q[0], q[2])

    # Junction: deck 0.15 m inside each end cut against the old road 0.15 m outside it.
    joins = {}
    for name, s, inward, piece in (('palmont', deck.s0, 1., 0), ('rockport', deck.s1, -1., count-1)):
        steps, misses = [], 0
        for i in range(129):
            l = -15.8+31.6*i/128  # the collision copy spans +-15.88 m at its end rows
            s = deck.cut(0 if inward == 1 else 1, l)
            inside = deck_at(s+.15*inward, l, piece)
            q = deck.point(s-.15*inward, l)
            hit = base.find_face_below(q[0], q[2], q[1]+1.)
            if inside is None or hit is None:
                misses += 1
                continue
            steps.append(inside-hit.height)
        joins[name] = dict(max_step=max(map(abs, steps), default=math.inf), misses=misses,
                           mean_step=sum(steps)/len(steps) if steps else math.inf)
    # Seams between consecutive copies (collision), along each shared cut.
    seam = 0.
    for i in range(1, count):
        s = starts[i]
        for l in range(-15, 16, 3):
            a, b = deck_at(s-.1, l, i-1), deck_at(s+.1, l, i)
            require(a is not None and b is not None, 'link collision seam hole')
            expect = deck.height(s+.1, l)-deck.height(s-.1, l)
            seam = max(seam, abs(b-a-expect))
    # Steps along the deck (collision): height change between samples 0.05 m apart, less the deck's own.
    along, gaps = 0., 0
    for l in (-14., -7., 0., 7., 14.):
        prev = None
        for k in range(int((deck.s1-deck.s0-.1)/.05)):
            s = deck.station(deck.s0+.05+.05*k, l)
            i = min(int((s-deck.s0)/step), count-1)
            h = height_at(*deck.point(s, l)[0::2])
            if h is None:               # a gap between copies (the donor's cuts sit up to 7 cm short of 0/1)
                gaps, prev = gaps+1, None
                continue
            if prev is not None:
                along = max(along, abs(h-prev[1]-(deck.height(s, l)-deck.height(prev[0], l))))
            prev = (s, h)
    # The live lookup finds the deck along its whole length (grid cells and pack).
    holes, worst = 0, 0.
    for k in range(int((deck.s1-deck.s0)//2)+1):
        s = deck.s0+.5+2*k
        for l in range(-14, 15, 7):
            q = deck.point(deck.station(min(s, deck.s1-.5), l), l)
            hit = world.find_face_below(q[0], q[2], q[1]+1.)
            if hit is None or hit.face.pack != key:
                holes += 1
            else:
                worst = max(worst, abs(hit.height-q[1]))
    raw = collision_body(one(index.parts, w.MAP))
    counts, arrays, ns, ss, _ = roads._reader(raw)
    adjacency = {}
    for seg in ss:
        adjacency.setdefault(seg[0], set()).add(seg[1])
        adjacency.setdefault(seg[1], set()).add(seg[0])
    seen, todo = {PALMONT}, [PALMONT]
    base_nodes = len(base.nodes)
    while todo:
        n = todo.pop()
        for m in adjacency.get(n, ()):
            if m not in seen and (m >= base_nodes or m == ROCKPORT):
                seen.add(m)
                todo.append(m)
    table = w.vis.read(w.vis.payload_of(index))
    sizes = {s.number: s.size for s in index.sections}
    row_bytes = {row.number: sum(sizes.get(n, 0) for n in set(row.entries)|{2400, 2600} if n != 2500)
                 for row in table.rows}
    hosted = {row.number: DECK_SECTION in row.entries for row in table.rows if row.number in LINK_ROWS}
    city, base_city = grid.read_city(index, stream), grid.read_city(base_index, base_stream)
    after = [w[:3] for w in walls(deck, {k: v for k, v in city.packs.items() if k != key})]
    before = [w[:3] for w in walls(deck, base_city.packs)]
    rails = rails_on_deck(index, stream, deck)
    rail_cover = wall_cover(pack, deck)
    ground_rows = {row.number: bool({GROUND, SHORE_SECTION} & set(row.entries))
                   for row in table.rows if row.number in SEAM_ROWS}
    (props, unread), (props_before, _) = props_in_deck(index, stream, deck), props_in_deck(base_index, base_stream, deck)
    overrides_moved = moved_overrides(index, stream, base_index, base_stream,
                                     [(sn, i, name) for sn, drops in DROP.items() for i, name in drops.items()])
    profiles = collision_profiles(world, deck)
    obstructions = approach_instances(index, stream, deck)
    return dict(props_in_deck=props, props_in_deck_before=props_before, props_unread=unread,
                overrides_moved=overrides_moved,
                walls_before=before, walls_after=after, pack=key, pieces=count, piece_length=step, grades=deck.grades, joins=joins,
                collision_seam_max=seam, deck_step_max=along, rails=rails, rail_walls=rail_cover, deck_gaps=gaps, lookup_holes=holes, lookup_height_max=worst,
                graph=counts, route=ROCKPORT in seen, host_rows=hosted, ground_rows=ground_rows,
                worst_row_bytes=max(row_bytes.values()), pool=w.POOL_BYTES,
                collision_profiles=profiles, approach_instances=obstructions, rail_ranges=deck.rail_ranges)


def height_sampler(faces, box=None, references=None):
    """An independent face oracle with two-metre spatial buckets for finely sampled strips."""
    buckets = {}
    for face in faces:
        lo, hi = bounds(face.vertices)
        xa, xb, za, zb = math.floor(lo[0]/2), math.floor(hi[0]/2), math.floor(lo[2]/2), math.floor(hi[2]/2)
        if box is not None:
            xa, xb, za, zb = max(xa, box[0]), min(xb, box[1]), max(za, box[2]), min(zb, box[3])
        for x in range(xa, xb+1):
            for z in range(za, zb+1):
                buckets.setdefault((x, z), []).append(face)
    def height(x, z, below=math.inf):
        allowed = set(references(x,z)) if references is not None else None
        hits = (f.height(x, z) for f in buckets.get((math.floor(x/2), math.floor(z/2)), ())
                if allowed is None or (f.pack << 16 | f.instance) in allowed)
        return max((h for h in hits if h is not None and h <= below), default=None)
    return height


def collision_profiles(world, deck):
    """Actual highest collision every half metre across the full deck, +/-30 m from each cut.

    Missing exterior samples mean the straight projection leaves the native road, not a deck hole.
    Acceptance covers the cut and the 30 m deck approach; exterior curbs remain in the full profile.
    """
    out = {}
    for name, cut, inward in (('palmont', deck.s0, 1), ('rockport', deck.s1, -1)):
        refs, points = set(), []
        for i in range(-30, 31, 2):
            for l in LATERALS:
                q = deck.point(deck.cut(0 if inward == 1 else 1, l)+i, l)
                points.append(q)
                refs.update(world.references(q[0], q[2]))
        lo, hi = bounds(points)
        box = (math.floor(lo[0]/2)-1, math.floor(hi[0]/2)+1,
               math.floor(lo[2]/2)-1, math.floor(hi[2]/2)+1)
        height = height_sampler([f for ref in refs for f in world.faces(ref)], box, world.references)
        lanes = []
        for l in LATERALS:
            def at(offset):
                q = deck.point(deck.cut(0 if inward == 1 else 1, l)+offset, l)
                return height(q[0], q[2], q[1]+2.)
            hh = [at(i) for i in range(-30, 31)]
            grades = [None if a is None or b is None else math.degrees(math.atan(b-a))
                      for a, b in zip(hh, hh[1:])]
            changes = [None if a is None or b is None else b-a for a, b in zip(grades, grades[1:])]
            approach = [abs(v) for i, v in enumerate(changes, -29) if v is not None and 0 <= i*inward <= 29]
            # Bracket the collision overlap so the check includes the native road.
            before, after = at(-.05), at(.05)
            require(before is not None and after is not None and changes[29] is not None,
                    f'{name} collision mouth has no surface at lateral {l}')
            lanes.append(dict(lateral=l, heights=hh, grades=grades, grade_changes=changes,
                              step=abs(after-before), cut_grade_break=abs(changes[29]),
                              approach_grade_break=max(approach), exterior_missing=sum(v is None for v in hh)))
        out[name] = lanes
    return out


def approach_instances(index, stream, deck):
    """Rail rows in the road openings, and the resident static reflection sky's scenery state."""
    import c1_world as w
    from merge import read_section
    out = []
    for section in index.sections:
        if section.number not in (HOST, DECK_SECTION, 2600):
            continue
        for root in chunks(read_section(stream, section)):
            if root.kind != w.SCENE:
                continue
            sc = w.scene_data(root)
            for i in range(len(sc.instances)//96):
                row = sc.instances[i*96:(i+1)*96]
                model = struct.unpack_from('<h', row, 84)[0]
                key = u32(sc.models, model*72+24)
                name = model_name(sc, i)
                p = physics((0., 0., 0.), row)
                s, l = _sl(deck, p)
                if key == RAIL_KEY and abs(abs(l)-RAIL_LATERAL) < .1:
                    a, b = sorted(_sl(deck, physics((x, 0., 0.), row))[0] for x in (0., RAIL_LENGTH))
                    start, end = deck.rail_ranges[-1 if l < 0 else 1]
                    if a < start-.05 or b > end+.05:
                        out.append(dict(section=section.number, scene=sc.number, instance=i, model=name,
                                        position=p, station=(a, b), kind='rail'))
                if section.number == 2600 and sc.number == 2600 and i == 1:
                    require(name == 'SKY_SPECULAR', 'reflection sky instance moved')
                    flags = u32(row, 12)
                    if flags & 0xc0000 != 0xc0000 or flags & 0x100:
                        out.append(dict(section=2600, scene=2600, instance=i, model=name,
                                        position=p, flags=flags, kind='static_sky'))
    return out


def _sl(deck, p):
    d = sub(p, deck.origin)
    return dot(d, deck.x), dot(d, deck.z)


def rails_on_deck(index, stream, deck):
    """Per deck edge: rail instances in the deck scene and the deck length they cover (their base
    ends' stations, within 0.3 m of the edge lateral and 0.05 m of the deck surface)."""
    import c1_world as w
    from merge import read_section
    section = next(s for s in index.sections if s.number == DECK_SECTION)
    scene = next(w.scene_data(c) for c in chunks(read_section(stream, section))
                 if c.kind == w.SCENE and w.scene_data(c).number == DECK_SECTION)
    out = {}
    for i in range(len(scene.instances)//96):
        row = scene.instances[i*96:i*96+96]
        if u32(scene.models, struct.unpack_from('<h', row, 84)[0]*72+24) != RAIL_KEY:
            continue
        ends = [physics((x, 0., 0.), row) for x in (0., RAIL_LENGTH)]
        sl = [_sl(deck, p) for p in ends]
        if all(abs(abs(l)-RAIL_LATERAL) < .3 and abs(p[1]-deck.height(s, l)) < .05 for (s, l), p in zip(sl, ends)):
            side = 'left' if sl[0][1] < 0 else 'right'
            out.setdefault(side, []).append(sorted(s for s, _ in sl))
    covered = {}
    for side, spans in out.items():
        spans.sort()
        start, end = deck.rail_ranges[-1 if side == 'left' else 1]
        reach, total = start, 0.
        for a, b in spans:
            total += max(0., min(b, end)-max(a, reach))
            reach = max(reach, b)
        covered[side] = dict(count=len(spans), covered=total/(end-start))
    return covered


def wall_cover(pack, deck):
    """Per deck edge: the deck length the link pack's barriers cover at the rail line (within 0.3 m of the
    wall lateral, Y range from 0.5 m under the deck to 1.3 m over it at both ends, the deck centre on the
    barrier's right) and how many there are."""
    rows = {struct.unpack_from('<H', pack.instances, i*64+26)[0]: pack.instances[i*64:i*64+64]
            for i in range(len(pack.instances)//64)}
    spans = {}
    for aid, article in pack.articles.items():
        translation = struct.unpack_from('<3f', rows[aid], 48)
        _, at, count, _ = struct.unpack_from('<4H', article)
        for e in range(count):
            a, b = (sub(struct.unpack_from('<3f', article, 16+at+32*e+o), translation) for o in (0, 16))
            low, high = min(a[1], b[1]), max(a[1], b[1])
            ends = [_sl(deck, p) for p in (a, b)]
            if not all(abs(abs(l)-RAIL_WALL) < .3 and
                       min(deck.mouths[0])-1 <= s <= max(deck.mouths[1])+1 for s, l in ends):
                continue
            if any(low > deck.height(s, l)-.5 or high < deck.height(s, l)+1.3 for s, l in ends):
                continue
            c = deck.point((ends[0][0]+ends[1][0])/2, 0.)
            if (b[0]-a[0])*(c[2]-a[2])-(b[2]-a[2])*(c[0]-a[0]) > 0:
                continue
            spans.setdefault('left' if ends[0][1] < 0 else 'right', []).append(sorted(s for s, _ in ends))
    out = {}
    for side, found in spans.items():
        found.sort()
        start, end = deck.rail_ranges[-1 if side == 'left' else 1]
        reach, total = start, 0.
        for a, b in found:
            total += max(0., min(b, end)-max(a, reach))
            reach = max(reach, b)
        out[side] = dict(count=len(found), covered=total/(end-start))
    return out


def props_in_deck(index, stream, deck):
    """(scene, instance, name) of every instance drawn from a link row whose mesh triangles reach the
    driving volume: deck s0..s1, |l| <= 16 m, deck +0.03 to +4 m (triangles sampled every <= 0.25 m)."""
    import c1_world as w
    from merge import read_section
    table = w.vis.read(w.vis.payload_of(index))
    drawn = set(n for r in table.rows if r.number in LINK_ROWS for n in r.entries)
    candidates = []
    for section in index.sections:
        if section.number not in drawn:
            continue
        for root in chunks(read_section(stream, section)):
            if root.kind != w.SCENE:
                continue
            scene = w.scene_data(root)
            for i in range(len(scene.instances)//96):
                lo, hi = struct.unpack_from('<3f', scene.instances, i*96), struct.unpack_from('<3f', scene.instances, i*96+16)
                corners = [_sl(deck, (-(lo[1]+(hi[1]-lo[1])*fy), 0., lo[0]+(hi[0]-lo[0])*fx))
                           for fx in (0., 1.) for fy in (0., 1.)]
                if (max(c[0] for c in corners) < min(deck.mouths[0]) or min(c[0] for c in corners) > max(deck.mouths[1]) or
                        max(c[1] for c in corners) < -16 or min(c[1] for c in corners) > 16):
                    continue
                m = struct.unpack_from('<h', scene.instances, i*96+84)[0]
                if scene.number in (HOST, DECK_SECTION) and u32(scene.models, m*72+24) == RAIL_KEY:
                    continue        # the link's own side rails (|l| 15.2-15.8 m), checked by rails_on_deck
                candidates.append((scene, i, u32(scene.models, m*72+24)))
    keys = {k for _, _, k in candidates}
    solids = {}
    for section in index.sections:
        for s in link.solids(list(chunks(read_section(stream, section)))):
            if link.solid_key(s) in keys:
                solids.setdefault(link.solid_key(s), s)
    found, unread = [], []
    for scene, i, key in candidates:
        row = scene.instances[i*96:i*96+96]
        require(key in solids, f'link volume: no solid for scene {scene.number} instance {i}')
        try:
            triangles = link.mesh(solids[key])
        except KeyError:            # a vertex format the reader has no stride for
            unread.append((scene.number, i, model_name(scene, i)))
            continue
        if any(_in_volume(deck, [physics(v, row) for v in tri]) for tri in triangles):
            found.append((scene.number, i, model_name(scene, i)))
    return found, unread


def _in_volume(deck, tri):
    """A triangle reaches the driving volume: small ones sampled every <= 0.25 m; large ones
    (terrain, sea) by their plane height on a 0.5 m (s, l) grid over the corridor part they cover.
    The deliberate native-ground overlap (20 mm left, 2 mm right/mouths) is a seam,
    checked by surface rays; exclude it with 0.5 mm float32 serialization tolerance.
    """
    sl = [_sl(deck, p) for p in tri]
    if (max(v[0] for v in sl) < min(deck.mouths[0]) or min(v[0] for v in sl) > max(deck.mouths[1]) or
            max(v[1] for v in sl) < -16 or min(v[1] for v in sl) > 16):
        return False
    edge = max(math.dist(tri[k], tri[(k+1) % 3]) for k in range(3))
    (s0, l0), (s1, l1), (s2, l2) = sl
    det = (s1-s0)*(l2-l0)-(s2-s0)*(l1-l0)
    if edge > 8. and abs(det) > 1e-3*edge*edge:
        lo_s, hi_s = max(min(deck.mouths[0]), min(s0, s1, s2)), min(max(deck.mouths[1]), max(s0, s1, s2))
        lo_l, hi_l = max(-16., min(l0, l1, l2)), min(16., max(l0, l1, l2))
        for i in range(int((hi_s-lo_s)/.5)+1):
            s = lo_s+.5*i
            for j in range(int((hi_l-lo_l)/.5)+1):
                l = lo_l+.5*j
                a = ((s-s0)*(l2-l0)-(s2-s0)*(l-l0))/det
                b = ((s1-s0)*(l-l0)-(s-s0)*(l1-l0))/det
                if a >= 0 and b >= 0 and a+b <= 1 and deck.cut(0, l)+.0025 <= s <= deck.cut(1, l)-.0025 and -15.9795 < l < 15.9975:
                    y = tri[0][1]+(tri[1][1]-tri[0][1])*a+(tri[2][1]-tri[0][1])*b
                    if .03 < y-deck.height(s, l) < 4.:
                        return True
        return False
    n = min(64, max(1, math.ceil(edge/.25)))
    for a in range(n+1):
        for b in range(n+1-a):
            p = tuple(tri[0][k]+(tri[1][k]-tri[0][k])*a/n+(tri[2][k]-tri[0][k])*b/n for k in range(3))
            s, l = _sl(deck, p)
            if -15.9795 < l < 15.9975 and deck.cut(0, l)+.0025 <= s <= deck.cut(1, l)-.0025 and .03 < p[1]-deck.height(s, l) < 4.:
                return True
    return False


def moved_overrides(index, stream, base_index, base_stream, removed):
    """Override rows and physics spawns against the pair without the link: a row whose instance is
    gone must point at scene 0 and name a removed instance; every other row must name an instance with
    the same model key. Returns the count of rows that differ from that."""
    import c1_world as w
    from merge import read_section
    gone = {(n, i) for n, i, _ in removed}
    def scenes(ix, st):
        out = {}
        for section in ix.sections:
            for root in chunks(read_section(st, section)):
                if root.kind == w.SCENE:
                    scene = w.scene_data(root)
                    if scene.number in {n for n, _ in gone}:
                        out[scene.number] = scene
        return out
    new, old = scenes(index, stream), scenes(base_index, base_stream)
    key = lambda sc, i: u32(sc.models, struct.unpack_from('<h', sc.instances, i*96+84)[0]*72+24)
    rows, base_rows = one(index.parts, 0x34108).payload, one(base_index.parts, 0x34108).payload
    require(len(rows) == len(base_rows), 'link override row count differs')
    bad = 0
    for p in range(0, len(rows)//6*6, 6):
        (sn, i), (bn, j) = struct.unpack_from('<2H', rows, p), struct.unpack_from('<2H', base_rows, p)
        if bn not in old:
            bad += (sn, i) != (bn, j)
        elif (bn, j) in gone:
            bad += (sn, i) != (0, 0)
        else:
            bad += sn != bn or i >= len(new[bn].instances)//96 or key(new[bn], i) != key(old[bn], j)
    for section in index.sections:      # no physics spawn may stay bound to a removed instance
        for root in chunks(read_section(stream, section)):
            if root.kind == 0x34027:
                raw = aligned_payload(root)
                for q in range(16, 16+64*struct.unpack_from('<H', raw, 10)[0], 64):
                    bad += struct.unpack_from('<2H', rows, 6*u32(raw, q+40)) == (0, 0)
    return bad


def road_index(index, stream, base_index):
    """The link's road segments (ids past the unlinked pair's) missing from every cell's
    road selectors (grid family 3). Every native segment is listed in at least one cell;
    the chain built without its selectors had 0 of 21 listed and AI cars stopped at its ends."""
    import c1_world as w
    from collision import families
    native = roads._source(collision_body(one(base_index.parts, w.MAP)))[1]['segments']
    city = grid.read_city(index, stream)
    listed = {v for record in city.cells for v, in struct.iter_unpack('<I', families(record)[3])}
    chain = range(native, city.segments)
    return dict(segments=len(chain), missing=[s for s in chain if s not in listed],
                native_missing=sum(s not in listed for s in range(native)))


def check(directory, mw_root, carbon_root):
    """The ordinary check on the pair rebuilt without the link, then the link's numbers."""
    import tempfile
    import c1_world as w
    from pathlib import Path
    from merge import load_index, read_section
    import c3_crossing
    tracks = Path(directory)/'TRACKS'
    index, stream, raw_index = load_index(tracks, 'L5RA')
    require(index.encode() == raw_index, 'link written index round trip differs')
    with tempfile.TemporaryDirectory(prefix='.c3-coast-base-', dir=Path(directory).parent) as tmp:
        stage = Path(tmp)
        w._write_pair(mw_root, carbon_root, stage, shift=c3_crossing.COAST_SHIFT, _link=False)
        report = w.check(stage, mw_root, carbon_root, shift=c3_crossing.COAST_SHIFT, _link=False)
        base, base_stream, _ = load_index(stage/'TRACKS', 'L5RA')
        originals = {s.number: s for s in base.sections}
        changed = sorted(s.number for s in index.sections if s.number not in originals or
                         read_section(stream, s) != read_section(base_stream, originals[s.number]))
        measured = measure(index, stream, base, base_stream)
        measured['road_index'] = road_index(index, stream, base)
    require(set(changed) >= {HOST, DECK_SECTION, SHORE_SECTION, LANDMARK_SECTION, 1597, 2600, *DROP_SECTIONS}
            and len(changed) <= 21,
            f'link changed other sections: {changed}')
    measured['far_rows'] = check_far_rows(index, stream)
    check_next_rows(index)
    check_one_sea(index, stream)
    measured['far_precull'] = check_far_precull(index, stream)
    # Unread meshes may only be panorama sea planes (effect 26 has no decoded stride).
    require(not measured['props_in_deck'] and measured['overrides_moved'] == 0 and
            all(n.startswith('PAN_Ocean') for _, _, n in measured['props_unread']),
            f"link scenery in the deck: {measured['props_in_deck']}, overrides moved {measured['overrides_moved']}")
    require(measured['walls_before'] and not measured['walls_after'], f"link walls: {measured['walls_after']}")
    j = measured['joins']
    require(all(v['max_step'] <= .10 and v['misses'] == 0 for v in j.values()), f'link junction step: {j}')
    # pair_d (fixed +/-6 % tangents and donor-spaced end vertices) fails: Palmont's centre lip is
    # 25 mm, lane grade break 2.68 degrees. Its generated rails cross the native road openings,
    # and the fixed-world SKY_SPECULAR resident row still passes the normal scenery gate.
    for name, lanes in measured['collision_profiles'].items():
        bad = [(v['lateral'], v['step'], v['cut_grade_break'], v['approach_grade_break']) for v in lanes
               if v['step'] > .01 or v['cut_grade_break'] > 2. or v['approach_grade_break'] > 2.]
        require(not bad, f'link collision approach: {name}: lateral, step, cut/approach grade break {bad}')
    require(not measured['approach_instances'], f"link road/sky obstructions: {measured['approach_instances']}")
    require(measured["collision_seam_max"] <= .03 and measured['lookup_holes'] == 0, f'link deck: {measured}')
    # Along the deck every 0.05 m at 5 laterals: no gap, no step over 0.004 m (the 1/128 m grid's half step
    # plus the deck's own change). The donor-residual bake measured 0.0195 m and 50 gaps at the seams.
    require(measured['deck_step_max'] <= .004 and measured['deck_gaps'] == 0,
            f"link deck step {measured['deck_step_max']}, gaps {measured['deck_gaps']}")
    require(measured['route'] and all(measured['host_rows'].values()), f'link route/rows: {measured}')
    require(measured['worst_row_bytes'] <= w.POOL_BYTES, 'link row exceeds pool')
    r = measured['road_index']
    require(r['segments'] and not r['missing'] and not r['native_missing'], f'link road selectors: {r}')
    # Side rails on both edges over the whole deck (the pair without them: none, 0 %).
    require(all(measured['rails'].get(side, {}).get('covered', 0.) > .999 for side in ('left', 'right')),
            f"link side rails: {measured['rails']}")
    # The rails are solid: collision walls at their inner face along both edges (pair_c without them: none, 0 %,
    # and a car driven into the left edge at s 148-162 left the deck for the sea floor).
    require(all(measured['rail_walls'].get(side, {}).get('covered', 0.) > .999 for side in ('left', 'right')),
            f"link rail walls: {measured['rail_walls']}")
    # Retain the original middle/end ground guarantee; check_far_rows also requires
    # that same native far shore at all three Palmont camera rows.
    require(len(measured['ground_rows']) == len(SEAM_ROWS) and all(measured['ground_rows'].values()),
            f"link ground rows {measured['ground_rows']}")
    report['link'] = measured
    # The ordinary report above describes the unlinked reconstruction. Bind proof
    # identities to the pair actually checked, including the new scenery section.
    import hashlib
    report['records'] = len(index.sections)
    for path in (tracks/'L5RA.BUN', stream):
        digest = hashlib.sha256()
        with path.open('rb') as file:
            for block in iter(lambda: file.read(4 << 20), b''):
                digest.update(block)
        report['files'][path.name] = dict(bytes=path.stat().st_size, sha256=digest.hexdigest())
    report['unverified'] = [*report.get('unverified', []), 'link surface appearance and live driving']
    return report

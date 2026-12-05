#!/usr/bin/env python3
"""Summarize a G4 voice trace or compare two committed 5.1 PCM captures."""
import argparse
from collections import Counter, defaultdict
import hashlib
import math
from pathlib import Path
import struct
import sys

HEADER = struct.Struct('<Q18I26f')
OPEN, CLOSE, DRY, RAMP, DUE, PCM, ERROR = range(1, 8)
MIX_START, WET_FLAT, WET_RAMP, MIX_PCM, SPATIAL, BIND_ERROR = range(8, 14)
IMPACT, SCRAPE = 9, 10
FAMILIES = {1: 'Player Ginsu primary', 3: 'Player Ginsu secondary', 4: 'Player engine bank',
            5: 'Opponent engine', 6: 'Cop engine', 7: 'Traffic engine', 2: 'Cop siren',
            8: 'Helicopter rotor', 9: 'Collision stitch',
            10: 'Collision scrape', 11: 'Positioned ambience', 12: 'Other engine'}


def render_input(path, destination):
    """Pin overlapping decoded live samples for the native fixture (8 × 256 frames)."""
    frames = 2048
    windows = defaultdict(list)
    with path.open('rb') as stream:
        if stream.read(8) != b'G4TRACE1':
            raise ValueError('invalid G4 trace header')
        while header := stream.read(HEADER.size):
            if len(header) != HEADER.size:
                break
            frame, kind, handle, generation, _, _, _, _, family, _, _, count, size, *_ = HEADER.unpack(header)
            if kind not in (DRY, RAMP):
                continue
            if count > 256 or size != count * 4:
                raise ValueError('invalid voice PCM extent')
            data = stream.read(size)
            if len(data) != size:
                break
            if not count or family not in (1, 2):
                continue
            key = family, handle, generation
            segments = windows[key]
            if segments and segments[-1][0] + len(segments[-1][1]) // 4 == frame:
                segments[-1][1].extend(data)
            else:
                segments.append((frame, bytearray(data)))
    family_segments = {family: [] for family in FAMILIES}
    for (family, handle, generation), segments in windows.items():
        family_segments[family].extend((start, data, handle, generation) for start, data in segments
                                       if len(data) >= frames * 4)
    for left, ginsu, g_handle, g_gen in family_segments[1]:
        for right, siren, s_handle, s_gen in family_segments[2]:
            start = max(left, right)
            stop = min(left + len(ginsu) // 4, right + len(siren) // 4)
            for frame in range(start, stop - frames + 1, frames):
                a = ginsu[(frame - left) * 4:(frame - left + frames) * 4]
                b = siren[(frame - right) * 4:(frame - right + frames) * 4]
                if not (any(a) and any(b)):
                    continue
                output = a + b
                destination.write_bytes(output)
                print(f'live inputs frame={frame} frames={frames} Ginsu={g_handle}/{g_gen} '
                      f'siren={s_handle}/{s_gen} SHA-256 {hashlib.sha256(output).hexdigest()}')
                return
    raise ValueError('no continuous overlapping Ginsu and siren samples')


def summarize(path):
    active = {}
    opened = {}
    closed = set()
    lives = defaultdict(Counter)
    spans = defaultdict(list)
    expected, captured = Counter(), Counter()
    orphans = errors = truncated = 0
    committed = 0
    with path.open('rb') as stream:
        if stream.read(8) != b'G4TRACE1':
            raise ValueError('invalid G4 trace header')
        while header := stream.read(HEADER.size):
            if len(header) < HEADER.size:
                truncated = 1
                break
            (frame, kind, handle, generation, emitter, instance, player, slot, family, codec, azimuth,
             frames, size, *_rest) = HEADER.unpack(header)
            if kind in (DRY, RAMP):
                if size != frames * 4 or frames > 256:
                    raise ValueError('invalid voice PCM extent')
                if len(stream.read(size)) != size:
                    truncated = 1
                    break
            elif kind == PCM:
                if frame != committed or size != frames * 12:
                    raise ValueError('invalid committed PCM extent')
                committed += frames
                continue
            elif size:
                raise ValueError('unexpected trace payload')
            key = (handle, slot, generation)
            if kind == OPEN:
                orphans += slot in active
                active[slot] = key
                opened[key] = family
            elif kind == ERROR:
                errors += 1
            elif kind in (SPATIAL, BIND_ERROR):
                errors += kind == BIND_ERROR
            elif kind in (CLOSE, DRY, RAMP, DUE):
                if active.get(slot) != key:
                    orphans += 1
                    continue
                if family:
                    opened[key] = family
                if kind == CLOSE:
                    del active[slot]
                    closed.add(key)
                if kind == DUE:
                    expected[key, frame] += 1
                if kind == RAMP:
                    captured[key, frame] += 1
                if kind in (DRY, RAMP) and frames:
                    spans[azimuth].append((frame, frame + frames, family, key))
                    lives[family]['frames'] += frames
                    lives[family]['blocks'] += 1
                    lives[family]['positioned'] += bool(emitter)
            else:
                raise ValueError(f'unknown trace record {kind}')
    overlapped = collisions = 0
    for intervals in spans.values():
        live = []
        for start, end, family, key in sorted(intervals):
            live = [other for other in live if other[0] > start]
            for other_end, other_family, other_key in live:
                if family != other_family:
                    frames = min(end, other_end) - start
                    overlapped += frames
                    collisions += frames * (key[0] == other_key[0] or key[2] == other_key[2])
            live.append((end, family, key))
    for key, family in opened.items():
        lives[family]['opened'] += 1
        lives[family]['closed'] += key in closed
    print('family opened closed active rendered_frames positioned_blocks/blocks')
    for kind, name in FAMILIES.items():
        c = lives[kind]
        print(name, c['opened'], c['closed'], c['opened'] - c['closed'], c['frames'],
              f"{c['positioned']}/{c['blocks']}")
    print(f'orphans={orphans} errors={errors} active_at_cutoff={len(active)} '
          f'committed_frames={committed} truncated_tail={truncated}')
    print(f'equal_bearing_frames={overlapped} identity_collisions={collisions}')
    print(f'ramps_matched={sum((expected & captured).values())}/{sum(expected.values())} '
          f'unexpected={sum((captured - expected).values())}')
    status = path.with_name('g4_status.txt')
    if status.is_file():
        print(status.read_text().strip())
    else:
        print('missing writer status')


class Covariance:
    def __init__(self):
        self.n = self.x = self.y = self.xx = self.yy = self.xy = 0

    def add(self, x, y):
        self.n += 1
        dx, dy = x - self.x, y - self.y
        self.x += dx / self.n
        self.y += dy / self.n
        self.xx += dx * (x - self.x)
        self.yy += dy * (y - self.y)
        self.xy += dx * (y - self.y)


def fit(voices):
    """Pool variation around each voice's mean, excluding fixed sample offsets."""
    xx = sum(voice.xx for voice in voices)
    yy = sum(voice.yy for voice in voices)
    xy = sum(voice.xy for voice in voices)
    if xx <= 1e-12:
        return '—'
    r = f'{xy / math.sqrt(xx * yy):+.3f}' if yy > 1e-12 else '—'
    return f'{r} / {xy / xx:+.4g}'


def coverage(path):
    """Count rendered child slots and fit the gain, pitch and filter observations."""
    families = FAMILIES.copy()
    families[0] = 'Unclassified / bed'
    voice_family = {}
    frames = defaultdict(Counter)
    fit_by_voice = defaultdict(Covariance)
    samples, filters, binding_errors = Counter(), Counter(), Counter()
    impact_onset = defaultdict(Covariance)
    impacts = set()
    dry_gain_samples = Counter()
    origins = defaultdict(set)
    family_emitters = defaultdict(set)
    active = {}
    previous_pose = {}
    in_game = True
    errors = lifecycle_errors = truncated = 0
    with path.open('rb') as stream:
        magic = stream.read(8)
        if magic not in (b'G4NULL01', b'G4TRACE1'):
            raise ValueError('invalid G4 capture header')
        while header := stream.read(HEADER.size):
            if len(header) != HEADER.size:
                truncated = 1
                break
            row = HEADER.unpack(header)
            frame, kind, handle, generation, emitter, _, player, slot, family, _, _, count, size, origin = row[:14]
            if size > 3072:
                raise ValueError('invalid trace extent')
            if kind != PCM and size and len(stream.read(size)) != size:
                truncated = 1
                break
            key = slot, handle, generation
            if family:
                voice_family[key] = family
            if kind == OPEN:
                lifecycle_errors += slot in active
                active[slot] = key
            elif kind == CLOSE:
                lifecycle_errors += active.pop(slot, None) != key
                previous_pose.pop(key, None)
            elif kind == MIX_START:
                in_game = player == 6
            elif kind == BIND_ERROR:
                binding_errors[family, origin] += 1
            elif kind == ERROR:
                errors += 1
            elif kind in (DRY, RAMP) and in_game and count:
                lifecycle_errors += bool(generation and active.get(slot) != key)
                frames[key][bool(emitter)] += count
            elif kind == SPATIAL:
                origins[emitter].add(origin)
                family_emitters[family].add(emitter)
                delta = [a - b for a, b in zip(row[19:22], row[22:25])]
                distance = math.hypot(*delta)
                if not math.isfinite(distance) or distance <= 0:
                    continue
                source_velocity = row[25:28] if row[14] & 2 else None
                if family == IMPACT:
                    source_velocity = (0, 0, 0)
                if family == SCRAPE:
                    position = row[19:22]
                    prior = previous_pose.get(key)
                    previous_pose[key] = frame, position
                    source_velocity = None
                    if prior and 0 < frame - prior[0] <= row[16] // 10:
                        elapsed = (frame - prior[0]) / row[16]
                        source_velocity = [(a - b) / elapsed for a, b in zip(position, prior[1])]
                radial = math.nan
                if source_velocity is not None:
                    relative = [a - b for a, b in zip(source_velocity, row[28:31])]
                    radial = sum(a * b for a, b in zip(delta, relative)) / distance
                gain, ratio, cutoff = row[31:34]
                # Muted voices are still rendered, but have no finite dB observation.
                gain_db = 20 * math.log10(gain) if gain > 0 else math.nan
                pitch = 1200 * math.log2(ratio) if ratio > 0 else math.nan
                samples[family] += 1
                dry_gain_samples[family] += math.isfinite(gain_db)
                filters[family, 'low'] += bool(row[15])
                filters[family, 'high'] += bool(row[17])
                first_impact = family == IMPACT and key not in impacts
                if first_impact:
                    impacts.add(key)
                for axis, x in enumerate((distance, radial)):
                    for metric, y in enumerate((gain_db, pitch, cutoff)):
                        if math.isfinite(x) and math.isfinite(y):
                            fit_by_voice[family, key, axis, metric].add(x, y)
                            if first_impact:
                                impact_onset[axis, metric].add(x, y)
    totals = defaultdict(Counter)
    for key, counts in frames.items():
        total = totals[voice_family.get(key, 0)]
        total['bound_frames'] += counts[True]
        total['unbound_frames'] += counts[False]
        total['bound'] += bool(counts[True])
        total['unbound'] += bool(counts[False])
    print('| Sound class | Rendered frames | Bound frames | Bound voices | Unbound voices | ID collisions |')
    print('|---|---:|---:|---:|---:|---:|')
    for family, name in families.items():
        counts = totals[family]
        collisions = sum(len(origins[emitter]) > 1 for emitter in family_emitters[family])
        print(f"| {name} | {counts['bound_frames'] + counts['unbound_frames']:,} | "
              f"{counts['bound_frames']:,} | {counts['bound']:,} | {counts['unbound']:,} | {collisions:,} |")
    print()
    print('| Sound class | Samples | LP / HP active | Distance gain | Distance pitch | Distance LP | '
          'Radial gain | Radial pitch | Radial LP |')
    print('|---|---:|---:|---:|---:|---:|---:|---:|---:|')
    grouped = defaultdict(list)
    for (family, _, axis, metric), cov in fit_by_voice.items():
        grouped[family, axis, metric].append(cov)
    for family, name in FAMILIES.items():
        values = [fit(grouped[family, axis, metric]) for axis in range(2) for metric in range(3)]
        print(f"| {name} | {samples[family]:,} | {filters[family, 'low']:,} / {filters[family, 'high']:,} | "
              + ' | '.join(values) + ' |')
    print()
    print(f'Impact onset ({len(impacts)} voice lifetimes), pitch vs distance '
          f'{fit([impact_onset[0, 1]])}, pitch vs radial velocity {fit([impact_onset[1, 1]])}')
    for family, count in samples.items():
        if count and not dry_gain_samples[family]:
            print(f'{FAMILIES[family]} had zero dry gain in all {count:,} observations')
    print(f'lifecycle_errors={lifecycle_errors} mixer_errors={errors} active_at_cutoff={len(active)} '
          f'truncated_tail={truncated}')
    for (family, site), count in sorted(binding_errors.items()):
        print(f"binding_error {families.get(family, family)} site=0x{site:08x} count={count}")
    status = path.with_name('g4_status.txt')
    if status.is_file():
        print(status.read_text().strip())


def pcm_hash(path):
    digest = hashlib.sha256()
    size = 0
    with path.open('rb') as stream:
        while block := stream.read(1 << 20):
            digest.update(block)
            size += len(block)
    if not size or size % 12:
        raise ValueError(f'{path} is empty or has incomplete 5.1 frames')
    return size, digest.hexdigest()


def collision_faces(article, to_game):
    """Decode WCollisionArticle strips and flag-2 barriers (00787710/007732B0)."""
    strips, barrier_offset, barriers, _ = struct.unpack_from('<4H', article)
    for strip in range(strips):
        origin = 16 + 16 * strip
        x, y, z, _, offset = struct.unpack_from('<3f2H', article, origin)
        start = 16 + offset
        count = struct.unpack_from('<H', article, start + 6)[0]
        if count < 3 or start < 16 + 16 * strips or start + count * 8 > len(article):
            raise ValueError('invalid collision strip extent')
        vertices = [to_game((x + u / 128, y + v / 128, z + w / 128))
                    for u, v, w, _ in struct.iter_unpack('<3hH', article[start:start + count * 8])]
        for i in range(count - 2):
            a, b, c = vertices[i:i + 3]
            yield (1, *(b + a + c if i % 2 else a + b + c))
    start = 16 + barrier_offset
    if barriers and (start < 16 + 16 * strips or start + barriers * 32 > len(article)):
        raise ValueError('invalid collision barrier extent')
    for i in range(barriers):
        ax, ay, az, _, bx, by, bz, _ = struct.unpack_from('<3fI3fI', article, start + i * 32)
        bottom, top = sorted((ay, by))
        a, b = to_game((ax, bottom, az)), to_game((bx, bottom, bz))
        c, d = to_game((ax, top, az)), to_game((bx, top, bz))
        yield (2, *(a + b + c))
        yield (2, *(b + d + c))


def collision_transform(pack, instance):
    # WCollisionInstance::MakeMatrix (007632B0) is world-to-local. Its
    # orthogonal inverse dots local-minus-translation with each stored row.
    x = struct.unpack_from('<3f', pack, instance)
    z = struct.unpack_from('<3f', pack, instance + 0x20)
    y = (0.0, 1.0, 0.0)
    if pack[instance + 0x12] & 3:
        y = (z[1] * x[2] - z[2] * x[1], z[2] * x[0] - z[0] * x[2], z[0] * x[1] - z[1] * x[0])
    t = struct.unpack_from('<3f', pack, instance + 0x30)

    def to_game(vertex):
        u, v, w = (a - b for a, b in zip(vertex, t))
        px, py, pz = (u * row[0] + v * row[1] + w * row[2] for row in (x, y, z))
        # Retail SFXCTL_Tunnel performs the inverse mapping for its ray.
        return pz, -px, py

    return to_game


def collision_mesh(tracks, destination):
    """Export CDat-referenced L2RA world collision for the offline replay."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools_snapshot/worldmerge'))
    from formats import chunks, require, u32
    from merge import load_index, read_section
    from region import collision_body, collision_cells, collision_tags, one
    import zones

    index, stream, _ = load_index(tracks, 'L2RA')
    world = collision_body(one(index.parts, 0x3b800))
    cells = collision_cells(world, collision_tags(world, 0x43446174)[0x4347636e])
    referenced = defaultdict(set)
    for cell in cells:
        for instance, pack in struct.iter_unpack('<2H', cell[20:20 + 4 * cell[8]]):
            referenced[pack].add(instance)

    record = struct.Struct('<I9f')
    seen = set()
    counts = Counter()
    # The retail tunnel controller gives type 3 first priority and reads the
    # cap at +0x14. Type 4 includes the short covers along the race route.
    areas = [zone for zone in zones.read(zones.select(index)).zones if zone.kind in (3, 4)]
    with destination.open('wb') as output:
        output.write(b'G4MESH01' + struct.pack('<I', len(areas)))
        for zone in areas:
            cap = struct.unpack_from('<f', zone.header, 0x14)[0]
            output.write(struct.pack('<IfI', zone.kind, cap, len(zone.vertices)) + zone.vertices_raw)
        for section in index.sections:
            for chunk in chunks(read_section(stream, section)):
                if chunk.kind != 0x3b801:
                    continue
                pack = collision_body(chunk)
                key = u32(pack, 4)
                if key not in referenced:
                    continue
                require(key not in seen and u32(pack) == len(pack) - 16, 'invalid collision pack')
                seen.add(key)
                pack = pack[16:]
                tags = collision_tags(pack, 0x41727469)
                _, flags, instances, start = tags[0x63690000]
                require(flags >> 8 == instances * 64, 'invalid collision instance extent')
                for index_in_pack in sorted(referenced[key]):
                    require(index_in_pack < instances, 'collision instance outside pack')
                    instance = start + 64 * index_in_pack
                    group, article_id = struct.unpack_from('<2H', pack, instance + 0x18)
                    if group:
                        continue  # Conditional scenery has no state in G4NULL01.
                    tag = 0x63610000 | article_id
                    if tag not in tags:
                        continue
                    _, flags, _, start_article = tags[tag]
                    article = pack[start_article:start_article + (flags >> 8)]
                    for kind, *vertices in collision_faces(article, collision_transform(pack, instance)):
                        require(all(map(math.isfinite, vertices)), 'non-finite world collision vertex')
                        output.write(record.pack(kind, *vertices))
                        counts[kind] += 1
        require(seen == referenced.keys() and counts[1] and counts[2], 'incomplete collision mesh')
    print(f'collision packs={len(seen)} strip_triangles={counts[1]} barrier_triangles={counts[2]} zones={len(areas)}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('paths', nargs='+', type=Path)
    parser.add_argument('--replay-input', type=Path)
    parser.add_argument('--coverage', action='store_true', help='report per-class bindings and EA spatial controls')
    parser.add_argument('--collision-mesh', type=Path, metavar='OUTPUT',
                        help='export collision geometry from one MW TRACKS directory')
    args = parser.parse_args()
    paths = args.paths
    if args.collision_mesh:
        if len(paths) != 1 or args.coverage or args.replay_input:
            parser.error('--collision-mesh needs one MW TRACKS directory')
        collision_mesh(paths[0], args.collision_mesh)
        return 0
    if args.coverage:
        if len(paths) != 1 or args.replay_input:
            parser.error('--coverage needs one voice trace')
        coverage(paths[0])
        return 0
    if args.replay_input:
        if len(paths) != 1:
            parser.error('--replay-input needs one voice trace')
        render_input(paths[0], args.replay_input)
        return 0
    if len(paths) == 1:
        summarize(paths[0])
        return 0
    if len(paths) != 2:
        parser.error('pass one voice trace or two PCM captures')
    results = []
    for path in paths:
        size, digest = pcm_hash(path)
        print(f'{path}: {size // 12} frames SHA-256 {digest}')
        results.append((size, digest))
    same = results[0] == results[1]
    print('identity PASS' if same else 'identity FAIL')
    return 0 if same else 1


if __name__ == '__main__':
    sys.exit(main())

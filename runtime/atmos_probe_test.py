#!/usr/bin/env python3
"""Compare 1,875 dry-run bursts per clip with the source frame count and SHA-256.

One flipped JOC payload bit leaves 1,875 frames but must fail the SHA-256 check.
"""
from hashlib import sha256
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
BURST_BYTES = 24576
BURSTS = 1875  # The first 60 seconds at one burst per 32 ms.
CLIP = 'ChID_voices_1280x720p_25fps_h264_6ch_'


def boxes(data):
    pos = 0
    while pos < len(data):
        size, name = struct.unpack_from('>I4s', data, pos)
        if size < 8 or pos + size > len(data):
            raise ValueError(f'invalid MP4 box {name!r}')
        yield name, data[pos + 8:pos + size]
        pos += size


def source_samples(path):
    """Extract the reference payloads from the unfragmented Dolby fixtures."""
    data = memoryview(path.read_bytes())
    movie = dict(boxes(data))[b'moov']
    for name, track in boxes(movie):
        if name != b'trak':
            continue
        media = dict(boxes(track))[b'mdia']
        info = dict(boxes(dict(boxes(media))[b'minf']))
        table = dict(boxes(info[b'stbl']))
        if table[b'stsd'][12:16] == b'ec-3':
            break
    else:
        raise ValueError('missing MP4 E-AC-3 sample table')

    size, count = struct.unpack_from('>II', table[b'stsz'], 4)
    sizes = [size] * count if size else struct.unpack_from(f'>{count}I', table[b'stsz'], 12)
    chunks = [pos for (pos,) in struct.iter_unpack('>I', table[b'stco'][8:])]
    runs = list(struct.iter_unpack('>III', table[b'stsc'][8:])) + [(len(chunks) + 1, 0, 0)]
    samples = []
    for (first, per_chunk, _), (stop, _, _) in zip(runs, runs[1:]):
        for offset in chunks[first - 1:stop - 1]:
            for _ in range(per_chunk):
                size = sizes[len(samples)]
                samples.append(data[offset:offset + size])
                offset += size
                if len(samples) == BURSTS:
                    return b''.join(samples)
    raise ValueError('fixture is shorter than 60 seconds')


def signature(payload):
    frames = 0
    pos = 0
    while pos < len(payload):
        if payload[pos:pos + 2] != b'\x0b\x77':
            raise ValueError(f'invalid E-AC-3 sync at byte {pos}')
        pos += 2 * ((int.from_bytes(payload[pos + 2:pos + 4], 'big') & 0x7ff) + 1)
        frames += 1
    if pos != len(payload):
        raise ValueError('truncated E-AC-3 frame')
    return frames, sha256(payload).hexdigest()


def verify(carrier, expected):
    if len(carrier) != BURST_BYTES * BURSTS:
        raise ValueError(f'unexpected carrier length {len(carrier)}')
    payload = bytearray()
    for pos in range(0, len(carrier), BURST_BYTES):
        pa, pb, pc, size = struct.unpack_from('<4H', carrier, pos)
        if (pa, pb, pc) != (0xf872, 0x4e1f, 0x0015) or not (6 <= size <= BURST_BYTES - 8) or size % 2:
            raise ValueError(f'invalid IEC 61937 header at byte {pos}')
        words = carrier[pos + 8:pos + 8 + size]
        raw = bytearray(size)
        raw[::2], raw[1::2] = words[1::2], words[::2]
        payload.extend(raw)
        if any(carrier[pos + 8 + size:pos + BURST_BYTES]):
            raise ValueError(f'invalid IEC 61937 padding at byte {pos}')

    actual = signature(payload)
    if actual != expected:
        raise ValueError(f'payload mismatch: got {actual}, expected {expected}')
    return actual


def main():
    clips = ROOT.parent / 'inputs' / 'atmos_probe'
    fixtures = {mode: clips / (CLIP + suffix) for mode, suffix in (
        ('Atmos JOC', '640kbps_ddp_joc.mp4'),
        ('Dolby Digital Plus', '256kbps_ddp.mp4'),
    )}
    if not all(path.is_file() for path in fixtures.values()):
        print('SKIP: Dolby Atmos probe MP4 fixtures are absent')
        return 3

    with tempfile.TemporaryDirectory(prefix='atmos_probe_') as tmp:
        tool = Path(tmp) / 'atmos_probe'
        walkthrough = ROOT / 'runtime/atmos_probe.sh'
        if walkthrough.is_file():
            subprocess.run(['sh', '-n', walkthrough], check=True)
        # The stand-alone build compiles media/atmos_probe.mm and media/media.cpp with media/media.h.
        subprocess.run(['sh', str(ROOT / 'media/build_atmos_probe.sh'), tool], check=True)
        for mode, path in fixtures.items():
            result = Path(tmp) / (path.stem + '.iec')
            subprocess.run([tool, '--dry-run', path, result], check=True)
            carrier = result.read_bytes()
            expected = signature(source_samples(path))
            frames, digest = verify(carrier, expected)
            print(f'{mode}: {BURSTS} bursts, {frames} E-AC-3 frames, SHA-256 {digest}')
            if mode == 'Atmos JOC':
                broken = bytearray(carrier)
                broken[8 + 100] ^= 1
                try:
                    verify(broken, expected)
                except ValueError as error:
                    if not str(error).startswith('payload mismatch:'):
                        raise
                    print(f'Broken control rejected: {error}')
                else:
                    raise AssertionError('the corrupted JOC carrier passed')
    return 0


if __name__ == '__main__':
    sys.exit(main())

"""Read retail solids through local_prelight.h. Old raw reads change 0/67
outdoor vertices. Coast solid 416114064 changed 0/85 before and 85/85
after. Check all 173 coast vertices and the 292 untouched neighbours.
Highlands road insert at the compensated adjacent median: 0/204 before, 204/204 after.
Fenced bend including the split seam: 0/21 changed before, 21/21 after.
"""
from math import dist
from statistics import median
import os
from pathlib import Path
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
STREAM = Path(os.environ.get('NFS_GAME', ROOT.parent / 'Need For Speed Most Wanted Black Edition')) / 'TRACKS/STREAML2RA.BUN'
HARNESS = r'''
#include "local_prelight.h"
#include <fcntl.h>
#include <errno.h>
#define HANDLE_BASE 0x1000u
static int fd;
static int handle_fd(uint32_t h) { return fd; }
static struct { unsigned access; int snapshot, prelight; off_t position; } file_info[1];
/* file_read */
int main(int argc, char **argv) {
    fd = open(argv[1], O_RDONLY);
    int start = atoi(argv[2]), length = atoi(argv[3]), cut = atoi(argv[4]);
    unsigned char data[32768];
    if (fd < 0 || length > sizeof data || lseek(fd,start,SEEK_SET) != start) return 1;
    file_info[0].position = start;
    file_info[0].snapshot = file_info[0].prelight = local_prelight_stream("TRACKS\\STREAML2RA.BUN");
    if (file_read(HANDLE_BASE,data,cut) != cut) return 1;
    if (cut < length && file_read(HANDLE_BASE,data+cut,length-cut) != length-cut) return 1;
    return fwrite(data,1,length,stdout) == length ? 0 : 1;
}
'''


def check():
    if not STREAM.is_file():
        print('SKIP: retail Rockport stream absent')
        return 3
    boot = (ROOT / 'runtime/boot.c').read_text()
    start_read = boot.index('static ssize_t file_read(')
    reader = boot[start_read:boot.index('\n}', start_read)+2]
    source = HARNESS.replace('/* file_read */', reader)
    with tempfile.TemporaryDirectory() as tmp, STREAM.open('rb') as stream:
        exe = Path(tmp) / 'read'
        for game in (1, 2):
            subprocess.run(['clang', '-I', str(ROOT / 'runtime'), f'-DNFS_GAME={game}',
                            '-x', 'c', '-', '-o', exe], input=source.encode(), check=True)
            def read(mode='on', cut=None, path=STREAM):
                if cut is None:
                    cut = len(raw)
                env = dict(os.environ)
                env.pop('NFS_LOCAL_PRELIGHT', None)
                if mode:
                    env['NFS_LOCAL_PRELIGHT'] = mode
                return subprocess.run([exe, path, str(start), str(len(raw)), str(cut)],
                                      env=env, capture_output=True, check=True)

            total = 0
            for start, base, stride, count, target in (
                    (160614840, 1224, 36, 160, 36),
                    (335019144, 1016, 60, 144, 28),
                    (304011696, 2568, 36, 147, 32)):
                stream.seek(start)
                kind, length = struct.unpack('<II', stream.read(8))
                assert kind == 0x80134010 and length < 16384
                stream.seek(start)
                raw = stream.read(length + 8)
                expected = bytearray(raw)
                selected = []
                for v in range(count):
                    pos = base + v*stride
                    x, y, z, nx, ny, nz = struct.unpack_from('<6f', raw, pos)
                    if count == 160:
                        take = ny > .8
                    elif count == 144:
                        take = 4580 < x < 4602 and 521 < y < 549 and max(raw[pos+24:pos+27]) <= 1 and v >= 93
                    else:
                        # Two lower quads and their dark end at the speed sign.
                        # The bevel repeats positions with different indices.
                        take = v in (52, 53, 54, 55, 83, 84, 85, 86, 91, 94)
                    if take:
                        selected.append(pos+24)
                        expected[pos+24:pos+27] = bytes([target])*3

                result = read(None)
                if game == 2:
                    assert result.stdout == raw and result.stderr.count(b'other game') == 1
                    continue
                assert read('off').stdout == read('0').stdout == raw != expected
                assert result.stdout == expected, (count, selected)
                assert read(cut=selected[0]+1).stdout == expected
                changed = Path(tmp) / 'changed'
                with changed.open('wb') as out:
                    out.seek(start)
                    out.write(raw[:-1] + bytes([raw[-1] ^ 1]))
                rejected = read(cut=selected[0]+1, path=changed)
                assert rejected.stdout == raw[:-1] + bytes([raw[-1] ^ 1])
                assert rejected.stderr.count(b'unknown solid') == 1
                total += len(selected)
                print(f'{len(selected)}/{count} vertices, {sum(a!=b for a,b in zip(raw,expected))} bytes')
            if game == 1:
                assert total == 67

            # Inspect both reflective buffers, including the duplicated
            # painted bevel. Derive the replacement from the adjacent surface.
            start = 484658324
            stream.seek(start)
            raw = stream.read(31520)
            expected = bytearray(raw)
            dark, lit = [], []
            for base, count in ((2668, 41), (5228, 133), (13420, 296)):
                for v in range(count):
                    pos = base + v*60
                    xyz = struct.unpack_from('<3f', raw, pos)
                    rgb = raw[pos+24:pos+27]
                    if max(rgb) <= 16:
                        dark.append((xyz, pos+24))
                    elif min(rgb) >= 40:
                        lit.append((xyz, rgb[0]))
            samples = []
            for xyz in set(point for point, _ in dark):
                distance, light = min((dist(xyz, q), light) for q, light in lit)
                assert distance < .35
                samples.append(light)
            # Fixed 4K dawn calibration with equal vertex light on both materials.
            assert len(dark) == 204 and median(samples) == 84
            target = round(median(samples) * 46.49 / 68.67)
            for _, pos in dark:
                expected[pos:pos+3] = bytes([target])*3
            actual = read(None).stdout
            if game == 1:
                corrected = sum(actual[p:p+3] == expected[p:p+3] for _, p in dark)
                print(f'road insert {corrected}/{len(dark)} at {target}')
                assert actual == expected, corrected
                for cut in (dark[0][1]+1, dark[-1][1]+2):
                    assert read(cut=cut).stdout == expected
                assert read('off').stdout == raw
                changed = Path(tmp) / 'changed-road'
                with changed.open('wb') as out:
                    out.seek(start)
                    out.write(raw[:-1] + bytes([raw[-1] ^ 1]))
                rejected = read(path=changed)
                assert rejected.stdout == raw[:-1] + bytes([raw[-1] ^ 1])
                assert rejected.stderr.count(b'unknown solid') == 1
            else:
                assert actual == raw

            # Adjacent R13 solids, including the other half of the first panel.
            # Select by height and bake, independent of the table's index ranges.
            wall = 0
            start = 416213168
            stream.seek(start)
            raw = stream.read(4568 + 8660)
            expected = bytearray(raw)
            for base, count in ((2324, 60), (4568 + 1144, 208)):
                for v in range(count):
                    pos = base + v*36
                    x, y, z = struct.unpack_from('<3f', raw, pos)
                    rgb = pos + 24
                    if z < 21 or max(raw[rgb:rgb+3]) > 7:
                        continue
                    u = min(1, max(0, (y-577)/37))
                    target = round(36 + 10*u*u*(3-2*u))
                    expected[rgb:rgb+3] = bytes([target])*3
                    wall += 1
            assert wall == 21, wall
            result = read(None).stdout
            changed_bytes = sum(a != b for a,b in zip(raw, result))
            print(f'fenced bend {changed_bytes}/63 RGB bytes changed')
            assert result == (expected if game == 1 else raw)
            assert read('off').stdout == raw
            assert read(cut=2324+25).stdout == result
            assert read(cut=4568+1144+13*36+25).stdout == result

            # World-space wall, vault and arch trim in the two coast solids.
            # Check every byte including the unlit upward-facing kerb.
            coast = 0
            for start, draws in ((416114064, [(1648, 36, 249)]),
                                 (434590056, [(1560, 60, 33), (3608, 36, 183)])):
                stream.seek(start)
                kind, length = struct.unpack('<II', stream.read(8))
                assert kind == 0x80134010 and length < 16384
                stream.seek(start)
                raw = stream.read(length + 8)
                expected = bytearray(raw)
                selected = []
                for base, stride, count in draws:
                    for v in range(count):
                        pos = base + stride*v
                        x,y,z,nx,ny,nz = struct.unpack_from('<6f', raw, pos)
                        if max(raw[pos+24:pos+27]) > 12 or nz > .5:
                            continue
                        if stride == 36 and not (abs(ny) > .8 or nz < -.5 or
                                                 (nx < -.9 and z < -5 and y < 640)):
                            continue
                        distance = .972*(3429-x) + .235*(630-y)
                        if distance < 40:
                            u = max(0, distance/40)
                            peak = 100 if z < -4 else 82
                            target = round(peak + (26-peak)*u*u*(3-2*u))
                        else:
                            u = min(1, (distance-40)/20)
                            target = round(26 + 6*u*u*(3-2*u))
                        selected.append(pos+24)
                        expected[pos+24:pos+27] = bytes([target])*3
                result = read(None)
                if game == 2:
                    assert result.stdout == raw
                    continue
                print(f'coast {start} {len(selected)} selected, '
                      f'{sum(a != b for a,b in zip(raw,result.stdout))} changed bytes')
                assert result.stdout == expected, [i for i,(a,b) in enumerate(zip(result.stdout, expected)) if a != b][:12]
                assert read(cut=selected[-1]+1).stdout == expected
                assert read('off').stdout == raw
                coast += len(selected)
            if game == 1:
                assert coast == 173
                print('coast total', coast)
    return 0


if __name__ == '__main__':
    raise SystemExit(check())

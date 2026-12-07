#!/usr/bin/env python3
"""Build the offline SADIE II D2 subset from the pinned SOFA (see docs/sadie-d2.md)."""
import argparse
import hashlib
from pathlib import Path
import shutil
import struct
import tempfile
import zlib

import numpy as np

SOURCE = 'D2_48K_24bit_256tap_FIR_SOFA.sofa'
SHA256 = 'bb4f3d4126e686f438c4dcd8c11541e62393c0d90db1da6f17d1dd13d01c8ef7'
RATE = 48000
TAPS = 224
COMMON = 32
ALIGN = 48
HERE = Path(__file__).resolve().parent
LICENSE = HERE.parent / 'media/licenses/SADIE-II-Apache-2.0.txt'
NOTICE = HERE / 'docs/sadie-d2.md'


def read_sofa(path):
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != SHA256:
        raise ValueError(f'expected pinned SADIE II 2-1 D2 SOFA SHA-256 {SHA256}')

    def dataset(index, shape, block):
        # Offsets of this exact SOFA's HDF5 v1 chunk B-trees. These datasets
        # each have a single leaf and use byte-shuffle followed by DEFLATE.
        if data[index:index + 6] != b'TREE\x01\x00':
            raise ValueError('unexpected D2 chunk index')
        count, = struct.unpack_from('<H', data, index + 6)
        entry = struct.Struct('<II' + 'Q' * (len(shape) + 2))
        result = np.empty(shape, dtype=np.float64)
        for i in range(count):
            size, mask, *origin, byte_coord, address = entry.unpack_from(data, index + 24 + i * entry.size)
            if mask or byte_coord:
                raise ValueError('unexpected D2 chunk layout')
            packed = zlib.decompress(data[address:address + size])
            samples = np.frombuffer(packed, np.uint8).reshape(8, -1).T.copy().view('<f8')
            result[tuple(slice(start, start + length) for start, length in zip(origin, block))] = samples.reshape(block)
        return result

    positions = dataset(0x5fb3, (8802, 3), (8802, 3))  # SourcePosition
    responses = dataset(0x8a9b, (8802, 2, 256), (4401, 1, 128))  # Data.IR
    rate = dataset(0x15871b6, (1,), (1,))  # Data.SamplingRate
    delay = dataset(0x15879e6, (1, 2), (1, 2))  # Data.Delay
    receivers = dataset(0x5373, (2, 3, 1), (2, 3, 1))  # ReceiverPosition
    if (rate[0] != RATE or np.any(delay) or not np.allclose(positions[:, 2], 1.2) or
            not receivers[0, 1, 0] > receivers[1, 1, 0]):
        raise ValueError('unexpected D2 sample rate, delay, radius or receiver order')
    return positions, responses


def arrivals(responses):
    # Find the peak of the low-passed magnitude, with parabolic refinement.
    # The broad peak makes the alignment insensitive to swaps between nearby
    # full-band lobes. This low-pass is only used to estimate arrival times.
    freq = np.fft.rfftfreq(responses.shape[-1], 1 / RATE)
    attack = np.fft.irfft(np.fft.rfft(responses) * np.exp(-.5 * (freq / 4500) ** 4))
    magnitude = np.abs(attack)
    peak = np.argmax(magnitude, axis=-1)[..., None]
    left, center, right = [np.take_along_axis(magnitude, peak + offset, axis=-1)[..., 0]
                           for offset in (-1, 0, 1)]
    return peak[..., 0] + .5 * (right - left) / (2 * center - left - right)


def subset(positions, responses):
    horizontal = range(0, 360, 5)
    elevations = range(-75, 76, 15)
    bearings = [(0, -90), *((a, e) for e in elevations for a in horizontal), (0, 90)]
    source_indices = []
    for azimuth, elevation in bearings:
        # SOFA positive azimuth points left. The replay's positive azimuth
        # and the generated Cartesian y axis point right.
        source_azimuth = -azimuth % 360
        rows = np.flatnonzero((positions[:, 0] == source_azimuth) & (positions[:, 1] == elevation))
        if len(rows) != 1:
            raise ValueError(f'expected one measurement at SOFA {source_azimuth}, {elevation}')
        source_indices.append(rows[0])
    angle, level = np.deg2rad(np.array(bearings, dtype=np.float64).T)
    vectors = np.column_stack((np.cos(level) * np.cos(angle), np.cos(level) * np.sin(angle), np.sin(level)))
    vectors[0], vectors[-1] = (0, 0, -1), (0, 0, 1)

    ring = len(horizontal)
    faces = []
    for az in range(ring):
        neighbor = (az + 1) % ring
        faces.append((0, 1 + az, 1 + neighbor))
        for band in range(len(elevations) - 1):
            low = 1 + band * ring
            high = low + ring
            faces.extend(((low + az, low + neighbor, high + neighbor),
                          (low + az, high + neighbor, high + az)))
        top = len(bearings) - ring - 1
        faces.append((len(bearings) - 1, top + neighbor, top + az))

    hrir = responses[source_indices]
    arrival = arrivals(hrir)
    delay = arrival - ALIGN - COMMON
    if delay.min() < 8 or delay.max() >= 112:
        raise ValueError('D2 delays exceed the replay delay line')
    # Remove the per-ear delay in the full-band FIR. Zero padding places the
    # FFT wrap well outside the retained interval. Use float64 for processing.
    freq = np.fft.rfftfreq(512)
    phase = np.exp(2j * np.pi * (arrival - ALIGN)[..., None] * freq)
    aligned = np.fft.irfft(np.fft.rfft(hrir, n=512) * phase)[..., :TAPS]
    return vectors, np.asarray(faces), delay, aligned


def generate(source, directory):
    vectors, faces, delay, aligned = subset(*read_sofa(source))
    directory.mkdir(parents=True, exist_ok=True)
    output = directory / 'sadie-d2-48k.hrir'
    packed = np.column_stack((vectors, delay, aligned.reshape(len(vectors), -1))).astype('<f4')
    with tempfile.TemporaryDirectory(dir=directory) as scratch:
        staging = Path(scratch)
        shutil.copyfile(LICENSE, staging / 'LICENSE-Apache-2.0.txt')
        shutil.copyfile(NOTICE, staging / 'NOTICE.md')
        (staging / output.name).write_bytes(
            struct.pack('<8sIIII', b'G4HRIR01', RATE, TAPS, len(vectors), len(faces)) +
            packed.tobytes() + faces.astype('<u4').tobytes())
        # Publish the complete data only once both notices are in place.
        for name in ('LICENSE-Apache-2.0.txt', 'NOTICE.md', output.name):
            (staging / name).replace(directory / name)
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('sofa', type=Path)
    parser.add_argument('output_directory', type=Path)
    args = parser.parse_args()
    output = generate(args.sofa, args.output_directory)
    print(f'{hashlib.sha256(output.read_bytes()).hexdigest()}  {output}')


if __name__ == '__main__':
    main()

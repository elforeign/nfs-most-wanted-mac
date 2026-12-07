#!/usr/bin/env python3
"""Replay MW's translated refill and pan, with the production observer.

The same native mixer and converter produce the Off and On output. An injected
one-sample change must fail byte identity. No sound device or game process runs.

The 2,048-frame all-voice fixture nulls at -inf dBFS RMS on six channels.
The one-frame delay control exceeds -70 dBFS RMS (the null limit is -90).
Pass --null with a captured diagnostic directory to replay the live mixer.
"""
import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'recomp'))
import recomp
sys.path.insert(0, str(ROOT / 'runtime'))
from g4_capture_trace import render_input


def null_report(work, committed, status, committed_frames):
    import numpy as np

    native = (work / 'native').read_bytes()
    reconstructed = (work / 'reconstructed').read_bytes()
    committed = committed.read_bytes()
    state = dict(item.split('=') for item in status.read_text().split())
    assert state['drops'] == state['io_error'] == '0', f'capture was incomplete: {state}'
    frame_bytes = 12
    # A guard cutoff can interrupt stdio between the two files. Check only
    # whole frames covered by both a PCM write record and the PCM file.
    checked = min(committed_frames, len(committed) // frame_bytes) * frame_bytes
    if state['complete'] == '1':
        assert checked == len(committed) == committed_frames * frame_bytes
    tail = memoryview(committed)[checked:]
    committed = committed[:checked]
    assert len(native) == len(reconstructed) and len(native) % frame_bytes == 0
    assert native and committed

    # DirectSound may prime its ring with silence before the first Snd refill.
    # Find an audible anchor and verify the entire overlapping window byte for byte.
    anchor_size = 512 * frame_bytes
    offset = None
    for start in range(0, len(native) - anchor_size + 1, anchor_size):
        anchor = native[start:start + anchor_size]
        if not any(anchor):
            continue
        where = committed.find(anchor)
        if where >= 0 and committed.find(anchor, where + 1) < 0 and where % frame_bytes == 0:
            offset = where - start
            break
    assert offset is not None, 'could not align native interleave with committed DirectSound PCM'
    first = max(0, -offset)
    size = min(len(native) - first, len(committed) - first - offset)
    assert size > 0 and size % frame_bytes == 0
    reference = memoryview(committed)[first + offset:first + offset + size]
    assert memoryview(native)[first:first + size] == reference, 'native interleave and DirectSound differ in the aligned window'
    assert not any(native[:first]), 'audible Snd frames before the first compared write'
    assert not any(committed[:first + offset]), 'audible DirectSound frames before the first aligned render'
    assert not any(committed[first + offset + size:]), 'audible DirectSound frames after the last aligned render'

    # The trace and PCM streams can flush different byte counts at a guard stop.
    # Compare any additional PCM bytes still backed by a complete replay chunk.
    tail_start = checked - offset
    tail_checked = min(len(tail), max(0, len(reconstructed) - tail_start))
    if tail_checked:
        assert tail[:tail_checked] == memoryview(reconstructed)[tail_start:tail_start + tail_checked], \
            'DirectSound tail differs from replay past the last write marker'

    ref = np.frombuffer(reference, dtype='<i2').reshape(-1, 6).astype(np.int32)
    synth = np.frombuffer(reconstructed, dtype='<i2').reshape(-1, 6).astype(np.int32)
    begin = first // frame_bytes
    match = synth[begin:begin + len(ref)]
    previous = np.zeros((1, 6), dtype=np.int32) if begin == 0 else synth[begin - 1:begin]

    def stats(residual):
        peak = np.max(np.abs(residual), axis=0)
        rms = np.sqrt(np.mean(np.square(residual, dtype=np.float64), axis=0))
        with np.errstate(divide='ignore'):
            return 20 * np.log10(peak / 32768.0), 20 * np.log10(rms / 32768.0)

    peak, rms = stats(match - ref)
    control_peak, control_rms = stats(np.concatenate((previous, match[:-1])) - ref)
    print(f'{len(ref)} compared frames; DirectSound offset {offset // frame_bytes:+d}; '
          f'{len(native) // frame_bytes} rendered, {len(committed) // frame_bytes} committed; '
          f'{tail_checked}/{len(tail)} extra PCM bytes matched past the last write marker; writer {state}')
    print('| Channel | Peak dBFS | RMS dBFS | One-frame delay peak dBFS | One-frame delay RMS dBFS |')
    print('|---|---:|---:|---:|---:|')
    for channel, *values in zip(('FL', 'FR', 'C', 'LFE', 'BL', 'BR'), peak, rms, control_peak, control_rms):
        print(f'| {channel} | ' + ' | '.join(f'{v:.2f}' for v in values) + ' |')
    print(f'changed samples: {np.count_nonzero(match - ref)} of {ref.size}')
    assert max(control_rms) > -70, 'one-frame control did not produce a large residual'
    assert max(rms) <= -90, 'original mix exceeds the residual limit'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--trace', type=Path, help='use overlapping live voice samples in the fixed replay')
    mode.add_argument('--null', type=Path, help='compare a G4 null capture directory against reconstructed PCM')
    args = parser.parse_args()
    generated = ROOT / 'recomp/out'
    if not (generated / 'g4_capture.inc').exists() or not Path(recomp.EXE).is_file():
        print('G4 fixture needs the MW executable and translated mixer')
        return 3
    with tempfile.TemporaryDirectory(prefix='g4-capture-') as temp:
        work = Path(temp)
        clip = []
        if args.trace:
            clip = [str(work / 'live')]
            render_input(args.trace, work / 'live')
        pe = recomp.PE()
        image = bytearray(0x1000000)
        for _, _, va, size, raw in pe.sections:
            address = pe.base + va
            image[address:address + size] = pe.data[raw:raw + size]
        (work / 'image').write_bytes(image)
        translated = (generated / 'speed_55.c').read_text()
        addresses = ('0082049E_orig', '00822990', '00823104', '00823151', '008233BC',
                     '00822050', '008251F0', '008226B4', '0082279F',
                     '00825957_orig', '00825C0B')
        bodies = [re.search(r'void f_' + address + r'\(Cpu \*restrict c\) \{.*?\n}', translated, re.S)[0]
                  for address in addresses]
        (work / 'g4_test_guest.inc').write_text('\n'.join(bodies))
        subprocess.run(['clang', '-O2', '-ffunction-sections', '-Wl,-dead_strip', '-Wno-parentheses-equality',
                        '-I', str(work), '-I', str(ROOT / 'recomp'), '-I', str(generated),
                        str(ROOT / 'runtime/g4_capture_test.c'), '-framework', 'Accelerate', '-o', str(work / 'test')], check=True)
        def replay(directory):
            result = subprocess.check_output([str(work / 'test'), str(work / 'image'), '--null',
                                              str(directory / 'g4_voices.bin'), str(work / 'native'),
                                              str(work / 'reconstructed')], text=True)
            print(result, end='')
            counters = dict(item.split('=') for item in result.split())
            null_report(work, directory / 'g4_pcm.s16le', directory / 'g4_status.txt',
                        int(counters['committed_markers']))

        if args.null:
            replay(args.null)
            return 0
        outputs = []
        for mode, name in enumerate(('Off', 'On', 'Mutant')):
            pcm = work / name
            subprocess.run([str(work / 'test'), str(work / 'image'), str(pcm), str(mode), *clip], check=True)
            data = pcm.read_bytes()
            print(f'{name}: {len(data)} bytes SHA-256 {hashlib.sha256(data).hexdigest()}')
            outputs.append(data)
        baseline, observed, mutant = outputs
        assert any(baseline), 'silent fixture'
        assert baseline == observed, 'observer changed game PCM'
        samples = zip(memoryview(baseline).cast('h'), memoryview(mutant).cast('h'))
        changed = [(i, a, b) for i, (a, b) in enumerate(samples) if a != b]
        assert len(baseline) == len(mutant) and len(changed) == 1
        index, before, after = changed[0]
        print(f'identity PASS; expected broken control differed at frame {index // 6}, '
              f'channel {index % 6}: {before} -> {after}')
        raw = work / 'null-off'
        subprocess.run([str(work / 'test'), str(work / 'image'), str(raw), '4', *clip], check=True)
        subprocess.run([str(work / 'test'), str(work / 'image'), str(work), '3', *clip], check=True)
        assert raw.read_bytes() == (work / 'g4_pcm.s16le').read_bytes(), 'all-voice observer changed game PCM'
        print('all-voice Off/On PCM identity PASS (dry, ramps, wet and stop tail)')
        replay(work)
    return 0


if __name__ == '__main__':
    sys.exit(main())

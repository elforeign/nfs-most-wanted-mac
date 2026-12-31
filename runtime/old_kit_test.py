#!/usr/bin/env python3
"""Setup accepts developer tools from the macOS 14 kit on: no runtime source may name a class, protocol or constant that
a newer kit introduced, unless runtime/old_kit.h declares it for older kits."""
import re
import subprocess
from pathlib import Path

RT = Path(__file__).resolve().parent
FRAMEWORKS = ('AVFAudio', 'AVFoundation', 'AppKit', 'AudioToolbox', 'CoreAudio', 'CoreHaptics', 'CoreMedia', 'CoreVideo',
              'Foundation', 'GameController', 'IOKit', 'IOSurface', 'Metal', 'MetalFX', 'MetalKit', 'QuartzCore',
              'ScreenCaptureKit', 'VideoToolbox')
FALLBACK = 'old_kit.h'
NEWER = re.compile(r'macos\((\d+)[.\d]*\)|macosx\((\d+)[.\d]*\)', re.I)


def newer(s):
    return any(int(a or b) > 14 for a, b in NEWER.findall(s))


def newer_names(text):
    """Types and constants whose own availability starts after macOS 14."""
    names, above = set(), ''
    text = re.sub(r'/\*.*?\*/|//[^\n]*', '', text, flags=re.S)
    for line in text.splitlines():
        s = line.strip()
        if s.startswith(('API_', 'NS_', 'MTL', 'CA_', 'AV')) and '@' not in s and ';' not in s and ',' not in s[-1:]:
            above += s          # availability written on the lines above a declaration
        elif s:
            m = re.search(r'@(?:interface|protocol)\s+(\w+)\s*(?:[:<]|$)', s)
            if m and newer(above + s[:m.start()]):
                names.add(m[1])
            above = ''
        m = re.match(r'(\w+)\s+API_AVAILABLE\((.*)', s) or \
            (s.startswith(('extern', 'FOUNDATION_EXPORT', 'APPKIT_EXTERN', 'MTL_EXTERN', 'AV_EXTERN', 'CA_EXTERN'))
             and re.search(r'(\w+)\s+API_AVAILABLE\((.*)', s))
        if m and newer(m[2]):
            names.add(m[1])
    return {n for n in names if len(n) > 6}


def offences(names, sources):
    found = []
    for path, text in sources:
        text = re.sub(r'/\*.*?\*/|//[^\n]*', '', text, flags=re.S)
        for n in sorted(names & set(re.findall(r'\w+', text))):
            found.append((path, n))
    return found


def main():
    sdk = Path(subprocess.run(['xcrun', '--show-sdk-path'], capture_output=True, text=True, check=True).stdout.strip())
    names = set()
    for f in FRAMEWORKS:
        for h in (sdk / 'System/Library/Frameworks' / (f + '.framework') / 'Headers').glob('*.h'):
            names |= newer_names(h.read_text(errors='replace'))
    declared = set(re.findall(r'@(?:interface|protocol)\s+(\w+)(?!\w|\s*\()', (RT / FALLBACK).read_text()))
    sources = [(p.name, p.read_text(errors='replace')) for ext in ('*.m', '*.h', '*.c') for p in RT.glob(ext)
               if p.name != FALLBACK and not p.name.endswith('_test.m') or p.name == 'carpaint_nan_test.m']
    # A declared name is fine as a type; sending it a message links the class, which an older kit cannot do.
    bad = offences(names - declared, sources)
    bad += [(p, '[' + n) for p, t in sources for n in declared if re.search(r'\[\s*' + n + r'\b', t)]
    # Members are too common to match by name; this one crashed on macOS 14 (use shader_relaxed_math).
    bad += [(p, 'mathMode') for p, t in sources if re.search(r'\.\s*mathMode\b', t)]
    if 'MTLFXTemporalDenoisedScalerDescriptor' not in names and '26' in sdk.name:
        raise SystemExit('FAIL: the scan no longer finds the known newer class')
    for p, n in bad:
        print(f'FAIL {p}: {n} needs a kit newer than macOS 14')
    print(f'old kit: {len(names)} newer names known, {len(bad)} used without a fallback')
    raise SystemExit(bool(bad))


if __name__ == '__main__':
    main()

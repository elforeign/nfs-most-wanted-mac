"""Measure false shadow on the retained midnight f3045 road crop.

Held frame 3045 on race 15.1.1, with the M3 GTR at high beam. The fixed
512×384 map removes 3.26% of open road luma; the old 256×96 map removes
14.45%. The 8% limit is applied to the panel for the runtime allocation.
"""
import argparse
from pathlib import Path
import re

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'runtime/rt_shadow.m'
STILL = ROOT / 'run_shots/beam_band_f3045.jpg'
ORIGINAL = (256, 96)
PANEL = {(512, 384): 1, ORIGINAL: 0}
LIMIT = .08


def map_size(source):
    # Read the actual beam allocation, including the old literal arguments.
    allocation = re.search(
        r'texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float\s+'
        r'width:(\w+)\s+height:(\w+)\s+mipmapped:NO', source)
    assert allocation, 'missing ray beam depth descriptor'
    values = dict(re.findall(r'\b(BEAM_MAP_\w+)\s*=\s*(\d+)', source))
    return tuple(int(values.get(arg, arg)) for arg in allocation.groups())


def panel_luma(still, panel):
    x = panel * 165
    crop = still.crop((x, 18, x + 165, 60)).convert('RGB')
    return [r * .2126 + g * .7152 + b * .0722 for r, g, b in crop.getdata()]


def shadow_loss(frame, opened):
    # Restrict the comparison to headlight-lit pixels. Ignore positive changes
    # from resampling or JPEG, just as in the original held-frame measurement.
    lit = [(value, clear) for value, clear in zip(frame, opened) if clear > 40]
    assert lit, 'open control has no lit pavement'
    return sum(max(clear - value, 0) for value, clear in lit) / sum(clear for _, clear in lit)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--shadow-source', type=Path, default=SOURCE)
    args = parser.parse_args()
    if not STILL.is_file() and not (ROOT / 'tools/publish/scan.py').is_file():
        print('SKIP: held night still is available in the source checkout')
        return 3
    size = map_size(args.shadow_source.read_text())
    assert size in PANEL, f'{size[0]}×{size[1]} has no held f3045 panel'
    with Image.open(STILL) as still:
        assert still.size == (495, 60), still.size
        opened = panel_luma(still, 2)
        loss = shadow_loss(panel_luma(still, PANEL[size]), opened)
        broken = shadow_loss(panel_luma(still, PANEL[ORIGINAL]), opened)
    print(f'f3045 {size[0]}×{size[1]} shadow loss {loss:.2%}; '
          f'old 256×96 {broken:.2%}; max {LIMIT:.0%}')
    assert broken > LIMIT, 'old beam map must fail the road luma limit'
    return int(loss > LIMIT)


if __name__ == '__main__':
    raise SystemExit(main())

#!/usr/bin/env python3
"""Check the two Rosewood 4K path tracing regressions on held PNG stills.

Captured broken controls and corrected outputs:
Noon median / adjacent pavement luma 4.743× → 1.203×.
Midnight fully clipped pavement share 84.61% → 0.00%.
"""
import argparse
from pathlib import Path

from PIL import Image, ImageStat


NOON_BAND = ((600, 1340), (800, 1305), (1000, 1264), (1200, 1213), (1400, 1152))
REC709 = (.2126, .7152, .0722)


def luma_in_strip(image, offset):
    luma = []
    for x, y in NOON_BAND:
        crop = image.crop((x - 14, y + offset - 5, x + 14, y + offset + 5))
        luma.append(sum(weight * mean for weight, mean in zip(REC709, ImageStat.Stat(crop).mean)))
    return sum(luma) / len(luma)


def check_noon(image):
    band = luma_in_strip(image, 0)
    neighbours = (luma_in_strip(image, -45) + luma_in_strip(image, 45)) / 2
    if neighbours == 0:
        raise ValueError("the adjacent pavement samples are black")
    ratio = band / neighbours
    return ratio <= 1.60, f"median/adjacent pavement {ratio:.3f}× (limit 1.60×)"


def check_lamp(image):
    crop = image.crop((2480, 1510, 2950, 1950))
    clipped = sum(min(pixel) >= 250 for pixel in crop.getdata())
    share = 100 * clipped / (crop.width * crop.height)
    return share <= 5, f"clipped pavement {share:.2f}% (limit 5%)"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pose", choices=("noon", "lamp"))
    parser.add_argument("still", type=Path)
    args = parser.parse_args()
    try:
        with Image.open(args.still) as source:
            if source.format != "PNG" or source.size != (3840, 2160):
                raise ValueError("expected an uncropped 3840×2160 diagnostic PNG")
            check = check_noon if args.pose == "noon" else check_lamp
            passed, message = check(source.convert("RGB"))
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    print(f"{'PASS' if passed else 'FAIL'} Rosewood {args.pose} {message}")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())

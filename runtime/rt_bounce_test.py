"""Production Metal probe transport in the direct and recorded command paths.

The fixtures share the layouts and Metal source in rt_bounce.h and rt_bounce_msl.h.
The unit box requires unit RGB with normalized Lambertian transport. Removing
the Lambertian factor must return pi. The closed box requires peak interior Y
at most 1 percent of the exterior reference. Bypassing hit-to-light visibility
must fail that limit. Each result requires valid forward gather coverage.
Both command paths returned white 1.000000 with the factor and 3.140625
without it. The sealed interior peak was 0.000000 against exterior 2.255859.
Bypassing visibility raised the interior peak to 0.169312. Muting the
fixture lamp lowered exterior radiance to 0.000000 with identical coverage.
The floor witness moved the origin from z=0 to z=0.180000 across a plane at z=0.10.
The lateral receiver had 0.713414 coverage in both command paths. Counting the
rejected back-facing corners against coverage lowered it to 0.023291.
"""
import os
from pathlib import Path
import json
import mmap
import struct
import sys
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
RUNTIME = ROOT / "runtime"


def sill(on_path, muted_path, crop):
    """Compare raw scene Y only at depth-matched, covered samples."""
    x, y, width, height = crop
    sum_on = sum_muted = count = 0
    with open(on_path, "rb") as on_file, open(muted_path, "rb") as muted_file:
        with mmap.mmap(on_file.fileno(), 0, access=mmap.ACCESS_READ) as on, \
             mmap.mmap(muted_file.fileno(), 0, access=mmap.ACCESS_READ) as muted:
            header = struct.Struct("<4sII4f")
            pixel = struct.Struct("<IIff")
            magic, w, h, *projection = header.unpack_from(on)
            assert magic == b"GBF2" and header.unpack_from(muted) == (magic, w, h, *projection)
            assert len(on) == len(muted) == header.size + pixel.size*w*h
            assert 0 <= x < x+width <= w and 0 <= y < y+height <= h
            for row in range(y, y+height):
                for col in range(x, x+width):
                    offset = header.size + pixel.size*(row*w+col)
                    _, mask_on, z_on, y_on = pixel.unpack_from(on, offset)
                    _, mask_muted, z_muted, y_muted = pixel.unpack_from(muted, offset)
                    if mask_on & mask_muted & 0x300 and abs(z_on-z_muted) <= 3e-6:
                        sum_on += y_on
                        sum_muted += y_muted
                        count += 1
    assert count > 0, "crop has no depth-matched receivers"
    gain = (sum_on-sum_muted)/count
    print(f"sill pixels={count}/{width*height} on={sum_on/count:.6f} "
          f"muted={sum_muted/count:.6f} gain={gain:.6f}")
    return int(not gain >= .01)


def main():
    registry = ROOT / "recomp/private_runtime/hooks/rt_bounce.json"
    if registry.is_file():
        hooks = json.loads(registry.read_text())["hooks"]
        assert [(row["address"], row["provider"]) for row in hooks] == [
            ("00738980", "carbon_bounce_accumulate"), ("00738A50", "carbon_bounce_rotate"),
            ("00738D70", "carbon_bounce_normalize"),
        ]
    with tempfile.TemporaryDirectory(prefix="rt-bounce-") as directory:
        binary = Path(directory) / "rt-bounce"
        cache = os.getenv("NFS_METAL_CACHE", directory)
        subprocess.run([
            "clang", "-O1", "-fobjc-arc", "-DNFS_GAME=1", f"-fmodules-cache-path={cache}",
            "-I", RUNTIME, "-I", ROOT / "recomp", "-framework", "Foundation",
            "-framework", "Metal", "-framework", "QuartzCore",
            RUNTIME / "rt_bounce_test.m", "-o", binary,
        ], check=True)
        result = subprocess.run([binary], check=False, text=True, stdout=subprocess.PIPE)
        print(result.stdout, end="")
        if os.getenv("NFS_METAL_CACHE"):
            (Path(cache) / "rt-bounce-fixture.txt").write_text(result.stdout)
        return result.returncode


if __name__ == "__main__":
    if len(sys.argv) == 8 and sys.argv[1] == "--sill":
        raise SystemExit(sill(sys.argv[2], sys.argv[3], [int(v) for v in sys.argv[4:]]))
    raise SystemExit(main())

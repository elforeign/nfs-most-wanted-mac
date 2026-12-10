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
With native Carbon light .40, coverage .75 and probe light .10, the
original generated receivers subtracted .225 from each native lane.
The fixed deltas are 0.000 for probe light .10 and +.225 for .70.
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


def carbon_receivers(directory, cache):
    """Run the generated Carbon lighting expressions with native light above probe light."""
    fixture = directory / "receivers.m"
    fixture.write_text(r'''
#include <stdio.h>
#include <stdlib.h>
#include "rt_bounce.h"
#include "sm_translate.h"
int main(void) {
    const char *source =
        "struct SmPSStageIn {\n};\n"
        "static void sm_body(Fixture si) {\n"
        "        // mul r18.xyz, r20, c21\n"
        "        native_road();\n"
        "}\n"
        "fragment float4 sm_main(SmPSStageIn pi [[stage_in]]) {\n"
        "    sm_body(si, so, c);\n"
        "}\n";
    for (unsigned kind=RT_BOUNCE_WORLD; kind<=RT_BOUNCE_ROAD; ++kind) {
        char *patch=rt_bounce_shader(source,0,SM_PIXEL,kind);
        if (!patch) return 1;
        printf("%s",patch);
        free(patch);
    }
}
''')
    patcher = directory / "patcher"
    subprocess.run([
        "clang", "-O1", "-fobjc-arc", "-DNFS_GAME=2", "-Wl,-dead_strip",
        f"-fmodules-cache-path={cache}", "-I", RUNTIME, "-I", ROOT / "recomp",
        "-I", ROOT / "host/shaders", "-framework", "Foundation", "-framework", "Metal",
        RUNTIME / "rt_bounce.m", fixture, "-o", patcher,
    ], check=True)
    patched = subprocess.check_output([patcher], text=True)
    lanes = ("si.col[0].rgb", "si.col[0].rgb", "si.col[1].w", "r18.rgb", "si.col[0].rgb")
    prefixes = tuple(lane + op for lane in set(lanes) for op in ("=", "+="))
    statements = [line.strip() for line in patched.splitlines() if
                  line.strip().startswith(prefixes)]
    assert len(statements) == len(lanes), statements
    samples = []
    for statement, lane in zip(statements, lanes):
        assert statement.startswith((lane + "=", lane + "+=")), statement
        samples.append(f"{lane}=.4f; {statement} report({lane}-.4f, i);")

    # The operations are channel-wise. Execute a single RGB channel and
    # an achromatic probe (dot with the normalized luma weights is identity).
    math_source = directory / "receiver_math.c"
    math_source.write_text(r'''
#include <math.h>
#include <stdio.h>
#define float3(r,g,b) ((r)+(g)+(b))
#define dot(a,b) ((a)*(b))
#define max(a,b) fmaxf(a,b)
#define mix(a,b,t) ((a)+((b)-(a))*(t))
struct Lanes { float rgb, w; };
static int failed;
static void report(float delta, unsigned bright) {
    printf(" %+.6f",delta);
    if (delta<0 || (bright && delta<=0)) failed=1;
}
int main(void) {
    struct { float bounce_response, bounce_fill; struct { float x,y; } bounce_luma; }
        pi={1,.4f,{.4f,1}};
    for (unsigned i=0; i<2; ++i) {
        struct { struct Lanes col[2]; } si={0};
        struct Lanes c3={i ? .7f : .1f,.75f};
        struct Lanes r18={0};
        printf("probe %.1f, world RGB, car RGB/luma, road tagged/RGB:",c3.rgb);
''' + "\n".join(samples) + r'''
        puts("");
    }
    return failed;
}
''')
    binary = directory / "receiver_math"
    subprocess.run(["clang", math_source, "-o", binary], check=True)
    return subprocess.run([binary], check=False).returncode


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
        failed = carbon_receivers(Path(directory), cache)
        if failed or "--receivers" in sys.argv:
            return failed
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

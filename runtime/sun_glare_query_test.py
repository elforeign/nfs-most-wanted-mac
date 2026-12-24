"""Sun glare with an unfinished previous-frame Metal occlusion query.

Clear sky with no fragment shader: 15,360 samples, dropping one plane gives 14,336.
Production GetData and query reader, real depth test and sun-box RGB readback.
Sun-box mean absolute RGB difference: original pending-to-zero 33.042968750/255,
last-completed fallback 0 (exact-byte limit 0); pixels 0 -> 1024; waits 0.
A completed roof count replaces the visible count and stays 0 while pending.
With two frames in flight, the three-frame-old roof reads 0 pixels. The
single-pending-query control loses that count and reuses 1024 open-sky pixels.
The original pending-to-zero control must lose the glare; completed counts must retain
both open-sky glare and zero visibility under a roof. Other callers, Carbon,
active/unissued queries and the unsubmitted current frame remain asynchronous.
Autodiscovered by offline_tests.sh; no game or private assets.
"""
from pathlib import Path
import hashlib
import argparse
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RT = ROOT / "runtime"
SUN = "    if (sun) return sun_query_result(q, pixels);\n"
PENDING_ZERO = "    if (in_flight(q->q_serial)) return 0;\n"
PENDING_ZERO_SHA = "592b40b7aba584a70e35d3c942d6dabc74a3a256e8d146fe63e73dd3e90c84b2"


def function(text, name):
    return re.search(r"(?:static )?(?:int|void) " + name + r"\([^\n]*\) \{.*?\n\}", text, re.S)[0]


def check_frames(paths, box):
    from PIL import Image, ImageChops, ImageStat
    images = [Image.open(p).convert("RGB") for p in paths]
    assert len({im.size for im in images}) == 1, "source sizes differ"
    x, y, w, h = box
    assert min(x, y) >= 0 and min(w, h) > 0
    assert x + w <= images[0].width and y + h <= images[0].height
    crops = [im.crop((x, y, x+w, y+h)) for im in images]
    def mad(a, b):
        return sum(ImageStat.Stat(ImageChops.difference(a, b)).sum) / (3*w*h)
    fixed, broken = mad(*crops[:2]), mad(*crops[2:])
    print(f"sun box {box}: fixed MAD {fixed:.9f}/255; original no-wait MAD {broken:.9f}/255")
    assert fixed == 0, "sky/glare changed with the shadow fit"
    assert broken > 0, "broken control did not reproduce a difference"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check-sun-frames", nargs=4, metavar=("OFF", "ON", "BROKEN_OFF", "BROKEN_ON"))
    parser.add_argument("--sun-box", type=int, nargs=4, metavar=("X", "Y", "W", "H"))
    args = parser.parse_args()
    if args.check_sun_frames:
        assert args.sun_box, "--sun-box X Y W H is required"
        check_frames(args.check_sun_frames, args.sun_box)
        return 0
    source = (RT / "render_query.m").read_text()
    query = function(source, "sun_query_result") + "\n" + function(source, "render_query_result")
    get = function((RT / "d3d9.m").read_text(), "q_GetData")
    assert query.count(SUN) == 1
    assert "wait_serial(" not in query
    assert query.count(PENDING_ZERO) == 1
    assert hashlib.sha256(PENDING_ZERO.encode()).hexdigest() == PENDING_ZERO_SHA
    history = "for (unsigned i = 0; i < 2; ++i)"
    assert query.count(history) == 1
    with tempfile.TemporaryDirectory(prefix="sun-query-") as tmp:
        tmp = Path(tmp)
        scale = next(line for line in query.splitlines(True) if "if (q->q_sun_area)" in line)
        cases = [("missing depth layer", query, (1,), 6),
                 ("far plane only", query, (1,), 5),
                 ("unscaled retail count", query.replace(scale, ""), (1,), 4),
                 ("last-completed fallback", query, (1, 2), 0),
                 ("original pending-to-zero", query.replace(SUN, ""), (1, 2), 1),
                 ("single pending query", query.replace(history, history.replace("= 0", "= 1")), (1,), 2)]
        for label, body, games, expected in cases:
            (tmp / "sun_query.inc").write_text(get + "\n" + body)
            for game in games:
                exe = tmp / "check"
                build = subprocess.run([
                    "clang", *(["-DTEST_FAR_PLANE_ONLY"] if expected == 5 else ["-DTEST_DROP_LAYER"] if expected == 6 else []), "-fobjc-arc", "-O1", f"-DNFS_GAME={game}", "-I", str(tmp),
                    "-I", str(RT), "-I", str(ROOT / "recomp"), str(RT / "sun_glare_query_test.m"),
                    "-framework", "Foundation", "-framework", "Metal", "-o", str(exe),
                ], capture_output=True, text=True)
                assert build.returncode == 0, build.stderr[-3000:]
                result = subprocess.run([str(exe)], capture_output=True, text=True, timeout=30)
                print(f"{label} game={game}: {result.stdout.strip()} (exit {result.returncode})", flush=True)
                if result.returncode == 3:
                    return 3
                assert result.returncode == (expected if game == 1 else 0), result.stderr
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

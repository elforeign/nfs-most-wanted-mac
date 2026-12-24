"""A mismatched hundredths digit is below the HUD limit. Require one fresh pair.
Old check accepted 1 pair, fixed check takes 2. No game or private assets.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from PIL import Image, ImageDraw

root = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory() as tmp:
    d = Path(tmp)
    rt = d / "runtime"
    rt.mkdir()
    for name in ("hdr_tiles_check.sh", "refs_compare.py"):
        shutil.copy(root / name, rt)
    (rt / "env.sh").write_text(f'TOOLS_PY="{sys.executable}"\nnfs_need_py() {{ :; }}\nsleep() {{ :; }}\n')
    for digit, segments in (("1", ()), ("3", (56, 62, 68))):
        im = Image.new("RGB", (1280, 720))
        pen = ImageDraw.Draw(im)
        pen.line((1253, 56, 1253, 69), "#ffcf80", 3)
        for y in segments:
            pen.line((1246, y, 1253, y), "#ffcf80", 3)
        im.save(d / (digit + ".png"))
    stub = rt / "run_guarded.sh"
    stub.write_text('''#!/bin/sh
mkdir -p "$2"
digit=1
if [ "$2" = shots/pass ]; then
    [ -e pairs ] || digit=3
    echo "$@" >> pairs
fi
for s in 008 010 012 014; do cp "$digit.png" "$2/simshot_$s.00.png"; done
''')
    stub.chmod(0o755)
    result = subprocess.run(["sh", "runtime/hdr_tiles_check.sh", "shots"], cwd=d,
                            capture_output=True, text=True, timeout=30)
    pairs = (d / "pairs").read_text().splitlines()
    print(result.stdout.strip(), f"\ncaptured {len(pairs)} pair(s), expected 2")
    assert result.returncode == 0 and len(pairs) == 2, result.stderr
    assert all("g_ParticleSystemEnable=0" in args for args in pairs)

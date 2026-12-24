"""A11. Truncated track named at startup, old 0/1, fixed 1/1."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
game = Path(os.environ.get('NFS_GAME', root.parent / 'Need For Speed Most Wanted Black Edition')).resolve()
table = root / 'recomp/out/table.c'
track = 'TRACKS/STREAML2RA.BUN'
if not table.exists() or not (game / track).exists():
    raise SystemExit(3)
app = (root / 'runtime/app.m').read_text()
source = r'''
#include <CommonCrypto/CommonDigest.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#define NFS_GAME 1
#define NFS_GAME_MW 1
''' + ''.join(line for line in table.open() if line.startswith(('const char speed_exe_', 'const struct ExeRegion ')))
source += app[app.index('static void hex32'):app.index('static NSString *ns(')] + r'''
int main(int argc, char **argv) {
    char why[1400] = "";
    int rc = check_game_dir(argv[1], why, sizeof why);
    puts(why);
    return rc;
}
'''
with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    exe = folder / 'check'
    subprocess.run(['clang', '-x', 'c', '-', '-o', exe], input=source, text=True, check=True)
    (folder / 'TRACKS').mkdir()
    for name in ['speed.exe', 'TRACKS/L2RA.BUN']:
        (folder / name).symlink_to(game / name)
    shutil.copyfile(game / track, folder / track)
    subprocess.run([exe, folder], check=True)
    os.truncate(folder / track, (folder / track).stat().st_size - 1)
    result = subprocess.run([exe, folder], capture_output=True, text=True)
    named = result.returncode == 1 and track in result.stdout
    print(f'A11 truncated track named {int(named)}/1', result.stdout)
    assert named
    (folder / track).unlink()
    assert track in subprocess.run([exe, folder], capture_output=True, text=True).stdout

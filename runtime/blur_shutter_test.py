#!/usr/bin/env python3
"""Speed-blur shutter scaling below 60 fps (x360_post.m blur_shutter_*): k = clamp(frame time * 60, 1, 2), averaged.
Compiles the production functions. Production: 0 failures. Scaling removed (k fixed at 1): 6 failures (1/40 s gives
1.0 not 1.5, 1/30 and 1/20 give 1.0 not 2.0, the 1/40 and 1/20 steps are not 1.5x and 2x, a steady 40 fps is 1.0).
No game or GPU.
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

RT = Path(__file__).resolve().parent
post = (RT / 'x360_post.m').read_text()
frag = post[post.index('static float blur_shutter_k('):post.index('static float blur_shutter(void)')]
assert re.search(r'float shutter = blur_shutter\(\);\n\s*step \*= shutter;', post), 'step is not scaled'

HARNESS = r'''
#include <stdio.h>
#include <math.h>
%s
static int bad;
static void want(const char *what, float got, float exp, float tol) {
    if (!(fabsf(got - exp) <= tol)) { printf("FAIL %%s: %%.4f want %%.4f\n", what, got, exp); ++bad; }
}
int main(void) {
    const float step = 5.0e-5f;                  // the old fixed step
    want("k 1/120", blur_shutter_k(1.0f / 120), 1.0f, 0);
    want("k 1/60 identical", blur_shutter_k(1.0f / 60), 1.0f, 0);
    want("k 1/40", blur_shutter_k(1.0f / 40), 1.5f, 1e-6f);
    want("k 1/30", blur_shutter_k(1.0f / 30), 2.0f, 1e-6f);
    want("k 1/20 capped", blur_shutter_k(1.0f / 20), 2.0f, 0);
    want("step 1/60 identical", step * blur_shutter_k(1.0f / 60), step, 0);
    want("step 1/40", step * blur_shutter_k(1.0f / 40), step * 1.5f, 1e-9f);
    want("step 1/20", step * blur_shutter_k(1.0f / 20), step * 2.0f, 1e-9f);
    // 60 fps cap with +-2 %% jitter stays exactly 1; one 50 ms frame among 60 fps frames moves k by < 0.15
    float avg = 0, worst = 0, jitter = 0;
    for (int i = 0; i < 100; ++i) {
        float dt = (1.0f / 60) * (1 + (i %% 2 ? 0.02f : -0.02f));
        float k = blur_shutter_k(blur_shutter_dt(&avg, dt));
        if (k != 1.0f) jitter = k;
    }
    want("60 fps jitter", jitter ? jitter : 1.0f, 1.0f, 0);
    for (int i = 0; i < 60; ++i) {
        float k = blur_shutter_k(blur_shutter_dt(&avg, i == 20 ? 0.05f : 1.0f / 60));
        if (fabsf(k - 1) > worst) worst = fabsf(k - 1);
    }
    want("hitch k change", worst, 0.0f, 0.15f);
    // a steady 30 fps converges to 2, a 40 fps stream to 1.5
    avg = 0; float k = 1;
    for (int i = 0; i < 300; ++i) k = blur_shutter_k(blur_shutter_dt(&avg, 1.0f / 40));
    want("steady 40 fps", k, 1.5f, 0.01f);
    return bad;
}
'''

def run(src):
    with tempfile.TemporaryDirectory() as d:
        c = Path(d) / 'h.c'
        c.write_text(HARNESS % src)
        subprocess.run(['cc', '-O0', '-o', str(Path(d) / 'h'), str(c), '-lm'], check=True)
        r = subprocess.run([str(Path(d) / 'h')], capture_output=True, text=True)
        return r.returncode, r.stdout

rc, out = run(frag)
print(out, end='')
broken = frag.replace('return x <= 1.05f ? 1.0f : (x > 2.0f ? 2.0f : x);', 'return 1.0f;')
assert broken != frag
brc, bout = run(broken)
print('production failures: %d, scaling-removed failures: %d' % (rc, brc))
if rc or brc == 0:
    sys.exit(1)
print('blur_shutter_test PASS')

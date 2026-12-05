"""Rasterized normal, diffuse UV, depth ownership, motion, and a 4K timing pair.

The Metal fixture runs the same source transformation as the game and compiles
the MW lamp shaders with and without the new input. Controls use the previous
depth normal, remove the object's history, and replay the capture pass.
Two scene colour attachments can share one depth texture. The live MW FP16
sill had 52,000 valid tags with colour/depth pairing and zero with depth alone.
The road fixture checks 154 road pixels at 1x and 2x. The near/far survey
error reaches .008/.193 m respectively, and shifted depth reaches 17.568/
17.665 m. Use --roadmask on a GBF3 file beside its paired frame PNG.
"""
from pathlib import Path
import json
import os
import re
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RT = ROOT / 'runtime'


def measure_roadmask(path):
    """Check the matched GBF3/SDR pair and measure the visible road materials."""
    import numpy as np
    from PIL import Image

    header = struct.Struct('<4sIIIQ4I35fI')
    binding = struct.Struct('<II64s')
    data = path.read_bytes()
    magic, w, h, samples, frame, x, y, vw, vh, sim, fx, fy, *tail = header.unpack_from(data)
    assert magic == b'GBF3' and samples > 0
    assert vw > 0 and vh > 0 and x + vw <= w and y + vh <= h
    count = tail[-1]
    offset = header.size + count * binding.size
    assert 0 < count <= 1023 and len(data) == offset + w * h * 16
    view = np.array(tail[:16]).reshape(4, 4).T
    projection = np.array(tail[16:32]).reshape(4, 4).T
    assert np.allclose(view[:3, :3] @ view[:3, :3].T, np.eye(3), atol=1e-4)
    assert np.allclose(projection[3, [0, 1, 3]], 0) and projection[3, 2] > 0
    assert np.allclose(projection[2, :2], 0) and projection[2, 3] < 0
    effects = [record[2].split(b'\0', 1)[0].decode()
               for record in binding.iter_unpack(data[header.size:offset])]
    road_materials = [i for i, effect in enumerate(effects, 1)
                      if effect.startswith('IDI_WORLDREFLECT_FX/')]
    records = np.frombuffer(data, dtype='<u4', offset=offset).reshape(h, w, 4)
    material = records[:, :, 0]
    assert material.max() <= count
    raw = records[:, :, 1].view('<f4').astype(float)
    survey = records[:, :, 2] / (64 * projection[3, 2])
    road = np.isin(material, road_materials) & (survey > 0)
    with np.errstate(divide='ignore', invalid='ignore'):
        forward = projection[2, 3] / (raw * projection[3, 2] - projection[2, 2])
    # A later depth writer can leave an older material export at a sample.
    # Keep only road tags whose geometry agrees with the native depth.
    visible = road & (raw < 1) & (np.abs(forward - survey) <= 1)
    band = (forward >= 20) & (forward <= 60)
    rejected = np.count_nonzero(road & band & ~visible)
    mask = visible & band
    assert mask.any(), f'{path.name}: no road between 20 and 60 m'

    def world_point(ndc_x, ndc_y, depth):
        clip = np.array([ndc_x, ndc_y, depth, np.ones_like(depth)])
        point = np.linalg.solve(projection @ view, clip)
        return point[:3] / point[3]

    # Bracket each boundary using adjacent, same-material geometry samples.
    # Reciprocal clip W is affine on a planar triangle. Interpolate at its
    # surveyed crossing, then check the raw depth at the same image point.
    shift_rows = max(1, round(.03 * vh))
    shifted = np.roll(raw, shift_rows, axis=0)
    shifted[:shift_rows] = np.nan
    boundaries = []
    for distance in (20, 60):
        expected = (projection[2, 2] * distance + projection[2, 3]) / (projection[3, 2] * distance)
        errors, controls, positions = [], [], []
        for dx, dy in ((1, 0), (0, 1)):
            a = np.s_[:h-dy, :w-dx]
            b = np.s_[dy:, dx:]
            za, zb = survey[a], survey[b]
            bracket = (visible[a] & visible[b] & (material[a] == material[b])
                       & ((za < distance) != (zb < distance)) & (np.abs(za - zb) <= 2))
            rows, cols = np.nonzero(bracket)
            za, zb = za[bracket], zb[bracket]
            t = (1 / distance - 1 / za) / (1 / zb - 1 / za)
            ncx = 2 * (cols + .5 + t * dx - x) / vw - 1 - fx
            ncy = 1 - 2 * (rows + .5 + t * dy - y) / vh - fy
            survey_points = world_point(ncx, ncy, np.full_like(t, expected))
            raw_points = world_point(ncx, ncy, (1-t)*raw[a][bracket] + t*raw[b][bracket])
            broken_points = world_point(ncx, ncy, (1-t)*shifted[a][bracket] + t*shifted[b][bracket])
            errors.extend(np.linalg.norm(raw_points - survey_points, axis=0))
            controls.extend(np.linalg.norm(broken_points - survey_points, axis=0))
            positions.extend(survey_points.T.tolist())
        assert errors and np.all(np.isfinite(errors)), f'{distance} m boundary has no survey'
        assert max(errors) <= 1, f'{distance} m survey error {max(errors):.3f} m'
        finite = [value for value in controls if np.isfinite(value)]
        assert finite and max(finite) > 1, f'{distance} m shifted depth passed'
        boundaries.append((len(errors), max(errors), max(finite), positions[len(errors)//2]))

    image = np.array(Image.open(path.with_name(f'frame_{frame:05d}.png')).convert('RGB'))
    assert image.shape == (h, w, 3), f'{image.shape} does not match {w}×{h} capture'
    luma = image[mask].mean(axis=0) @ np.array([.2126, .7152, .0722])
    print(f'{path.parent.parent.name}: sim {sim:.6f}, frame {frame}, {samples}x, '
          f'{np.count_nonzero(mask)} pixels, Y {luma:.3f}/255, {rejected} depth mismatches omitted')
    for distance, (n, error, broken, point) in zip((20, 60), boundaries):
        xyz = ', '.join(f'{value:.3f}' for value in point)
        print(f'  {distance} m: {n} points, max {error:.3f} m, shifted {broken:.3f} m, world ({xyz})')
    return mask


def main():
    if len(sys.argv) > 2 and sys.argv[1] == '--roadmask':
        for arg in sys.argv[2:]:
            measure_roadmask(Path(arg))
        return 0
    manifest = json.loads((RT / 'runtime_sources.json').read_text())
    assert manifest['sources']['render_gbuffer.m']['targets'] == ['mw-private', 'mw-public', 'private']
    assert manifest['sources']['render_gbuffer.h']['kind'] == 'include'
    hook_dir = ROOT / 'recomp/private_runtime/hooks'
    if hook_dir.is_dir():
        for file, provider in [('gbuffer.json', 'carbon_gbuffer_submit'), ('facade.json', 'carbon_gbuffer_draw')]:
            record = json.loads((hook_dir / file).read_text())['hooks'][0]
            assert record['provider'] == provider
    archive = ROOT / 'host/shaders/build/libsmtranslate.a'
    retail = ROOT / 'host/shaders/testdata/world/t0_world_p0_vs_1_1.bin'
    if not archive.is_file() or not retail.is_file():
        print('SKIP: shader translator archive or retail shader fixtures absent')
        return 3
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / 'render_gbuffer'
        post = (RT / 'render_post.m').read_text()
        legacy = re.search(r'static const char \*ssao_legacy_src =.*?^"[^\n]*";', post, re.M | re.S)
        assert legacy, 'legacy depth normal fixture'
        contact = Path(tmp) / 'gbuffer_contact.inc'
        contact.write_text(legacy[0] + '\n')
        subprocess.run(['xcrun', 'clang', '-fobjc-arc', '-O2', '-I', tmp,
                        '-I', ROOT / 'recomp', '-framework', 'Foundation', '-framework', 'Metal',
                        RT / 'render_gbuffer_test.m', archive, '-lc++', '-o', out], check=True)
        result = subprocess.run([out, ROOT], env={**os.environ, 'MTL_DEBUG_LAYER': '1'},
                                stdout=subprocess.PIPE, text=True)
        print(result.stdout, end='')
        if result.returncode == 0:
            cache = Path(os.environ.get('NFS_METAL_CACHE', ROOT / '.metal-cache'))
            cache.mkdir(parents=True, exist_ok=True)
            (cache / 'render-gbuffer-proof.txt').write_text(result.stdout)
        return result.returncode


if __name__ == '__main__':
    raise SystemExit(main())

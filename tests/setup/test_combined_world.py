"""Combined preparation with the real extent parser and tracked converter calls.

For the full P0 comparison, supply the prepared Setup output and P0 reference
with NFS_COMBINED_PREPARED and NFS_COMBINED_REFERENCE. No apps are launched.
"""
from collections import Counter
from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import shutil
import struct
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "tests/setup"), str(ROOT / "tools")]
from test_backend import synthetic_pc
from setup_kit import backend as b
from setup_kit import combined_world as c
from setup_kit import world_choice as w


FOG_OFFSETS = ((0x16560, 0x5DF74, 0x5DF5C), (0x16760, 0x5E0B4, 0x5E09C),
               (0x16460, 0x5DED4, 0x5DEBC), (0x165E0, 0x5DFC4, 0x5DFAC))
FOG_PROFILES = [[(n+1)/8, .125, .25, .375, .5, .625, n+1., .25, .5, n+2., -.25]
                for n in range(4)]
FOG_OPTICS = [.015625, .125, .0625, .125, 1024.]
FOG_CAP_RVA = 0x5CC9BC
FOG_OPTICS_PATCHES = ((0x501938, struct.pack("<2f", *FOG_OPTICS[:2])),
                      (0x4AFB58, struct.pack("<2f", *FOG_OPTICS[2:4])),
                      (FOG_CAP_RVA, struct.pack("<f", FOG_OPTICS[4])))


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def make_world_inputs(mw, carbon, source):
    # Real index/extent parser, tiny synthetic streams.
    formats = "tools_snapshot/worldmerge/formats.py"
    write(source / formats, (ROOT / formats).read_bytes())
    for root, base in ((mw, "L2RA"), (carbon, "L5RA")):
        record = bytearray(92)
        struct.pack_into('<h', record, 8, 101)
        struct.pack_into('<III', record, 20, 0, 16, 16)
        write(root / f"TRACKS/{base}.BUN", struct.pack('<II', 0x34110, 92)+record)
        write(root / f"TRACKS/STREAM{base}.BUN", bytes(16))
        write(root / "GLOBAL/GAMEPLAY.BIN", b"synthetic gameplay")
        write(root / "GLOBAL/ATTRIBUTES.BIN", b"synthetic attributes")
    with (mw / "GLOBAL/ATTRIBUTES.BIN").open("wb") as stream:
        for (layout, scatter, falloff), values in zip(FOG_OFFSETS, FOG_PROFILES):
            for offset, fields in ((layout + 0x30, values[:3]), (layout + 0x70, values[3:6]),
                                   (layout + 0x50, values[6:9]), (scatter, values[9:10]),
                                   (falloff, values[10:])):
                stream.seek(offset)
                stream.write(struct.pack(f"<{len(fields)}f", *fields))
    _, offsets = synthetic_pc(mw, source, rva_patches=FOG_OPTICS_PATCHES)
    return offsets


class PreparationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="combined-proof-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.mw, self.carbon = self.root / "mw", self.root / "carbon"
        self.source, self.out, self.cache = (self.root / n for n in ("source", "stage/combined", "cache"))
        self.exe_offsets = make_world_inputs(self.mw, self.carbon, self.source)
        self.calls = []

    def runner(self, argv):
        args = [str(a) for a in argv]
        if "-c" in args:
            self.calls.append("check")
            return
        name = next(Path(a).name for a in args if a.endswith('.py'))
        self.calls.append(name)
        out = Path(args[args.index('--out')+1])
        if name == "c1_world.py":
            self.assertEqual(args[args.index('--shift')+1:args.index('--shift')+3], list(map(str, c._mode()['shift'])))
            self.assertIn('--street-lamps', args)
            self.assertNotIn('--zones', args)
            for p in c.REQUIRED:
                if p in c.REQUIRED[:2] or p in ('GLOBAL/ATTRIBUTES.BIN', 'proof.json'):
                    write(out / p, b'world')
        elif name == "minimap.py":
            self.assertEqual(args[args.index('--layout')+1], 'shared')
            self.assertEqual(Path(args[args.index('--world')+1]), out / 'TRACKS')
            for p in c.REQUIRED:
                if 'MINI_MAP_' in p or p == 'calibration.json':
                    write(out / p, b'atlas')
        elif name == "worldmap_pack.py":
            for p in c.REQUIRED:
                if p.endswith('/TrackMaps.bin'):
                    write(out / p, b'world map')
        else:
            write(out, b'gameplay')
            write(out.with_suffix('.LZC'), b'companion')

    def prepare(self):
        return c.prepare(self.mw, self.carbon, self.out, self.cache, self.source, run=self.runner)

    def test_reuse_and_each_input_byte_invalidation(self):
        first = self.prepare()
        self.assertFalse(first['reused'])
        conversions = ['c1_world.py', 'gameplay.py', 'minimap.py', 'worldmap_pack.py', 'check']
        self.assertEqual(self.calls, conversions)
        shutil.rmtree(self.out)
        self.calls.clear()
        second = self.prepare()
        self.assertTrue(second['reused'])
        self.assertEqual(first['key'], second['key'])
        self.assertEqual(self.calls, [])
        with mock.patch.object(c, '_matches', side_effect=[False, False, True]):
            self.assertFalse(self.prepare()['reused'])
        self.assertEqual(self.calls, conversions)
        for root, base in ((self.mw, 'L2RA'), (self.carbon, 'L5RA')):
            old_identity = c._identity(self.mw, self.carbon, self.source)
            path = root / f'TRACKS/STREAM{base}.BUN'
            path.write_bytes(b'x'+path.read_bytes()[1:])
            self.calls.clear()
            with mock.patch.object(c, '_identity', return_value=old_identity):
                self.assertTrue(self.prepare()['reused'])
                self.assertEqual(self.calls, [])
            result = self.prepare()
            self.assertFalse(result['reused'])
            self.assertNotEqual(second['key'], result['key'])
            self.assertEqual(self.calls, conversions)
            second = result

    def test_old_bridge_uses_distinct_cache_and_coast_remains_default(self):
        with mock.patch.dict(os.environ, NFS_COMBINED_ROUTE="coast"):
            coast = self.prepare()
        self.calls.clear()
        with mock.patch.dict(os.environ, NFS_COMBINED_ROUTE="old-bridge"):
            bridge = self.prepare()
            self.assertFalse(bridge['reused'])
            self.assertNotEqual(bridge['key'], coast['key'])
            self.assertTrue(self.prepare()['reused'])
        with mock.patch.dict(os.environ, NFS_COMBINED_ROUTE="coast"):
            self.assertEqual(self.prepare()['key'], coast['key'])
        with mock.patch.dict(os.environ, NFS_COMBINED_ROUTE="invalid"):
            with self.assertRaisesRegex(b.SetupError, 'NFS_COMBINED_ROUTE'):
                self.prepare()

    def test_sources_and_mode_are_in_key(self):
        write(self.source / 'runtime/huff.h', b'fixture native decoder header')
        original = self.prepare()['key']
        old_identity = c._identity(self.mw, self.carbon, self.source)
        path = self.source / 'tools_snapshot/worldmerge/formats.py'
        path.write_bytes(path.read_bytes()+b'\n# converter change\n')
        self.calls.clear()
        with mock.patch.object(c, '_identity', return_value=old_identity):
            self.assertEqual(self.prepare()['key'], original)
            self.assertEqual(self.calls, [])
        changed = self.prepare()['key']
        self.assertNotEqual(original, changed)
        self.assertEqual(self.calls, ['c1_world.py', 'gameplay.py', 'minimap.py', 'worldmap_pack.py', 'check'])
        write(self.source / 'runtime/huff.h', b'changed native decoder header')
        header_changed = self.prepare()['key']
        self.assertNotEqual(changed, header_changed)
        with mock.patch.dict(c.MODE, schema=c.MODE["schema"] + 1):
            self.assertNotEqual(header_changed, self.prepare()['key'])

    def test_fog_is_in_the_preparation_record_and_checked_on_reuse(self):
        first = self.prepare()
        marker = self.cache / first['key'] / c.MARKER
        initial = json.loads(marker.read_text())
        self.assertEqual(initial['schema'], c.MODE['schema'])
        self.assertEqual(initial['c3_fog'], {'profiles': FOG_PROFILES, 'optics': FOG_OPTICS})
        saved = json.loads(marker.read_text())
        del saved['c3_fog']
        marker.write_text(json.dumps(saved))
        self.assertFalse(self.prepare()['reused'])
        self.assertEqual(json.loads(marker.read_text()), initial)
        saved = json.loads(marker.read_text())
        saved['c3_fog']['profiles'][1][0] = .75
        marker.write_text(json.dumps(saved))
        self.assertFalse(self.prepare()['reused'])
        self.assertEqual(json.loads(marker.read_text()), initial)

    def test_invalid_fog_sources_fail_before_converting(self):
        path = self.mw / 'GLOBAL/ATTRIBUTES.BIN'
        original = path.read_bytes()
        path.write_bytes(original[:0x5E0B4])
        with self.assertRaisesRegex(b.SetupError, 'cannot read fog profiles'):
            self.prepare()
        for value in (float('nan'), 0., -1.):
            invalid = bytearray(original)
            struct.pack_into('<f', invalid, FOG_OFFSETS[0][0] + 0x50, value)
            path.write_bytes(invalid)
            with self.assertRaisesRegex(b.SetupError, 'invalid fog profile'):
                self.prepare()
        path.write_bytes(original)
        with (self.mw / 'speed.exe').open('r+b') as stream:
            stream.seek(self.exe_offsets['.rsrc'] + FOG_CAP_RVA - 0x5C7000)
            stream.write(struct.pack('<f', float('inf')))
        with self.assertRaisesRegex(b.SetupError, 'invalid fog optics'):
            self.prepare()
        self.assertEqual(self.calls, [])
        self.assertFalse(self.cache.exists())

    def test_truncated_stream_fails_before_staging(self):
        for root, base in ((self.mw, 'L2RA'), (self.carbon, 'L5RA')):
            path = root / f'TRACKS/STREAM{base}.BUN'
            path.write_bytes(bytes(15))
            with self.assertRaisesRegex(b.SetupError, 'section outside stream'):
                self.prepare()
            self.assertEqual(self.calls, [])
            self.assertFalse(self.out.parent.exists())
            self.assertFalse(self.cache.exists())
            path.write_bytes(bytes(16))

    def test_release_versions_do_not_invalidate_world(self):
        backend = self.source / "tools/setup_kit/backend.py"
        product = self.source / "tools/setup_kit/world_choice.py"
        helper = self.source / "tools/setup_kit/huff.py"
        write(backend, 'CARBON_VERSION = "1.0.0"'.encode())
        write(product, 'COMBINED_VERSION = "1.0.0"'.encode())
        write(helper, b'decoder = 1')
        before = self.prepare()["key"]
        self.calls.clear()
        backend.write_text('CARBON_VERSION = "1.0.1"')
        product.write_text('COMBINED_VERSION = "1.0.1"')
        self.assertEqual(self.prepare()["key"], before)
        self.assertEqual(self.calls, [])
        write(helper, b'decoder = 2')
        self.assertNotEqual(self.prepare()["key"], before)
        self.assertEqual(self.calls.count("c1_world.py"), 1)

    def test_failed_converter_never_publishes(self):
        good = self.runner
        def broken(argv):
            if any(str(a).endswith('minimap.py') for a in argv):
                raise b.SetupError('injected atlas failure')
            good(argv)
        with mock.patch.object(self, 'runner', side_effect=broken):
            with self.assertRaisesRegex(b.SetupError, 'injected atlas'):
                self.prepare()
        self.assertFalse(self.out.exists())
        self.assertEqual(list(self.cache.iterdir()), [self.cache / 'prepare.lock'])

    def test_incomplete_outputs_and_corrupt_cache(self):
        result = self.prepare()
        write(self.cache / result['key'] / 'GLOBAL/gameplay.LZC', b'corrupt')
        self.calls.clear()
        self.assertFalse(self.prepare()['reused'])
        self.assertEqual(self.calls.count('gameplay.py'), 1)
        (self.cache / result['key'] / 'GLOBAL/gameplay.LZC').unlink()
        self.assertFalse(self.prepare()['reused'])
        shutil.rmtree(self.out)
        shutil.rmtree(self.cache)
        good = self.runner
        def missing(argv):
            good(argv)
            if any(str(a).endswith('gameplay.py') for a in argv):
                out = Path(argv[argv.index('--out')+1])
                out.with_suffix('.LZC').unlink()
        with mock.patch.object(self, 'runner', side_effect=missing):
            with self.assertRaisesRegex(b.SetupError, 'complete world'):
                self.prepare()
        self.assertFalse(self.out.exists())

    def test_input_changes_during_conversion_cannot_publish(self):
        good = self.runner
        def moving(argv):
            good(argv)
            if '-c' in argv:
                write(self.mw / 'GLOBAL/GAMEPLAY.BIN', b'changed during conversion')
        with mock.patch.object(self, 'runner', side_effect=moving):
            with self.assertRaisesRegex(b.SetupError, 'changed during preparation'):
                self.prepare()
        self.assertFalse(self.out.exists())

    def test_protected_outputs_never_written(self):
        write(self.root / 'checkout/.git', b'gitdir: elsewhere')
        for output in (self.mw / 'new', self.carbon / 'new', self.source / 'new',
                       self.root / 'checkout/new', self.mw.parent):
            with self.subTest(output=output), self.assertRaises(b.SetupError):
                c.prepare(self.mw, self.carbon, output, self.cache, self.source, run=self.runner)
        self.assertEqual(self.calls, [])
        self.assertFalse(self.cache.exists())

    out_text = None

    def setup_check(self):
        args = SimpleNamespace(work=str(self.root / 'work'), dest=str(self.root / 'Applications'), events=True)
        prepare = c.prepare
        with mock.patch.dict(os.environ, {'NFSMW_SETUP_HOME': str(self.root / 'setup')}), \
             mock.patch.object(b, 'ROOT', self.source), \
             mock.patch.object(c, 'prepare', side_effect=lambda *a, **k: prepare(*a, run=self.runner, **k)), \
             mock.patch.object(b, 'transactional_install') as install, redirect_stdout(self.out_text or io.StringIO()):
            result = w.execute(w.select('mw', 'combined', 'check'), w.Sources(self.mw, self.carbon), args)
            install.assert_not_called()
        return result

    def test_check_reports_named_steps_with_progress(self):
        # Without step events the window shows one static line for minutes (fails on the old code).
        def events(first):
            self.out_text = io.StringIO()
            self.setup_check()
            return [json.loads(l) for l in self.out_text.getvalue().splitlines() if l.startswith('{')]
        rows = events(True)
        steps = [(r['id'], r['done']) for r in rows if r['ev'] == 'progress' and r['done'] < r['total']]
        titles = [r['title'] for r in rows if r['ev'] == 'stage']
        self.assertEqual(titles[1:], ['Building the joined world', 'Joining gameplay', 'Drawing the map',
                                      'Verifying the world', 'Copying game files'])
        self.assertEqual([d for _, d in steps], [0, 1, 2, 3, 4])
        self.assertTrue(all(r['id'] == 'pc' and r['total'] == c.STEPS for r in rows if r['ev'] == 'progress' and r['done'] < r['total']))
        self.assertEqual(rows[-1]['done'], rows[-1]['total'])
        shutil.rmtree(self.root / 'work/stage/data/combined')
        hit = events(False)
        self.assertEqual([r['title'] for r in hit if r['ev'] == 'stage'][1:], ['Using the saved world'])
        self.assertEqual(self.calls.count('c1_world.py'), 1)

    def test_combined_space_is_charged_before_claim(self):
        required = c.required_bytes(self.mw, self.carbon)
        with mock.patch.object(b, 'free_bytes', return_value=required - 1), \
             mock.patch.object(b, 'volume_name', return_value='fixture'), \
             mock.patch.object(b, 'claim') as claim:
            with self.assertRaisesRegex(b.SetupError, 'Not enough space'):
                self.setup_check()
            claim.assert_not_called()
        self.assertEqual(self.calls, [])

    def test_setup_check_prepares_both_folders_and_reuses(self):
        self.assertEqual(self.setup_check(), 0)
        self.assertEqual(self.setup_check(), 0)
        self.assertEqual(self.calls.count('c1_world.py'), 1)
        staged = self.root / 'work/stage/data/combined'
        self.assertTrue(all((staged / p).is_file() for p in c.REQUIRED))
        self.assertFalse((self.root / 'setup/data').exists())
        self.assertFalse((self.root / 'Applications').exists())

    def test_setup_truncated_stream_fails_before_claim(self):
        (self.mw / 'TRACKS/STREAML2RA.BUN').write_bytes(bytes(15))
        with mock.patch.object(b, 'claim', wraps=b.claim) as claim:
            with self.assertRaisesRegex(b.SetupError, 'section outside stream'):
                self.setup_check()
            claim.assert_not_called()
        self.assertFalse((self.root / 'work').exists())
        self.assertFalse((self.root / 'setup').exists())
        self.assertEqual(self.calls, [])
        # Skip only the length check. The extent mutation then reaches staging.
        unchecked = c.INPUT_CHECK.replace("    index.validate", "    # index.validate")
        self.assertNotEqual(unchecked, c.INPUT_CHECK)
        with mock.patch.object(c, 'INPUT_CHECK', unchecked):
            self.assertEqual(self.setup_check(), 0)
        self.assertTrue((self.root / 'work/stage/data/combined').is_dir())
        self.assertEqual(len([name for name in self.calls if name.endswith('.py')]), 4)


sys.path.insert(0, str(ROOT / 'tools_snapshot/worldmerge'))
import c1_world
import c3_link
from formats import FormatError
import gameplay as g
from test_gameplay import check_memberships, field_value, place_triggers


class ShiftRefusalTests(unittest.TestCase):
    def test_missing_bridge_approach_refuses_before_unpacking(self):
        decoded = SimpleNamespace(number=366, instances=bytes(23 * 96))
        inventory = {366: [SimpleNamespace(kind=c1_world.SCENE)]}
        with mock.patch.object(c3_link, 'inventory', return_value=inventory), \
             mock.patch.object(c1_world, 'scene_data', return_value=decoded), \
             mock.patch.object(c3_link, 'leg_cut', side_effect=struct.error('truncated bridge row')) as parse:
            with self.assertRaisesRegex(FormatError, 'bridge approach instance missing.*world shift'):
                c3_link.check_delta(None, None, None, None)
            parse.assert_not_called()
            decoded.instances += bytes(96)
            with self.assertRaisesRegex(struct.error, 'truncated bridge row'):
                c3_link.check_delta(None, None, None, None)
            parse.assert_called_once_with(inventory, bytes(96))


PREPARED = os.environ.get('NFS_COMBINED_PREPARED')
REFERENCE = os.environ.get('NFS_COMBINED_REFERENCE')


@unittest.skipUnless(PREPARED and REFERENCE, 'set NFS_COMBINED_PREPARED and NFS_COMBINED_REFERENCE for P0 proof')
class PrivateProofTests(unittest.TestCase):
    def setUp(self):
        self.prepared = Path(PREPARED)
        self.reference = Path(REFERENCE)

    def test_p0_file_hashes(self):
        def hashes(root):
            return {p.relative_to(root).as_posix(): b.sha_file(p) for p in root.rglob('*')
                    if p.is_file() and p != root / c.MARKER}
        actual, expected = hashes(self.prepared), hashes(self.reference)
        overlays = ("TRACKS/L5RA/TrackMaps.bin", "TRACKS/L2RA/TrackMaps.bin")
        self.assertEqual(actual[overlays[0]], actual[overlays[1]])
        for path in overlays:
            actual.pop(path)
            expected.pop(path, None)
        self.assertEqual(set(actual), set(expected))
        self.assertEqual(len(expected), 11)
        proof, old_proof = (json.loads((root / 'proof.json').read_text())
                            for root in (self.prepared, self.reference))
        self.assertEqual(proof.pop('converter'), c1_world.converter_stamp())
        old_proof.pop('converter')
        self.assertEqual(proof, old_proof)
        del actual['proof.json'], expected['proof.json']

        def check(got):
            self.assertEqual({name for name in expected if got[name] != expected[name]}, set())

        check(actual)
        # Damage one byte of a real output in a temporary copy.
        name = 'GLOBAL/gameplay.bin'
        with tempfile.TemporaryDirectory(prefix='combined-hash-') as folder:
            path = Path(folder) / 'gameplay.bin'
            raw = (self.prepared / name).read_bytes()
            path.write_bytes(raw[:-1] + bytes([raw[-1] ^ 1]))
            broken = dict(actual, **{name: b.sha_file(path)})
        with self.assertRaisesRegex(AssertionError, 'gameplay.bin'):
            check(broken)
        print('P0 SHA-256: 10/10 assets and calibration, corrupt control 9/10; proof differs only in converter stamp')

    def test_gameplay_triggers_and_premises_with_broken_conversions(self):
        mw = (g.DEFAULT_MW.parent / 'GLOBAL/GAMEPLAY.BIN').read_bytes()
        carbon = (g.DEFAULT_CARBON.parent / 'GLOBAL/gameplay.bin').read_bytes()
        source = g.Pack(mw).core(False)
        stock = g.Pack(carbon).core(True)
        out = self.prepared / 'GLOBAL/gameplay.bin'
        actual = g.Pack(out.read_bytes()).core(True)
        shift = g.world_shift(out)
        self.assertEqual(shift, (-1728., -5056.))

        def positions(core):
            matches = 0
            for _, before in source.triggers():
                after = core.collections[before.key]
                x, y, z = struct.unpack('<3f', next(f[3] for f in before.fields if f[0] == g.POSITION))
                want = struct.pack('<3f', x + shift[0], y + shift[1], z)
                matches += next(f[3] for f in after.fields if f[0] == g.POSITION) == want
            return matches

        unshifted = g.Pack(g.convert(mw, carbon, (0., 0.))[0]).core(True)
        self.assertEqual(len(source.triggers()), 54)
        self.assertEqual((positions(actual), positions(unshifted)), (54, 0))

        expected = place_triggers(source)

        def premises(core):
            matched = set()
            for item in core.collections.values():
                if item.key in stock.collections or item.parent not in (0x874B96D6, 0xB7F31748):
                    continue
                trigger, = struct.unpack('<I', field_value(core, item, 0xD5DFD829))
                template, _ = expected[trigger]
                self.assertNotIn(trigger, matched)
                self.assertEqual(item.parent, 0xB7F31748 if template == 0x73049919 else 0x874B96D6)
                self.assertEqual(field_value(core, item, 0x3E9156CA), bytes(4))
                matched.add(trigger)
            return Counter(expected[key][0] for key in matched)

        with mock.patch.object(g, 'place_premises', return_value=[]):
            no_premises = g.Pack(g.convert(mw, carbon, shift)[0]).core(True)
        self.assertEqual(premises(actual), {0x326427BB: 4, 0x4698966B: 8, 0x73049919: 3})
        self.assertEqual(premises(no_premises), {})
        check_memberships(source, stock, actual)
        print('Rockport: 54/54 shifted triggers vs 0/54; 4 houses + 8 shops + 3 lots vs 0/15')

    def test_p0_wrong_shift_is_a_clean_refusal(self):
        with tempfile.TemporaryDirectory(prefix='combined-shift-') as folder:
            root = Path(folder) / 'reference'
            root.mkdir()
            for name in ('TRACKS', 'GLOBAL'):
                (root / name).symlink_to((self.reference / name).resolve(), target_is_directory=True)
            with self.assertRaisesRegex(FormatError, 'bridge approach instance missing.*world shift'):
                c1_world.check(root, shift=(0, 8192), street_lamps=True)
        print('P0 wrong shift: FormatError before unpacking the missing bridge instance')


if __name__ == '__main__':
    unittest.main(verbosity=2)

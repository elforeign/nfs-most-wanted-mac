"""Standalone import lifecycle proof using generated assets and test-only policy.

Issue #24 first list with no catalog: 0/1 silent before, 1/1 after.
Issue #24 cache entry present at publish: old engine 0/2 (EACCES on the
sealed-stage rename, the reported message), fixed engine 2/2 (reuse or quarantine).
Issue #24 on macOS 15 (OlderKernelLifecycle, the older kernel's directory rename
rule): 4.10.0 engine 51 of 54 fail, 50 with the reported EACCES '.txn-' -> 'c-';
the engine that unseals only for the rename passes 54/54.
Original baseline: the public engine API test fails (1 failure, 0 errors)
because no standalone transaction engine exists. No test reads repository history.
Good: 45 lifecycle/API tests; real PC/X360 selected-range dry runs write seven
outputs each without activation. Broken: --mutant-cache and --mutant-source
each fail their regression (1 failure, 0 errors). Four transaction fault classes
preserve pointer bytes and source hashes; sources edited by a fault remain at
the externally edited bytes until the harness restores them. --assets exits 3
without local inputs. Test-only approvals never enter the production package.
Parent-swap regression: vulnerable path-open copy fails 1/1 (source tree changed);
descriptor-relative copy passes 1/1, preserving all source hashes.
Retained-cache policy-revision bypass fails 1/1; checking the current pinned
policy digest and revision before cache reuse passes the same regression.
The harness runs the real packaged loader and writes the installed digest into
a copy of the catalog module. Pinning raw catalog bytes (approval hash cycle):
45 run, 3 failures, 32 errors; pinning with the digest neutral: 45 OK.
With only that fix applied, the earlier engine fails three checks (45 run,
2 failures, 1 error): a link planted at the stage 'outputs' redirects seven
real converter writes into a player folder, and an external disable or
deselection landing after the state read is undone. Fixed engine: 45 OK.
Carbon Xbox 360 logical export without audio: donor imports 0/1 -> 1/1.
Oversized console audio reaches the resource reader 2/2 -> 0/2 (file and set).
Retail console audio preflight at 2 MiB: 0/6 pass (350Z: 2,917,462 bytes).
At 4 MiB: 6/6 pass. The 4,194,305-byte set fails before payload read.
"""
import copy
from contextlib import contextmanager
import errno
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import stat
import sys
import threading
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / 'tools'), str(Path(__file__).resolve().parent)]
from setup_kit import car_catalog as catalog, car_convert as converter, car_sources as sources
from setup_kit import car_audio_pack
if importlib.util.find_spec('setup_kit.car_import') is not None:
    from setup_kit import car_import as ci
else:
    ci = None  # Running PublicAPI alone preserves the original failing control.
import test_car_platform_conversion as platform_fixture
import test_car_sources as source_fixture
import test_car_convert as pc_fixture


def force_remove(path):
    if not path.exists():
        return
    for base, dirs, _ in os.walk(path, followlinks=False):
        os.chmod(base, 0o700)
        for name in dirs:
            if not (Path(base) / name).is_symlink():
                os.chmod(Path(base) / name, 0o700)
    shutil.rmtree(path)


def spec(folder='SYNTH', slot=11):
    return dict(slot=slot, folder=folder, display=dict(name='Synthetic car', manufacturer='Synthetic maker'),
                bindings=dict(folder=folder, pvehicle=folder, frontend=folder + '_FE', ecar=folder + '_EC'),
                donors=dict(model='DONOR', price='DONOR'),
                parts=[dict(type=0, keys=['STOCK_BODY', 'ALTERNATE_BODY']), dict(type=4, keys=['STOCK_WHEEL'])])


def tree_hash(root):
    return {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in root.rglob('*') if p.is_file()}


class PublicAPI(unittest.TestCase):
    def test_standalone_engine_exists(self):
        self.assertIsNotNone(importlib.util.find_spec('setup_kit.car_import'),
                             'standalone car transaction engine is missing')
        for name in ('check', 'plan', 'import_cars', 'list_cars', 'remove', 'disable', 'restore', 'reimport'):
            self.assertTrue(callable(getattr(ci.CarImporter, name, None)), name)


class Lifecycle(unittest.TestCase):
    def setUp(self):
        self.assets = platform_fixture.PlatformConversion('runTest')
        self.assets.setUp()
        self.addCleanup(self.assets.doCleanups)
        self.addCleanup(force_remove, self.assets.root)
        self.root = self.assets.root
        self.carbon = self.root / 'pc'
        self.x360 = self.root / 'x360'
        self.x360_files = self.x360 / 'FILES'
        self.x360_files.mkdir()
        for name in ('CARS', 'GLOBAL'):
            (self.x360 / name).rename(self.x360_files / name)
        self.mw = self.root / 'mw'
        self.car = spec()
        self.alternative = copy.deepcopy(self.car)
        self.alternative['parts'][0]['keys'].reverse()
        pe, xex = source_fixture.fake_pe(), source_fixture.fake_xex()
        pc_files = {p.relative_to(self.carbon).as_posix().upper(): p.read_bytes()
                    for p in self.carbon.rglob('*') if p.is_file()}
        self.fingerprints = self.root / 'fingerprints.json'
        self.fingerprints.write_text(json.dumps(dict(schema=1, releases=[
            source_fixture.release('pc', pe, pc_files),
            source_fixture.release('x360', xex, self.assets.files)])))
        self.addCleanup(mock.patch.stopall)
        mock.patch.object(sources, 'MANIFEST', self.fingerprints).start()
        # The real packaged loader runs. Installing a policy writes its digest
        # into a copy of the catalog module, exactly as the release step does,
        # so the converter pins see the installed bytes.
        self.installed = self.root / 'package/car_catalog.py'
        self.installed.parent.mkdir()
        self.installed.write_bytes(Path(catalog.__file__).read_bytes())
        mock.patch.object(catalog, '__file__', str(self.installed)).start()
        mock.patch.object(catalog, 'POLICY_PATH', self.root / 'test-policy.json').start()
        mock.patch.object(catalog, 'PACKAGED_POLICY_SHA256', None).start()
        self.policy = None
        self.engine = ci.CarImporter(self.root / 'catalog', self.root / 'work', margin_bytes=4096)
        self.policy_doc = dict(schema=1, revision=1,
            slots=[dict(slot=s, identity=None, variants=[]) for s in range(catalog.SLOT_COUNT)])
        # Approval injection exists only here: review generated, deterministic
        # rows, then pin canonical policy bytes through the ordinary loader.
        for source, car in ((self.carbon, self.car), (self.x360, self.car), (self.carbon, self.alternative)):
            row = self.engine.plan(source, mw_pc=self.mw, cars=[car], measure=True)['cars'][0]['contract']
            self.approve(row)
        self.save_policy()
        self.before_sources = self.snapshot()

    def approve(self, row):
        slot = self.policy_doc['slots'][row['slot']]
        slot['identity'] = row['identity']
        variant = dict(contract=catalog.contract_hash(row), compatibility=catalog.slot_compatibility(row))
        if variant not in slot['variants']:
            slot['variants'].append(variant)

    def save_policy(self):
        path = self.root / 'test-policy.json'
        path.write_bytes(catalog.encoded(self.policy_doc))
        self.policy = catalog.load_policy(path, catalog.digest(self.policy_doc))

    @property
    def policy(self):
        return self._policy

    @policy.setter
    def policy(self, value):
        self._policy = value
        catalog.PACKAGED_POLICY_SHA256 = None if value is None else value.sha256
        line = 'PACKAGED_POLICY_SHA256 = ' + ('None' if value is None else repr(value.sha256))
        text = self.installed.read_text()
        self.installed.write_text(re.sub(r'(?m)^PACKAGED_POLICY_SHA256 = .*$', line, text, count=1))

    def snapshot(self):
        return {name: tree_hash(self.root / name) for name in ('pc', 'mw', 'x360')}

    def run_import(self, source=None, car=None, **kwargs):
        return self.engine.import_cars(source or self.carbon, mw_pc=self.mw,
                                       cars=[car or self.car], **kwargs)

    def pointer(self):
        return (self.engine.root / 'current.json').read_bytes()

    def ready(self):
        result = catalog.verify_current(self.engine.root, policy=self.policy)
        self.assertFalse(result.error)
        return result

    def cache(self):
        return next(self.engine.work.glob('c-*'))

    def test_issue24_first_list_has_no_catalog_error(self):
        listed = self.engine.list_cars()
        self.assertEqual((listed['generation'], listed['selection'], listed['error']), ('', [], ''))
        self.assertEqual(listed['cars'], catalog.reservations())

    def test_check_keeps_source_roles_and_never_approves_output(self):
        optional = self.root / 'optional-mw-x360'
        optional.mkdir()
        result = self.engine.check(self.carbon, mw_pc=self.mw, mw_x360=optional, cars=[self.car])
        self.assertEqual(result['inputs']['carbon']['platform'], 'pc')
        self.assertTrue(result['inputs']['mw_pc']['required'])
        self.assertFalse(result['inputs']['mw_x360']['used'])
        self.assertFalse(result['output_verified'])
        self.assertEqual(self.before_sources, self.snapshot())
        self.assertFalse((self.engine.root / 'current.json').exists())

    def test_unmeasured_plan_reports_unknown_without_running_writer(self):
        with mock.patch.object(converter, 'convert', side_effect=AssertionError('unexpected conversion')):
            result = self.engine.plan(self.carbon, mw_pc=self.mw, cars=[self.car])
        self.assertFalse(result['measured'])
        self.assertIsNone(result['volumes'][0]['output_bytes'])
        self.assertIsNone(result['volumes'][0]['required_bytes'])
        self.assertGreater(result['volumes'][0]['extraction_bytes'], 0)

    def test_measured_plan_has_contract_and_per_volume_receipt_without_activation(self):
        result = self.engine.plan(self.carbon, mw_pc=self.mw, cars=[self.car], measure=True)
        self.assertTrue(result['approved'])
        self.assertFalse((self.engine.root / 'current.json').exists())
        volume = result['volumes'][0]
        for key in ('extraction_bytes', 'staging_bytes', 'output_bytes', 'margin_bytes'):
            self.assertGreater(volume[key], 0, key)
        self.assertEqual(volume['retention_bytes'], 0)
        self.assertFalse(list(self.engine.work.glob('.txn-*')))
        self.assertEqual(volume['required_bytes'], sum(volume[k] for k in
            ('extraction_bytes', 'staging_bytes', 'output_bytes', 'margin_bytes')))
        receipt = result['receipt']
        self.assertGreater(receipt['seconds'], 0)
        self.assertGreater(receipt['volumes'][0]['peak_bytes'], receipt['volumes'][0]['initial_bytes'])
        self.assertFalse(receipt['measurement_errors'])

    def test_independent_import_and_identical_reimport_reuse_verified_output(self):
        with mock.patch.object(converter, 'convert', wraps=converter.convert) as writer:
            first = self.run_import()
            pointer = self.pointer()
            second = self.run_import()
        self.assertEqual(writer.call_count, 1)
        self.assertEqual((first['reused'], second['reused']), (0, 1))
        self.assertEqual(pointer, self.pointer())
        self.assertEqual(first['pointer'], second['pointer'])
        verified = self.ready()
        self.assertEqual([r['id'] for r in verified.selected], [95])
        self.assertEqual(len(verified.catalog['cars']), 90)
        self.assertEqual(self.before_sources, self.snapshot())

    def _entry_appears_before_publish(self, corrupt):
        # Issue #24: the cache entry exists by the time the sealed stage is
        # renamed onto it; macOS refuses that rename with EACCES.
        first = self.run_import()
        entry = self.cache()
        saved = self.root / 'saved-entry'
        shutil.copytree(entry, saved)
        self.engine.remove([11])
        force_remove(entry)
        if corrupt:
            os.chmod(saved / 'outputs', 0o700)
            os.chmod(saved / 'outputs/GEOMETRY.BIN', 0o600)
            (saved / 'outputs/GEOMETRY.BIN').write_bytes(b'corrupt cache')
        original = ci.CarImporter._finish_preparations

        def racing(engine, *args, **kwargs):
            shutil.copytree(saved, entry)
            return original(engine, *args, **kwargs)
        with mock.patch.object(ci.CarImporter, '_finish_preparations', racing):
            result = self.run_import()
        force_remove(saved)
        self.assertEqual(result['pointer'], first['pointer'])
        self.ready()
        return list(self.engine.work.glob('.rejected-*'))

    def test_issue24_existing_verified_entry_is_reused_at_publish(self):
        self.assertEqual(self._entry_appears_before_publish(corrupt=False), [])

    def test_issue24_existing_rejected_entry_is_quarantined_at_publish(self):
        rejected = self._entry_appears_before_publish(corrupt=True)
        self.assertEqual(len(rejected), 1)
        self.assertEqual((rejected[0] / 'outputs/GEOMETRY.BIN').read_bytes(), b'corrupt cache')

    def test_x360_full_entry_uses_only_selected_logical_ranges(self):
        physical = source_fixture.archive_files(source_fixture.fake_xex(), self.assets.files)
        # Unselected padding must never appear in extraction or its receipt.
        physical['NFS/UNSELECTED.BIN'] = b'not a selected logical range' * 200
        iso = self.root / 'carbon.iso'
        iso.write_bytes(source_fixture.tiny_iso(physical))
        before = catalog.fingerprint(iso)
        with mock.patch.object(converter, 'convert_x360', wraps=converter.convert_x360) as writer:
            first = self.run_import(iso)
            second = self.run_import(iso)
        self.assertEqual(writer.call_count, 1)
        self.assertEqual(second['reused'], 1)
        row = self.ready().selected[0]
        self.assertEqual(row['origin']['platform'], 'x360')
        self.assertEqual(sum(p['size'] for p in row['inputs']['source'].values()),
                         sum(len(v) for v in self.assets.files.values()))
        self.assertEqual(catalog.fingerprint(iso), before)
        self.assertEqual(first['pointer'], second['pointer'])

    def test_x360_audio_less_export_imports_with_donor_sound(self):
        pin = catalog.fingerprint(self.x360_files / 'GLOBAL/ATTRIBUTES.BIN')['sha256']
        with mock.patch.object(car_audio_pack, 'X360_ATTRIBUTES', pin), \
                mock.patch.object(car_audio_pack, 'x360_resource_paths',
                                  return_value=['SOUND/ENGINE/FIXTURE.ABK']):
            checked = self.engine.check(self.x360, mw_pc=self.mw, cars=[self.car])
            selected = sources.path_hash('CARS/' + self.car['folder'])
            self.assertIn((selected, 'importable'),
                          {(r['car_hash'], r['status']) for r in checked['recognition']['cars']})
            self.run_import(self.x360)
        row = self.ready().selected[0]
        self.assertEqual(row['donors']['model'], self.car['donors']['model'])
        self.assertNotIn('AUDIO.BIN', row['outputs'])

    def test_x360_retail_audio_sets_fit_preflight(self):
        # Logical resource sizes from the retail Carbon Xbox 360 ZDIR.
        muscle = (143642, 162860, 180614, 183032, 194760, 310089, 310089, 391021, 391021)
        cases = {
            '350Z': (54672, 58193, 89175, 99794, 132372, 137516, 137516, 159600,
                     159876, 279069, 279069, 286414, 286414, 378891, 378891),
            'IMPREZAWRXSTI': (39808, 66508, 68032, 73108, 101648, 121152,
                             293145, 293145, 298247, 298247, 326188, 337780),
            'CHALLENGER71': muscle,
            'CHARGER69': muscle,
            'CUDA': muscle,
            'VIPER': (86712, 103528, 142384, 265876, 271064, 309869, 309869, 353269, 353269),
        }
        for car, sizes in cases.items():
            with self.subTest(car=car, total=sum(sizes)):
                pins = {f'SOUND/ENGINE/FIXTURE{i}': dict(size=size) for i, size in enumerate(sizes)}
                logical = {sources.path_hash(name): ('fixture', 0, pin['size']) for name, pin in pins.items()}
                with mock.patch.object(car_audio_pack, 'x360_resource_paths', return_value=list(pins)), \
                        mock.patch.object(converter, '_x360_audio_pins', return_value=pins):
                    self.assertEqual(converter.x360_audio_inputs(b'', car, logical), pins)

    def test_x360_archive_audio_limits_before_reading(self):
        attr = catalog.fingerprint(self.x360_files / 'GLOBAL/ATTRIBUTES.BIN')['sha256']
        # Each resource in the total-size control fits the 512 KiB file limit.
        for sizes, message in (([6666, 6666, 6666, 6666, 524289], 'file size limit'),
                               ([524288] * 8 + [1], 'total size limit')):
            with self.subTest(sizes=sizes):
                paths = [f'SOUND/ENGINE/FIXTURE{i}.ABK' for i in range(len(sizes))]
                files = self.assets.files | dict(zip(paths, map(bytes, sizes)))
                physical = source_fixture.archive_files(source_fixture.fake_xex(), files)
                archive = self.root / 'oversized.iso'
                archive.write_bytes(source_fixture.tiny_iso(physical))
                read = ci._logical

                def watch(reader, entry, **kwargs):
                    self.assertNotIn(entry[2], sizes, 'oversized audio set reached the resource reader')
                    return read(reader, entry, **kwargs)

                with mock.patch.object(car_audio_pack, 'X360_ATTRIBUTES', attr), \
                        mock.patch.object(car_audio_pack, 'x360_resource_paths', return_value=paths), \
                        mock.patch.object(ci, '_logical', side_effect=watch):
                    with self.assertRaisesRegex(ValueError, message):
                        self.run_import(archive)

    def test_x360_audio_partial_and_changed_exports_fail_before_staging(self):
        name = 'SOUND/ENGINE/FIXTURE.ABK'
        expected = b'approved resource'
        pins = {name: dict(size=len(expected), sha256=hashlib.sha256(expected).hexdigest())}
        audio = self.x360 / name
        audio.parent.mkdir(parents=True)
        attr = catalog.fingerprint(self.x360_files / 'GLOBAL/ATTRIBUTES.BIN')['sha256']
        read = ci._logical

        def watch(reader, entry, **kwargs):
            self.assertIsNone(kwargs.get('stage'), 'invalid audio reached staging')
            return read(reader, entry, **kwargs)

        with mock.patch.object(car_audio_pack, 'X360_ATTRIBUTES', attr), \
                mock.patch.object(converter, '_x360_audio_pins', return_value=pins), \
                mock.patch.object(ci, '_logical', side_effect=watch), \
                mock.patch.object(self.engine, '_convert') as convert:
            audio.with_name('OTHER.ABK').write_bytes(expected)
            with mock.patch.object(car_audio_pack, 'x360_resource_paths', return_value=[name]):
                with self.assertRaisesRegex(ValueError, 'Incomplete console engine audio'):
                    self.run_import(self.x360)
                audio.write_bytes(b'x' * len(expected))
                with self.assertRaisesRegex(ValueError, 'does not match the approved file'):
                    self.run_import(self.x360)
            convert.assert_not_called()
        self.assertFalse((self.engine.root / 'current.json').exists())
        self.assertFalse(list(self.engine.work.glob('c-*')))

    def test_missing_pack_restore_needs_neither_source_nor_cache(self):
        first = self.run_import()
        row = self.ready().selected[0]
        signature = catalog.slot_compatibility(row)
        self.engine.remove([11])
        self.assertEqual(self.ready().selected, ())
        self.engine.disable()
        force_remove(self.engine.work)
        with mock.patch.object(sources, 'recognise', side_effect=AssertionError('media read during restoration')):
            with mock.patch.object(sources, '_source', side_effect=AssertionError('media read during restoration')):
                restored = self.engine.restore(first['pointer']['generation'], required={11: signature})
        self.assertEqual(restored['pointer'], first['pointer'])
        self.assertEqual([r['id'] for r in self.ready().selected], [95])
        self.assertEqual(self.before_sources, self.snapshot())

    def test_remove_and_reimport_keep_sparse_ids_and_retained_generation(self):
        first = self.run_import()
        self.engine.remove([11])
        self.assertEqual(self.ready().selected, ())
        self.assertEqual(self.ready().catalog['cars'][11]['id'], 95)
        self.assertTrue((self.engine.root / first['pointer']['generation']).is_dir())
        again = self.run_import()
        self.assertEqual(again['pointer'], first['pointer'])
        self.assertEqual(again['reused'], 1)
        listed = self.engine.list_cars()
        self.assertEqual(listed['selection'], [11])
        self.assertEqual(len(listed['generations']), 1)

    def test_restore_rejects_incompatible_or_missing_required_pack(self):
        first = self.run_import()
        self.engine.disable()
        pointer = self.pointer()
        for required in ({11: '0' * 64}, {0: '0' * 64}, {True: '0' * 64}):
            with self.subTest(required=required), self.assertRaises(ci.ImportError):
                self.engine.restore(first['pointer']['generation'], required=required)
            self.assertEqual(self.pointer(), pointer)

    def test_incompatible_approved_revision_preserves_existing_selection(self):
        self.run_import()
        pointer = self.pointer()
        with self.assertRaisesRegex(ci.ImportError, 'incompatible revision'):
            self.run_import(car=self.alternative)
        self.assertEqual(self.pointer(), pointer)
        self.assertEqual(self.before_sources, self.snapshot())

    def test_new_approval_revision_cannot_reuse_old_contract_or_pointer(self):
        self.run_import()
        pointer = self.pointer()
        old_cache = self.cache()
        old_identity = json.loads((old_cache / 'receipt.json').read_bytes())['identity']
        self.policy_doc['revision'] += 1
        self.save_policy()
        with self.assertRaises(ci.CacheError):
            self.engine._cached(old_cache, old_identity, self.policy)
        with self.assertRaisesRegex(ci.ImportError, 'current catalog is unavailable'):
            self.run_import()
        self.assertEqual(self.pointer(), pointer)
        self.engine.disable()
        with mock.patch.object(converter, 'convert', wraps=converter.convert) as writer:
            self.run_import()
        self.assertEqual(writer.call_count, 1)

    def test_retained_pack_can_use_prior_policy_receipt(self):
        for revision, name in ((4, 'PRE_AUDIO_POLICY_SHA256'), (5, 'PC_AUDIO_POLICY_SHA256'),
                               (6, 'X360_AUDIO_POLICY_SHA256'), (7, 'AUDIO_V7_POLICY_SHA256'),
                               (5, 'CPF1_POLICY_SHA256'), (6, 'CPF2_POLICY_SHA256'),
                               (7, 'CPF3_POLICY_SHA256'), (8, 'PRE_RETAIL_ATTRIBUTES_POLICY_SHA256'),
                               (9, 'RETAIL_ATTRIBUTES_POLICY_SHA256'), (9, 'PS_PERFORMANCE_POLICY_SHA256'),
                               (11, 'PRE_UC_PERFORMANCE_POLICY_SHA256'),
                               (12, 'PRE_SIBLING_PERFORMANCE_POLICY_SHA256'),
                               (13, 'PRE_CACHE_PUBLISH_POLICY_SHA256'),
                               (18, 'PRE_STOCK_PLAYER_AUDIO_POLICY_SHA256'),
                               (26, 'PRE_UC_BRAKE_POLICY_SHA256'),
                               (27, 'PRE_PROSTREET_SWTN_POLICY_SHA256'),
                               (28, 'PRE_PROSTREET_SHIFT_POLICY_SHA256'),
                               (29, 'PRE_PROSTREET_RETAIL_ATTRIBUTES_POLICY_SHA256'),
                               (30, 'PRE_SIBLING_DRIVETRAIN_POLICY_SHA256'),
                               (31, 'PRE_CAR_FAILURE_LOG_POLICY_SHA256'),
                               (32, 'PRE_PROSTREET_UPGRADE_AUDIO_POLICY_SHA256'),
                               (33, 'PRE_CARBON_X360_ROSTER_POLICY_SHA256'),
                               (34, 'PRE_PROSTREET_F1_AUDIO_POLICY_SHA256'),
                               (35, 'PRE_UC_COLLISION_POLICY_SHA256'),
                               (37, 'PRE_COMBINED_CAR_REFRESH_POLICY_SHA256'),
                               (38, 'PRE_SHARED_MW_POLICY_SHA256')):
            with self.subTest(revision=revision):
                self.policy_doc['revision'] = revision
                self.save_policy()
                with mock.patch.object(catalog, name, self.policy.sha256):
                    self.run_import()
                    row = self.ready().selected[0]
                    self.policy_doc['revision'] = 14
                    self.save_policy()
                    entry = self.engine._retained_input(row, self.policy)
                    identity = json.loads((entry / 'receipt.json').read_bytes())['identity']
                    with self.assertRaisesRegex(ci.CacheError, 'cache approval revision is stale'):
                        self.engine._cached(entry, identity, self.policy)
                    self.engine.disable()
                    force_remove(entry)

    def test_unapproved_default_never_activates_or_accepts_approval_argument(self):
        self.policy = None
        with self.assertRaises(catalog.CatalogError):
            self.run_import()
        with self.assertRaises(TypeError):
            ci.CarImporter(self.root / 'other', self.root / 'other-work', policy=object())
        self.assertFalse((self.engine.root / 'current.json').exists())
        result = self.engine.plan(self.carbon, mw_pc=self.mw, cars=[self.car], measure=True)
        self.assertFalse(result['approved'])
        self.assertFalse((self.engine.root / 'current.json').exists())

    def test_cancel_at_every_publication_boundary_keeps_pointer_and_sources(self):
        self.run_import()
        self.engine.remove([11])
        pointer = self.pointer()
        for phase in ('publishing', 'inputs_verified', 'generation_verified', 'pointer_ready', 'before_publish'):
            flag = threading.Event()

            def progress(event):
                if event['phase'] == phase:
                    flag.set()

            with self.subTest(phase=phase), self.assertRaises(ci.Cancelled):
                self.run_import(cancel=flag.is_set, progress=progress)
            self.assertEqual(self.pointer(), pointer)
            self.assertEqual(self.before_sources, self.snapshot())
        self.assertEqual(self.run_import()['reused'], 1)

    def test_disk_full_during_extraction_preserves_pointer_and_sources(self):
        self.run_import(self.x360)
        pointer = self.pointer()
        original = ci._range

        def full(*args, **kwargs):
            if kwargs.get('target') is not None:
                raise OSError(errno.ENOSPC, 'synthetic disk full')
            return original(*args, **kwargs)

        with mock.patch.object(ci, '_range', side_effect=full), self.assertRaises(OSError) as failure:
            self.run_import()
        self.assertEqual(failure.exception.errno, errno.ENOSPC)
        self.assertIn('receipt', vars(failure.exception))
        self.assertEqual(self.pointer(), pointer)
        self.assertEqual(self.before_sources, self.snapshot())
        self.run_import()

    def test_source_changed_after_preparation_rejects_activation(self):
        self.run_import()
        self.engine.remove([11])
        pointer = self.pointer()
        path = self.carbon / 'CARS/SYNTH/GEOMETRY.BIN'
        data = path.read_bytes()

        def change(event):
            if event['phase'] == 'publishing':
                path.write_bytes(data + b'external edit')

        try:
            with self.assertRaisesRegex(ci.ImportError, 'source changed'):
                self.run_import(progress=change)
            self.assertEqual(path.read_bytes(), data + b'external edit')
            self.assertEqual(self.pointer(), pointer)
        finally:
            path.write_bytes(data)
        self.assertEqual(self.before_sources, self.snapshot())

    def test_failed_atomic_publication_keeps_pointer_sources_and_retry(self):
        self.run_import()
        self.engine.remove([11])
        pointer = self.pointer()
        original = catalog.os.replace

        def fail_current(src, dst, *args, **kwargs):
            if dst == 'current.json':
                raise OSError(errno.EIO, 'synthetic publication failure')
            return original(src, dst, *args, **kwargs)

        with mock.patch.object(catalog.os, 'replace', side_effect=fail_current), self.assertRaises(OSError):
            self.run_import()
        self.assertEqual(self.pointer(), pointer)
        self.assertEqual(self.before_sources, self.snapshot())
        self.run_import()

    def test_interruption_cleans_unselected_stage_then_retry_completes(self):
        """An interruption leaves one new stage at c4b98837 and zero with cleanup."""
        self.run_import(self.x360)
        pointer = self.pointer()
        previous_stages = set(self.engine.work.glob('.txn-*'))

        def interrupt(event):
            if event['phase'] == 'converted':
                raise KeyboardInterrupt('synthetic interruption')

        with self.assertRaises(KeyboardInterrupt):
            self.run_import(progress=interrupt)
        self.assertEqual(self.pointer(), pointer)
        self.assertEqual(set(self.engine.work.glob('.txn-*')), previous_stages)
        self.assertEqual(self.before_sources, self.snapshot())
        self.assertEqual(self.run_import()['reused'], 0)
        self.assertEqual([r['id'] for r in self.ready().selected], [95])

    def test_snapshot_space_checked_before_extraction(self):
        """c4b98837 starts extraction with zero free bytes. The fixed engine starts none."""
        self.run_import(self.x360)
        pointer = self.pointer()
        with mock.patch.object(ci.shutil, 'disk_usage', return_value=shutil._ntuple_diskusage(1, 1, 0)), \
             mock.patch.object(ci, '_range', wraps=ci._range) as read:
            with self.assertRaisesRegex(ci.ImportError, 'not enough free disk space'):
                self.run_import()
        self.assertFalse(any(call.kwargs.get('target') for call in read.call_args_list))
        self.assertFalse(list(self.engine.work.glob('.txn-*')))
        self.assertEqual(self.pointer(), pointer)

    def test_corrupt_cache_rejected_before_plan_or_activation(self):
        self.run_import()
        pointer = self.pointer()
        path = self.cache() / 'outputs/GEOMETRY.BIN'
        os.chmod(path, 0o600)
        path.write_bytes(path.read_bytes() + b'corrupt')
        for operation in (lambda: self.run_import(), lambda: self.engine.plan(self.carbon, mw_pc=self.mw, cars=[self.car])):
            with self.subTest(operation=operation), self.assertRaises(ci.CacheError):
                operation()
        self.assertEqual(self.pointer(), pointer)
        self.assertEqual([r['id'] for r in self.ready().selected], [95])

    def test_plan_rejects_corrupt_cache_before_any_publication(self):
        self.run_import()
        path = self.cache() / 'outputs/GEOMETRY.BIN'
        os.chmod(path, 0o600)
        path.write_bytes(b'corrupt cached output')
        with self.assertRaises(ci.CacheError):
            self.engine.plan(self.carbon, mw_pc=self.mw, cars=[self.car])

    def test_missing_or_extra_cache_input_rejected_before_activation(self):
        self.run_import()
        pointer = self.pointer()
        entry = self.cache()
        os.chmod(entry / 'converter', 0o700)
        (entry / 'converter/EXTRA.BIN').write_bytes(b'untracked dependency')
        with self.assertRaises(ci.CacheError):
            self.run_import()
        self.assertEqual(self.pointer(), pointer)

    def test_reimport_reconstructs_corrupt_cache_without_reusing_bad_output(self):
        first = self.run_import()
        self.engine.remove([11])
        path = self.cache() / 'outputs/GEOMETRY.BIN'
        os.chmod(path, 0o600)
        path.write_bytes(b'corrupt cache')
        with mock.patch.object(converter, 'convert', wraps=converter.convert) as writer:
            result = self.engine.reimport(self.carbon, mw_pc=self.mw, cars=[self.car])
        self.assertEqual(writer.call_count, 1)
        self.assertEqual(result['reused'], 0)
        self.assertEqual(result['pointer'], first['pointer'])
        rejected = next(self.engine.work.glob('.rejected-*'))
        self.assertEqual((rejected / 'outputs/GEOMETRY.BIN').read_bytes(), b'corrupt cache')
        self.assertEqual(self.before_sources, self.snapshot())

    def test_cache_repair_cancellation_keeps_current_generation_and_source(self):
        self.run_import()
        pointer = self.pointer()
        path = self.cache() / 'outputs/GEOMETRY.BIN'
        os.chmod(path, 0o600)
        path.write_bytes(b'corrupt cache')
        cancelled = threading.Event()

        def progress(event):
            if event['phase'] == 'cache_rejected':
                cancelled.set()

        with self.assertRaises(ci.Cancelled):
            self.engine.reimport(self.carbon, mw_pc=self.mw, cars=[self.car],
                                 cancel=cancelled.is_set, progress=progress)
        self.assertEqual(self.pointer(), pointer)
        self.assertEqual(self.before_sources, self.snapshot())

    def test_corrupt_cache_receipt_identity_is_rejected(self):
        self.run_import()
        pointer = self.pointer()
        path = self.cache() / 'receipt.json'
        doc = json.loads(path.read_bytes())
        doc['identity']['platform'] = 'x360'
        os.chmod(path, 0o600)
        path.write_bytes(catalog.encoded(doc))
        with self.assertRaises(ci.CacheError):
            self.run_import()
        self.assertEqual(self.pointer(), pointer)

    def test_cache_identity_requires_exact_types_and_dependency_receipts(self):
        self.run_import()
        pointer = self.pointer()
        path = self.cache() / 'receipt.json'
        original = path.read_bytes()
        for mutation in ('schema', 'identity_schema', 'source_receipt'):
            doc = json.loads(original)
            if mutation == 'schema':
                doc['schema'] = True
            elif mutation == 'identity_schema':
                doc['identity']['schema'] = True
            else:
                doc['row']['inputs']['source']['GLOBAL/ATTRIBUTES.BIN']['sha256'] = '0' * 64
            os.chmod(path, 0o600)
            path.write_bytes(catalog.encoded(doc))
            with self.subTest(mutation=mutation), self.assertRaises(ci.CacheError):
                self.run_import()
            self.assertEqual(self.pointer(), pointer)

    def test_converter_omitted_dependency_is_rejected_on_both_platforms(self):
        self.run_import()
        self.engine.remove([11])
        pointer = self.pointer()
        for platform, source in (('pc', self.carbon), ('x360', self.x360)):
            # A fresh work namespace forces the writer rather than an existing
            # preparation. The catalog and previous selection are shared.
            engine = ci.CarImporter(self.engine.root, self.root / ('untracked-' + platform))
            method = 'convert' if platform == 'pc' else 'convert_x360'
            original = getattr(converter, method)

            def omitted(*args, **kwargs):
                report = original(*args, **kwargs)
                report['inputs'].pop(next(iter(report['inputs'])))
                return report

            with self.subTest(platform=platform), mock.patch.object(converter, method, side_effect=omitted):
                with self.assertRaisesRegex(ci.ImportError, 'omitted or added'):
                    engine.import_cars(source, mw_pc=self.mw, cars=[self.car])
            self.assertEqual(self.pointer(), pointer)
            self.assertEqual(self.before_sources, self.snapshot())

    def test_changed_source_and_mw_dependencies_during_publication_are_rejected(self):
        self.run_import()
        self.engine.remove([11])
        pointer = self.pointer()
        path = self.mw / 'GLOBAL/GLOBALA.BUN'
        data = path.read_bytes()

        def change(event):
            if event['phase'] == 'before_publish':
                path.write_bytes(data + converter.chunk(0x1234, b''))

        try:
            with self.assertRaisesRegex(ci.ImportError, 'MW dependency changed'):
                self.run_import(progress=change)
            self.assertEqual(self.pointer(), pointer)
        finally:
            path.write_bytes(data)
        self.assertEqual(self.before_sources, self.snapshot())

    def test_publication_space_failure_rejects_before_activation(self):
        self.run_import()
        self.engine.remove([11])
        pointer = self.pointer()
        usage = shutil.disk_usage(self.engine.root)
        with mock.patch.object(ci.shutil, 'disk_usage', return_value=usage._replace(free=0)):
            with self.assertRaises(OSError) as failure:
                self.run_import()
        self.assertEqual(failure.exception.errno, errno.ENOSPC)
        self.assertEqual(self.pointer(), pointer)
        self.assertEqual(self.before_sources, self.snapshot())

    def test_cold_publication_minimum_is_checked_before_conversion(self):
        """At 265b530a a full catalog volume reaches one conversion. Fixed reaches zero."""
        row = self.engine.plan(self.carbon, mw_pc=self.mw, cars=[self.car], measure=True)['cars'][0]['contract']
        for entry in self.engine.work.glob('c-*'):
            force_remove(entry)
        usage = shutil.disk_usage(self.engine.root)
        minimum = self.engine.margin + sum(p['size'] for p in row['outputs'].values())

        def disk_usage(path):
            return usage._replace(free=minimum - 1) if path == self.engine.root else usage

        def volume(path):
            return str(path), disk_usage(path).free

        with mock.patch.object(self.engine, '_later_rows', return_value={row['slot']: row}), \
             mock.patch.object(ci.shutil, 'disk_usage', side_effect=disk_usage), \
             mock.patch.object(ci, '_volume', side_effect=volume), \
             mock.patch.object(converter, 'convert', wraps=converter.convert) as writer:
            plan = self.engine.plan(self.carbon, mw_pc=self.mw, cars=[self.car])
            with self.assertRaises(OSError) as failure:
                self.run_import()
        self.assertEqual(failure.exception.errno, errno.ENOSPC)
        self.assertEqual(writer.call_count, 0)
        catalog_volume = next(v for v in plan['volumes'] if str(self.engine.root) in v['paths'])
        self.assertEqual(catalog_volume['minimum_bytes'], minimum)
        self.assertFalse((self.engine.root / 'current.json').exists())

    def test_identical_generation_needs_no_additional_payload_space(self):
        self.run_import()
        with mock.patch.object(converter, 'convert', side_effect=AssertionError('unexpected writer')):
            result = self.engine.plan(self.carbon, mw_pc=self.mw, cars=[self.car])
        self.assertEqual(result['volumes'][0]['output_bytes'], 0)
        self.assertEqual(result['volumes'][0]['extraction_bytes'], 0)
        self.assertEqual(result['volumes'][0]['staging_bytes'], 0)
        self.assertEqual(result['volumes'][0]['required_bytes'], 4096)

    def test_space_plan_keeps_separate_volume_requirements_separate(self):
        with self.engine._transaction(None) as receipt:
            receipt.volumes = {
                'work-volume': dict(initial_bytes=7, initial_available_bytes=100000),
                'catalog-volume': dict(initial_bytes=11, initial_available_bytes=100000)}
            preparations = [dict(reused=False, extraction_bytes=10, dependency_bytes=20, output_bytes=30)]

            def volume(path):
                return ('work-volume' if path == self.engine.work else 'catalog-volume'), 100000

            with mock.patch.object(ci, '_volume', side_effect=volume):
                rows = {r['device']: r for r in self.engine._space(preparations, receipt, 40)}
        work, output = rows['work-volume'], rows['catalog-volume']
        self.assertEqual((work['extraction_bytes'], work['staging_bytes'], work['output_bytes']), (10, 50, 0))
        self.assertEqual((output['extraction_bytes'], output['staging_bytes'], output['output_bytes']), (0, 0, 40))
        self.assertEqual((work['retention_bytes'], output['retention_bytes']), (7, 11))
        self.assertEqual((work['required_bytes'], output['required_bytes']), (4156, 4136))

    def test_changed_helper_version_cannot_activate_old_outputs(self):
        self.run_import()
        pointer = self.pointer()
        with mock.patch.object(converter.np, '__version__', 'synthetic-new-version'):
            with self.assertRaisesRegex(ci.ImportError, 'not approved'):
                self.run_import()
        self.assertEqual(self.pointer(), pointer)

    def test_changed_mw_dependency_cannot_reuse_old_output(self):
        self.run_import()
        pointer = self.pointer()
        path = self.mw / 'GLOBAL/GLOBALA.BUN'
        original = path.read_bytes()
        path.write_bytes(original + converter.chunk(0x1234, b''))
        with self.assertRaisesRegex(ci.ImportError, 'not approved'):
            self.run_import()
        self.assertEqual(self.pointer(), pointer)
        self.assertEqual(path.read_bytes(), original + converter.chunk(0x1234, b''))

    def test_shared_receipt_verifies_the_local_copy(self):
        """Old importer publishes 0/1. New publishes 1/1 and rejects both cache edits."""
        from setup_kit import car_selection
        self.run_import()
        reviewed = self.ready().selected[0]
        name = 'GLOBAL/GLOBALA.BUN'
        original = (self.mw / name).read_bytes()
        changed = original + converter.chunk(0x1234, b'')
        (self.mw / name).write_bytes(changed)
        with mock.patch.object(car_selection, 'load', return_value=[reviewed]):
            self.assertEqual(self.run_import()['reused'], 0)
        self.assertEqual(self.ready().selected[0], reviewed)
        self.assertEqual(self.run_import()['reused'], 1)
        cached = next(p for p in self.engine.work.glob('c-*/mw/' + name) if p.read_bytes() == changed)
        cached.chmod(0o600)
        pointer = self.pointer()

        def replace(event):
            if event['phase'] == 'before_publish':
                cached.write_bytes(original)

        with self.assertRaisesRegex(catalog.CatalogError, 'changed dependencies input'):
            self.run_import(progress=replace)
        with self.assertRaisesRegex(ci.CacheError, 'corrupt cache input'):
            self.run_import()
        self.assertEqual(self.pointer(), pointer)

    def test_shared_candidate_preserves_every_other_pin(self):
        """No matching approval on the old importer. One exact match and six refusals now."""
        self.run_import()
        reviewed = self.ready().selected[0]
        reviews = {reviewed['slot']: reviewed}
        row = copy.deepcopy(reviewed)
        deps = row['inputs']['dependencies']
        deps['GLOBAL/GLOBALA.BUN']['sha256'] = '0' * 64
        self.assertEqual(ci._approve(row, self.policy, reviews), (reviewed, True, ''))
        for group in ('donor', 'source', 'converter', 'output'):
            changed = copy.deepcopy(row)
            files = changed['outputs'] if group == 'output' else changed['inputs'][group]
            next(iter(files.values()))['sha256'] = '1' * 64
            with self.subTest(group=group):
                self.assertEqual(ci._approve(changed, self.policy, reviews)[:2], (changed, False))
        deps['GLOBAL/INGAMEB.BUN'] = deps['GLOBAL/GLOBALA.BUN']
        self.assertFalse(ci._approve(row, self.policy, reviews)[1])
        del deps['GLOBAL/INGAMEB.BUN'], deps['GLOBAL/GLOBALA.BUN']
        self.assertFalse(ci._approve(row, self.policy, reviews)[1])

    def test_refusal_names_both_game_folders_without_logging(self):
        """Old message names 0/2 files. New names both, once per batch."""
        from setup_kit import car_selection
        self.run_import()
        reviewed = self.ready().selected[0]
        row = copy.deepcopy(reviewed)
        source = next(iter(row['inputs']['source']))
        row['inputs']['source'][source]['sha256'] = '0' * 64
        row['inputs']['dependencies']['GLOBAL/GLOBALA.BUN']['sha256'] = '1' * 64
        rejected = dict(approved=False, row=row, reason='conversion contract is not approved')
        with mock.patch.object(car_selection, 'load', return_value=[reviewed]):
            message = ci._unapproved_message([rejected, rejected], self.policy, None)
        self.assertEqual(message.count(source + ' in your Carbon folder'), 1)
        self.assertEqual(message.count('GLOBAL/GLOBALA.BUN in your Most Wanted folder'), 1)

    def test_issue24_rx7_donor_pin_is_logged(self):
        """An RX7 donor hash drift names its differing pin in 0/1 old and 1/1 new logs."""
        from setup_kit import car_selection
        donor = self.assets.donor.with_name('RX7')
        donor.mkdir()
        (donor / 'GEOMETRY.BIN').write_bytes(pc_fixture.geometry('RX7', False))
        (donor / 'TEXTURES.BIN').write_bytes(pc_fixture.texture('RX7', 5))
        car = copy.deepcopy(self.car)
        car['donors']['model'] = 'RX7'
        car['display']['name'] = 'Nissan 240SX'
        before = self.engine.plan(self.carbon, mw_pc=self.mw, cars=[car], measure=True)['cars'][0]['contract']
        self.approve(before)
        self.save_policy()
        self.run_import(car=car)
        pointer = self.pointer()
        relative = 'CARS/RX7/GEOMETRY.BIN'
        path = self.mw / relative
        changed = path.read_bytes() + converter.chunk(0, b'\0' * 4)
        path.write_bytes(changed)
        log = mock.Mock()
        with mock.patch.object(car_selection, 'load', return_value=[before]):
            with self.assertRaises(ci.ImportError) as error:
                self.run_import(car=car, diagnostic=log)
        self.assertIn(relative + ' in your Most Wanted folder', str(error.exception))
        self.assertNotIn(str(self.root), str(error.exception))
        log.assert_called_once()
        event, = log.call_args.args
        self.assertEqual(event, 'cars-unapproved')
        fields = log.call_args.kwargs
        self.assertEqual(fields['slot'], car['slot'])
        self.assertEqual(fields['car_hash'], sources.path_hash('CARS/' + car['folder']))
        self.assertEqual(fields['car_name'], 'Nissan 240SX')
        self.assertIn(relative, fields['input_paths']['donor'])
        self.assertIn(dict(pin='donor', path=relative,
                           expected_sha256_prefix=before['inputs']['donor'][relative]['sha256'][:12],
                           got_sha256_prefix=hashlib.sha256(changed).hexdigest()[:12]), fields['differences'])
        self.assertEqual(self.pointer(), pointer)

    def test_same_inputs_at_new_location_reuse_content_cache(self):
        self.run_import()
        relocated = self.root / 'relocated'
        shutil.copytree(self.carbon, relocated)
        with mock.patch.object(converter, 'convert', side_effect=AssertionError('reconverted identical input')):
            self.assertEqual(self.run_import(relocated)['reused'], 1)

    def test_missing_assets_exit_three_and_unverified_selected_car_rejects(self):
        for source, mw, car in ((self.root / 'absent', self.mw, self.car),
                                (self.carbon, self.root / 'absent', self.car),
                                (self.carbon, self.mw, spec('MISSING'))):
            with self.subTest(source=source, mw=mw), self.assertRaises(ci.MissingAssets) as failure:
                self.engine.check(source, mw_pc=mw, cars=[car])
            self.assertEqual(failure.exception.exit_code, 3)
        recognition = sources.recognise(self.carbon)
        recognition['cars'][0]['status'] = 'unknown'
        with mock.patch.object(sources, 'recognise', return_value=recognition), self.assertRaises(ci.ImportError):
            self.run_import()

    def test_overlapping_source_roles_and_managed_directories_rejected(self):
        for mw, optional in ((self.carbon, None), (self.mw, self.carbon)):
            with self.assertRaises(ci.ImportError):
                self.engine.check(self.carbon, mw_pc=mw, mw_x360=optional, cars=[self.car])
        nested = ci.CarImporter(self.carbon / 'catalog', self.root / 'other-work')
        with self.assertRaises(ci.ImportError):
            nested.plan(self.carbon, mw_pc=self.mw, cars=[self.car])
        self.assertEqual(self.before_sources, self.snapshot())

    def test_symlink_and_hardlink_inputs_rejected(self):
        link = self.root / 'source-link'
        link.symlink_to(self.carbon, target_is_directory=True)
        with self.assertRaises((ci.ImportError, OSError)):
            self.engine.check(link, mw_pc=self.mw, cars=[self.car])
        path = self.carbon / 'CARS/SYNTH/GEOMETRY.BIN'
        os.link(path, self.root / 'second-link')
        with self.assertRaises((ci.ImportError, catalog.CatalogError)):
            self.run_import()

    def test_parent_swap_cannot_redirect_selected_extraction_into_source(self):
        source = self.carbon / 'GLOBAL/GLOBALB.LZC'
        parent = self.root / 'stage/target'
        moved = self.root / 'original-target'
        with catalog._directory(self.root) as base:
            with self.assertRaisesRegex(catalog.CatalogError, 'left unexpected stage entries'):
                with catalog._stage(base, 'stage') as stage:
                    original = stage.directory

                    @contextmanager
                    def swapped(path):
                        with original(path) as directory:
                            if path == 'target':
                                parent.rename(moved)
                                parent.symlink_to(self.carbon, target_is_directory=True)
                            yield directory

                    with mock.patch.object(stage, 'directory', side_effect=swapped):
                        ci._range(source, 0, source.stat().st_size, stage=stage, target='target/UNEXPECTED.BIN')
        self.assertFalse((self.carbon / 'UNEXPECTED.BIN').exists(), 'extraction escaped into source tree')
        self.assertTrue(parent.is_symlink())
        self.assertEqual((moved / 'UNEXPECTED.BIN').read_bytes(), source.read_bytes())
        self.assertEqual(self.before_sources, self.snapshot())

    def test_writers_serialize_across_independent_instances(self):
        entered, release, second_started = threading.Event(), threading.Event(), threading.Event()
        errors, results = [], []

        def progress(event):
            if event['phase'] == 'converted':
                entered.set()
                if not release.wait(5):
                    raise AssertionError('test writer was not released')

        def first():
            try:
                results.append(self.run_import(progress=progress))
            except BaseException as exc:
                errors.append(exc)

        other = ci.CarImporter(self.engine.root, self.root / 'work-2', margin_bytes=4096)

        def second():
            second_started.set()
            try:
                results.append(other.import_cars(self.x360, mw_pc=self.mw, cars=[self.car]))
            except BaseException as exc:
                errors.append(exc)

        one = threading.Thread(target=first)
        two = threading.Thread(target=second)
        one.start()
        try:
            self.assertTrue(entered.wait(5))
            two.start()
            self.assertTrue(second_started.wait(5))
            self.assertFalse(other.work.exists(), 'second writer entered while first held the lock')
        finally:
            release.set()
            one.join(10)
            if two.ident is not None:
                two.join(10)
        self.assertFalse(one.is_alive() or two.is_alive())
        self.assertFalse(errors, errors)
        self.assertEqual(len(results), 2)
        self.assertEqual(len(self.engine.list_cars()['generations']), 2)
        self.assertEqual(self.before_sources, self.snapshot())

    def test_waiting_writer_can_cancel_without_entering_transaction(self):
        cancelled = threading.Event()
        result = []

        def waiter():
            try:
                self.run_import(cancel=cancelled.is_set)
            except BaseException as exc:
                result.append(exc)

        with self.engine._transaction(None):
            thread = threading.Thread(target=waiter)
            thread.start()
            cancelled.set()
            thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(len(result), 1)
        self.assertIsInstance(result[0], ci.Cancelled)
        self.assertFalse((self.engine.root / 'current.json').exists())

    def test_external_catalog_writer_is_not_overwritten(self):
        self.run_import()
        changed = []

        def progress(event):
            if event['phase'] == 'publishing':
                # Direct catalog clients have their own publication lock.
                catalog.disable(self.engine.root)
                changed.append(self.pointer())

        with self.assertRaisesRegex(ci.ImportError, 'catalog changed outside'):
            self.run_import(progress=progress)
        self.assertEqual(self.pointer(), changed[0])

    def test_linked_stage_output_cannot_redirect_writes_into_player_files(self):
        player = self.root / 'player/CARS/SYNTH'
        player.mkdir(parents=True)
        (player / 'GEOMETRY.BIN').write_bytes(b'player geometry')
        earlier = set(self.engine.work.glob('.txn-*'))

        def swap(event):
            if event['phase'] == 'extracted':
                stage, = set(self.engine.work.glob('.txn-*')) - earlier
                (stage / 'outputs').symlink_to(player, target_is_directory=True)

        with self.assertRaises((ci.ImportError, catalog.CatalogError, OSError)):
            self.run_import(progress=swap)
        self.assertEqual(sorted(p.name for p in player.iterdir()), ['GEOMETRY.BIN'])
        self.assertEqual((player / 'GEOMETRY.BIN').read_bytes(), b'player geometry')
        self.assertFalse((self.engine.root / 'current.json').exists())

    def test_installed_policy_digest_keeps_the_approved_converter_pin(self):
        self.assertIsNotNone(self.policy)
        self.assertIn(self.policy.sha256, self.installed.read_text())
        pins = ci._code('pc', [])[0].pins['car_catalog.py']
        self.policy = None
        self.assertEqual(ci._code('pc', [])[0].pins['car_catalog.py'], pins)

    def interleave(self, writer):
        """A direct catalog client writes just after the engine reads its state.

        The engine takes its snapshot under the catalog writer lock, so a writer
        started inside that read can only block on the lock and then race the
        engine for it once released (whoever wins decides whether the engine
        sees a change). Run the writer to completion after the snapshot instead.
        """
        original, threads = self.engine._snapshot, []

        def snapshot(policy):
            result = original(policy)
            thread = threading.Thread(target=writer)
            thread.start()
            thread.join(10)
            self.assertFalse(thread.is_alive(), 'direct catalog writer did not finish')
            threads.append(thread)
            return result
        return mock.patch.object(self.engine, '_snapshot', side_effect=snapshot), threads

    def test_import_cannot_undo_a_disable_that_lands_after_its_state_read(self):
        self.run_import()
        patch, threads = self.interleave(lambda: catalog.disable(self.engine.root))
        with patch, self.assertRaisesRegex(ci.ImportError, 'catalog changed outside'):
            self.run_import(self.x360)
        threads[0].join(10)
        self.assertEqual(json.loads(self.pointer()), catalog.disabled_pointer())

    def test_remove_cannot_undo_a_deselection_that_lands_after_its_state_read(self):
        self.run_import()
        patch, threads = self.interleave(
            lambda: catalog.set_selection(self.engine.root, [], policy=self.policy))
        with patch, self.assertRaisesRegex(ci.ImportError, 'catalog changed outside'):
            self.engine.remove([5])
        threads[0].join(10)
        self.assertEqual(json.loads(self.pointer())['selection'], [])

    def test_corrupt_generation_cannot_restore_but_disable_still_works(self):
        first = self.run_import()
        path = self.engine.root / first['pointer']['generation'] / 'cars/11/TEXTURES.BIN'
        os.chmod(path, 0o600)
        path.write_bytes(b'corrupt generation')
        pointer = self.pointer()
        with self.assertRaises(catalog.CatalogError):
            self.engine.restore(first['pointer']['generation'])
        self.assertEqual(self.pointer(), pointer)
        self.engine.disable()
        self.assertEqual(self.ready().selected, ())
        self.assertFalse(self.engine.list_cars()['generations'][0]['verified'])

    def test_incremental_import_merges_other_slots_and_retains_old_generation(self):
        """With no room for the retained pack, 265b530a converts once. Fixed converts zero cars."""
        other = spec('OTHER', 0)
        second = self.root / 'other-carbon'
        data = {'CARS/OTHER/GEOMETRY.BIN': pc_fixture.geometry('OTHER', True),
                'CARS/OTHER/TEXTURES.BIN': pc_fixture.texture('OTHER'),
                'GLOBAL/GLOBALB.LZC': (self.carbon / 'GLOBAL/GLOBALB.LZC').read_bytes(),
                'GLOBAL/ATTRIBUTES.BIN': pc_fixture.attributes('OTHER')}
        source_fixture.write_files(second, data)
        manifest = json.loads(self.fingerprints.read_bytes())
        manifest['releases'].append(source_fixture.release('pc', source_fixture.fake_pe(), data))
        self.fingerprints.write_text(json.dumps(manifest))
        for source, car in ((self.carbon, self.car), (second, other)):
            result = self.engine.plan(source, mw_pc=self.mw, cars=[car], measure=True)
            self.approve(result['cars'][0]['contract'])
        self.save_policy()
        first = self.run_import()
        pointer = self.pointer()
        retained = sum(p['size'] for p in self.ready().selected[0]['outputs'].values())
        minimum = self.engine.margin + retained
        usage = shutil.disk_usage(self.engine.root)

        def disk_usage(path):
            return usage._replace(free=minimum - 1) if path == self.engine.root else usage

        def volume(path):
            return str(path), disk_usage(path).free

        with mock.patch.object(ci.shutil, 'disk_usage', side_effect=disk_usage), \
             mock.patch.object(ci, '_volume', side_effect=volume), \
             mock.patch.object(converter, 'convert', wraps=converter.convert) as writer:
            plan = self.engine.plan(second, mw_pc=self.mw, cars=[other])
            with self.assertRaises(OSError) as failure:
                self.run_import(second, other)
        self.assertEqual(failure.exception.errno, errno.ENOSPC)
        self.assertEqual(writer.call_count, 0)
        catalog_volume = next(v for v in plan['volumes'] if str(self.engine.root) in v['paths'])
        self.assertIsNone(catalog_volume['output_bytes'])
        self.assertEqual(catalog_volume['minimum_bytes'], minimum)
        self.assertEqual(self.pointer(), pointer)
        self.run_import(second, other)
        self.assertEqual([r['id'] for r in self.ready().selected], [84, 95])
        self.assertEqual(len(self.engine.list_cars()['generations']), 2)
        self.engine.restore(first['pointer']['generation'])
        self.assertEqual([r['id'] for r in self.ready().selected], [95])


class _OlderKernelRename:
    """The rename rule of macOS kernels before xnu-12377.101 (macOS 26.4):
    vn_authorize_renamex_with_paths authorizes DELETE|ADD_SUBDIRECTORY on
    every directory being renamed, so a directory its owner cannot write is
    refused with EACCES even for a new name in the same parent. A callable
    object, not a function, so class attributes holding it stay unbound."""

    def __init__(self):
        self.real = os.rename

    def __call__(self, src, dst, *, src_dir_fd=None, dst_dir_fd=None):
        st = os.stat(src, dir_fd=src_dir_fd, follow_symlinks=False)
        if os.getuid() != 0 and stat.S_ISDIR(st.st_mode) and not st.st_mode & stat.S_IWUSR:
            raise PermissionError(errno.EACCES, os.strerror(errno.EACCES), src, None, dst)
        return self.real(src, dst, src_dir_fd=src_dir_fd, dst_dir_fd=dst_dir_fd)


class OlderKernelLifecycle(Lifecycle):
    """Issue #24 (macOS 15): the whole lifecycle under the older rename rule."""

    def setUp(self):
        super().setUp()
        patch = mock.patch('os.rename', _OlderKernelRename())
        patch.start()
        self.addCleanup(patch.stop)


def asset_main():
    """Measure local inputs only; generated metadata is explicitly measurement-only.

    This never manufactures an approval. Full lifecycle approval injection is
    confined to Lifecycle above. Real plan results stay unselected even when
    the package contains no approvals. Receipts and local bytes are ignored.
    """
    values = {name: os.environ.get(name) for name in ('NFS_CARBON_PC', 'NFS_CARBON_X360', 'NFS_GAME')}
    if any(not value or not Path(value).exists() for value in values.values()):
        print('SKIP: supply existing local PC/X360/MW inputs')
        return 3
    pc, x360, mw = (Path(values[n]).expanduser().resolve() for n in values)
    checks = {platform: sources.recognise(path) for platform, path in (('pc', pc), ('x360', x360))}
    selected = os.environ.get('NFS_CARBON_CARS', '').split()
    if not selected:
        available = [{c['car_hash'] for c in check['cars'] if c['status'] == 'importable'}
                     for check in checks.values()]
        selected = [p.name.upper() for p in sorted((pc / 'CARS').iterdir()) if p.is_dir() and
                    all(sources.path_hash('CARS/' + p.name) in ids for ids in available) and
                    (mw / 'CARS' / p.name / 'GEOMETRY.BIN').is_file()][:1]
    donors = os.environ.get('NFS_CARBON_DONORS', ' '.join(selected)).split()
    if not selected or len(selected) != len(donors):
        print('SKIP: no selected local source/donor pair')
        return 3
    out = ROOT / '.metal-cache/car-import-assets'
    out.mkdir(parents=True, exist_ok=True)
    engine = ci.CarImporter(out / 'catalog', out / 'work')
    reports = []
    for folder, donor in zip(selected, donors):
        car = spec(folder.upper(), 0)
        car['display'] = dict(name=folder, manufacturer=folder)
        car['donors'] = dict(model=donor.upper(), price=donor.upper())
        car['parts'] = [dict(type=0, keys=[folder.upper() + '_MEASUREMENT'])]
        for platform, source in (('pc', pc), ('x360', x360)):
            result = engine.plan(source, mw_pc=mw, cars=[car], measure=True)
            row = result['cars'][0]['contract']
            report = dict(platform=platform, folder=folder, metadata='measurement-only',
                extraction_bytes=sum(p['size'] for p in row['inputs']['source'].values()),
                output_bytes=sum(p['size'] for p in row['outputs'].values()),
                input_files=sum(len(p) for p in row['inputs'].values()), outputs=len(row['outputs']),
                seconds=result['receipt']['seconds'], volumes=result['volumes'],
                receipt=result['receipt'], approved=result['approved'])
            reports.append(report)
            print(json.dumps({k: v for k, v in report.items() if k not in ('receipt', 'volumes')}, sort_keys=True))
            assert not (engine.root / 'current.json').exists(), 'dry run activated a pointer'
    (out / 'measurements.json').write_text(json.dumps(reports, sort_keys=True, indent=2) + '\n')
    return 0


def mutant_main(kind):
    """Deliberately broken in-memory controls, confined to this test harness."""
    if kind == 'cache':
        def unchecked(self, entry, identity, policy):
            return json.loads((entry / 'receipt.json').read_bytes())['row']
        patch = mock.patch.object(ci.CarImporter, '_cached', unchecked)
        name = 'test_plan_rejects_corrupt_cache_before_any_publication'
    else:
        original = ci.CarImporter._prepare

        def unchecked(self, *args, **kwargs):
            result = original(self, *args, **kwargs)
            result['unchanged'] = lambda: None
            return result
        patch = mock.patch.object(ci.CarImporter, '_prepare', unchecked)
        name = 'test_source_changed_after_preparation_rejects_activation'
    with patch:
        result = unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite([Lifecycle(name)]))
    return 0 if result.wasSuccessful() else 1


if __name__ == '__main__':
    if '--assets' in sys.argv:
        try:
            sys.exit(asset_main())
        except ci.MissingAssets as exc:
            print('SKIP: ' + str(exc))
            sys.exit(3)
    if '--mutant-cache' in sys.argv:
        sys.exit(mutant_main('cache'))
    if '--mutant-source' in sys.argv:
        sys.exit(mutant_main('source'))
    unittest.main(verbosity=2)

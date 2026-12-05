"""Setup world choice contract and isolated dispatch, using local fixtures.

The choice matrix improves from 11/16 on the initial contract (53762564) to
16/16, and the Carbon Original CLI from 0/7 to 7/7. Both versions refuse all 12
missing-source cases. Bypassing the initial contract's validation refuses 0/12.
With seeded MW Xbox state, explicit Combined stage improves from 0/2 on the
later branch (2f204fc2) to 2/2. Both Setup origins now select the same
Combined builder for installation and staging.
"""
from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_backend import synthetic_pc, write
from setup_kit import backend as b, export
from setup_kit import world_choice as w


class ContractTests(unittest.TestCase):
    def test_four_product_world_routes(self):
        cases = (
            ("mw", "original", "mw", ("mw",), "NFS Most Wanted Native",
             "NFSMostWanted", "io.github.nfsmw-native-mac", "", False),
            ("carbon", "original", "carbon", ("carbon",), "NFS Carbon Native",
             "NFSCarbon", "io.github.nfs-carbon-native-mac", "Carbon", False),
            ("mw", "combined", "carbon", ("mw", "carbon"), "NFS Most Wanted + Carbon Native",
             "NFSCombined", "io.github.nfs-combined-native-mac", "Combined", True),
            ("carbon", "combined", "carbon", ("mw", "carbon"), "NFS Most Wanted + Carbon Native",
             "NFSCombined", "io.github.nfs-combined-native-mac", "Combined", True),
        )
        for product, world, engine, folders, name, exe, bundle, profile, fresh in cases:
            for mode in ("check", "build", "stage", "export"):
                with self.subTest(product=product, world=world, mode=mode):
                    choice = w.select(product, world, mode)
                    self.assertEqual((choice.product, choice.world, choice.engine, choice.mode),
                                     (product, world, engine, mode))
                    self.assertEqual(choice.required_folders, folders if mode != "export" else ())
                    self.assertEqual((choice.app.name, choice.app.executable, choice.app.bundle_id,
                                      choice.app.profile, choice.fresh_profile),
                                     (name, exe, bundle, profile, fresh))


class DispatchTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="world-choice-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.pc = self.root / "MW"
        self.carbon = self.root / "Carbon"
        self.source = self.root / "payload"
        synthetic_pc(self.pc, self.source)
        write(self.carbon / "NFSC.exe", b"MZ Carbon fixture")
        write(self.carbon / "TRACKS/fixture.bin", b"track")
        for patch in (mock.patch.dict(os.environ, {"NFSMW_SETUP_HOME": str(self.root / "setup")}, clear=True),
                      mock.patch.object(b, "CARBON_EXE_SHA256", b.sha_file(self.carbon / "NFSC.exe")),
                      mock.patch.object(b, "ROOT", self.source)):
            patch.start()
            self.addCleanup(patch.stop)
        self.paths = b.Paths(self.root / "work")

    def call(self, argv):
        output = io.StringIO()
        with redirect_stdout(output):
            rc = b.main(argv + ["--events"])
        return rc, [json.loads(line) for line in output.getvalue().splitlines()]

    def combined(self, product, mode, omit=None):
        argv = ["--game", product, "--world", "combined", "--work", str(self.paths.work)]
        if mode == "stage":
            argv += ["--stage-only", "--stage", str(self.root / "update"),
                     "--dest", str(self.root / "Applications/NFS Most Wanted + Carbon Native.app")]
        else:
            argv += ["--" + mode, "--dest", str(self.root / "Applications")]
        for name, option, path in (("mw", "--pc", self.pc), ("carbon", "--carbon", self.carbon)):
            if name != omit:
                argv += [option, str(path)]
        return argv

    def assert_no_outputs(self):
        for path in (self.paths.work, self.paths.data, self.paths.state, self.paths.logs,
                     self.paths.cache, self.root / "Applications", self.root / "update"):
            self.assertFalse(path.exists(), path)

    def test_original_cli_keeps_each_product_builder(self):
        for product, flag, source, app_name in (
                ("mw", "--pc", self.pc, "NFS Most Wanted Native"),
                ("carbon", "--carbon", self.carbon, "NFS Carbon Native")):
            for mode in ("--check", "--build", "--stage-only"):
                with self.subTest(product=product, mode=mode), mock.patch.object(b, "build", return_value=None) as build:
                    dest = self.root / "Applications"
                    extras = []
                    if mode == "--stage-only":
                        dest /= app_name + ".app"
                        extras = ["--stage", str(self.root / "update")]
                    rc, events = self.call(["--game", product, "--world", "original", mode, flag, str(source),
                                            "--dest", str(dest), "--work", str(self.paths.work)] + extras)
                    self.assertEqual(rc, 0, events)
                    self.assertEqual(build.call_count, 1)
                    args = build.call_args.args[0]
                    self.assertEqual((args.game, args.pc, args.carbon, args.x360),
                                     (product, str(self.pc) if product == "mw" else None,
                                      str(self.carbon) if product == "carbon" else None, None))

    def test_carbon_original_preserves_optional_xbox_and_disc_inputs(self):
        inputs = {"carbon": self.root / "carbon.iso", "pc_disc": self.root / "disc-2.iso",
                  "pc_update": self.root / "update.exe", "pc_exe": self.root / "NFSC.exe",
                  "x360": self.root / "xbox.iso"}
        flags = []
        for name, path in inputs.items():
            write(path, b"fixture")
            flags += ["--" + name.replace("_", "-"), str(path)]
        for mode in ("--check", "--build", "--stage-only"):
            with self.subTest(mode=mode), mock.patch.object(b, "build", return_value=None) as build:
                dest = self.root / "Applications"
                stage = []
                if mode == "--stage-only":
                    dest /= "NFS Carbon Native.app"
                    stage = ["--stage", str(self.root / "update")]
                rc, events = self.call(["--game", "carbon", "--world", "original", mode,
                                        "--dest", str(dest), "--work", str(self.paths.work)] + flags + stage)
                self.assertEqual(rc, 0, events)
                args = build.call_args.args[0]
                self.assertIsNone(args.pc)
                for name, path in inputs.items():
                    self.assertEqual(getattr(args, name), [str(path)] if name == "pc_disc" else str(path))

    def test_carbon_original_exports_from_carbon_profile(self):
        installed = self.root / "NFS Carbon Native.app"
        dest = self.root / "Exported.app"
        metrics = dict(seconds=1, logical_bytes=1, allocated_bytes=1, volume_used_delta_bytes=1)
        with mock.patch.object(export, "export_app", return_value=metrics) as export_app:
            rc, events = self.call(["--game", "carbon", "--world", "original", "--export-all-in-one",
                                    "--app", str(installed), "--dest", str(dest)])
        self.assertEqual(rc, 0, events)
        self.assertEqual(export_app.call_args.args, (installed, self.paths.data / "Carbon", dest))
        self.assertEqual(export_app.call_args.kwargs["game"], "carbon")

    def test_combined_dispatch_preserves_origin_and_sources(self):
        for product in ("mw", "carbon"):
            for mode in ("check", "build", "stage"):
                with (self.subTest(product=product, mode=mode),
                      mock.patch.object(w, "execute", return_value=0) as execute,
                      mock.patch.object(b, "build", return_value=None) as build):
                    self.assertEqual(self.call(self.combined(product, mode)), (0, []))
                    if mode == "check":
                        choice, sources, args = execute.call_args.args
                        build.assert_not_called()
                    else:
                        args = build.call_args.args[0]
                        choice, sources = args._combined
                        execute.assert_not_called()
                    self.assertEqual((choice.product, choice.world, choice.engine, choice.mode, args.game),
                                     (product, "combined", "carbon", mode, product))
                    self.assertEqual((sources.mw, sources.carbon), (self.pc, self.carbon))

    def test_missing_either_combined_source_is_refused_before_writes(self):
        for product in ("mw", "carbon"):
            for mode in ("check", "build", "stage"):
                for missing in ("mw", "carbon"):
                    with (self.subTest(product=product, mode=mode, missing=missing),
                          mock.patch.object(w, "execute", return_value=0) as execute,
                          mock.patch.object(b, "claim", wraps=b.claim) as claim):
                        rc, events = self.call(self.combined(product, mode, omit=missing))
                        self.assertEqual(rc, 1, events)
                        self.assertIn("WORLD_SOURCES_MISSING", events[-1]["msg"])
                        execute.assert_not_called()
                        claim.assert_not_called()
                        self.assert_no_outputs()

        # Bypass only source validation. The missing Carbon folder now reaches
        # the first writable stage of the Combined consumer.
        witness = self.paths.work / "stage-witness"
        def stage(*args):
            write(witness, b"entered staging")
            return 0
        with (mock.patch.object(w, "validate_sources", return_value=w.Sources(self.pc, None)),
              mock.patch.object(w, "execute", side_effect=stage) as execute):
            self.assertEqual(self.call(self.combined("mw", "check", omit="carbon")), (0, []))
            execute.assert_called_once()
        self.assertTrue(witness.is_file())

    def test_combined_check_validates_both_folders(self):
        for product in ("mw", "carbon"):
            with self.subTest(product=product), mock.patch.object(w, "execute", return_value=0) as execute:
                rc, events = self.call(self.combined(product, "check"))
                self.assertEqual(rc, 0, events)
                self.assertEqual(events, [])
                execute.assert_called_once()
                execute.reset_mock()
                for exe in (self.pc / "speed.exe", self.carbon / "NFSC.exe"):
                    with self.subTest(exe=exe.name):
                        original = exe.read_bytes()
                        write(exe, b"Unsupported executable")
                        try:
                            self.assertEqual(self.call(self.combined(product, "check"))[0], 1)
                        finally:
                            write(exe, original)
                execute.assert_not_called()
                self.assert_no_outputs()

    def test_explicit_combined_stage_does_not_inherit_remembered_mw_xbox(self):
        xbox = self.root / "MW Xbox"
        xbox.mkdir()
        b.staging.save_choices(self.paths.state, self.pc, xbox, self.root / "NFS Most Wanted Native.app")
        state = self.paths.state / "source-choices.json"
        before = state.read_bytes()
        for product in ("mw", "carbon"):
            with (self.subTest(product=product),
                  mock.patch.object(b.staging, "load_choices", wraps=b.staging.load_choices) as load,
                  mock.patch.object(b, "check_stage_locations", side_effect=b.SetupError("stage boundary")) as check):
                rc, events = self.call(self.combined(product, "stage"))
                self.assertEqual([call.args[3] for call in check.call_args_list if call.args[3]], [])
                load.assert_not_called()
                self.assertEqual(state.read_bytes(), before)
                self.assertEqual(rc, 1, events)
                self.assertIn("stage boundary", events[-1]["msg"])


if __name__ == "__main__":
    unittest.main(verbosity=2)

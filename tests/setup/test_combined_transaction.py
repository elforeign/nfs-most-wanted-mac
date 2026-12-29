"""Offline Combined install, repair, update and export through both Setup commands.

Expected controls: dropped instance 0/2; missing recovery 0/4; missing embedded
root 0/2; absolute embedded root 0/2; rehashed foreign update 0/2 admitted;
stale key 0/1 rebuilds; ignoring the retained world after cache cleanup 1/1
unwanted rebuilds.
"""
from contextlib import nullcontext, redirect_stdout
from dataclasses import replace
import functools
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / name) for name in ("tests/setup", "runtime", "tools")]
from test_apply import UpdateProof
import test_backend as fixtures
import test_combined_world as world_fixture
from test_backend import setup_kit, write
from world_choice_test import TRACKS, compile_fixture, launch
from setup_kit import backend as b, combined_world as c, export, install as ins, world_choice as w

RealRunner = b.Runner


class CombinedRunner(fixtures.CarbonRunner):
    """Stub compiler/converter work, while using real Setup bundling and signing."""
    def __init__(self, fixture, *args):
        super().__init__(*args)
        self.fixture = fixture
        self.env = dict(self.env, PATH=str(fixture.tools) + ":" + self.env["PATH"])

    def run(self, argv, cwd=None, capture=False):
        args = list(map(str, argv))
        if len(args) > 3 and args[:2] == ["sh", "runtime/bundle.sh"]:
            self.commands.append(args)
            boot = Path(args[args.index("--boot") + 1])
            shutil.copy2(self.fixture.probe, boot)
            if self.fixture.drop_instance:
                index = args.index("--instance-id")
                del args[index:index + 2]
            return RealRunner.run(self, args, cwd=ROOT, capture=capture)
        if args[0] == "codesign":
            return RealRunner.run(self, args, cwd=cwd, capture=capture)
        if ("-c" in args and c.OUTPUT_CHECK in args) or any(
                Path(arg).name in ("c1_world.py", "gameplay.py", "minimap.py", "worldmap_pack.py") for arg in args):
            world_fixture.PreparationTests.runner(self.fixture, argv)
            return ""
        return super().run(argv, cwd, capture)


class CombinedTransactionTests(fixtures.Fixture):
    @classmethod
    def setUpClass(cls):
        if not (ROOT / "recomp/private_runtime/carbon_c3fog.h").is_file():
            raise unittest.SkipTest("requires the Combined Carbon runtime")
        scratch = tempfile.TemporaryDirectory(prefix="combp4_probe_", dir="/private/tmp")
        cls.addClassCleanup(scratch.cleanup)
        cls.probe = compile_fixture(Path(scratch.name), "good")

    def setUp(self):
        scratch = tempfile.TemporaryDirectory(prefix="combp4_fixture_", dir="/private/tmp")
        self.addCleanup(scratch.cleanup)
        with mock.patch.object(tempfile, "tempdir", scratch.name):
            super().setUp()
        self.codesign.stop()
        self.profile = self.paths.data / w.COMBINED.profile
        self.app = self.dest / w.COMBINED.bundle
        self.carbon = self.home / "Carbon PC"
        write(self.carbon / "NFSC.exe", b"MZ Carbon fixture")
        world_fixture.make_world_inputs(self.pc, self.carbon, self.source)
        self.calls = []
        self.drop_instance = False
        # iconutil requires a desktop system service on this host. The signed
        # fixture exercises the real plist, packaging flags and codesign steps.
        self.tools = self.home / "fixture-tools"
        write(self.tools / "iconutil", '#!/bin/sh\n[ "$4" = -o ] && printf icon > "$5"\n', executable=True)
        self.originals = {}
        for parent in (self.paths.state, self.paths.state / "Carbon", self.paths.data, self.paths.data / "Carbon"):
            name = "source-choices.json" if parent in (self.paths.state, self.paths.state / "Carbon") else "roots.txt"
            path = parent / name
            self.originals[path] = b"Original fixture bytes " + name.encode()
        self.originals[self.app.with_name(ins.APP_BUNDLE) / "Contents/marker"] = b"MW Original"
        self.originals[self.app.with_name(ins.CARBON["name"] + ".app") / "Contents/marker"] = b"Carbon Original"
        for path, data in self.originals.items():
            write(path, data)
        self.carbon_sources = mock.patch.object(b, "CARBON_EXE_SHA256", b.sha_file(self.carbon / "NFSC.exe"))
        self.carbon_sources.start()
        self.addCleanup(self.carbon_sources.stop)

    def cli(self, args):
        setup_kit.__path__ = self.package_path
        real_build = b.build
        output = io.StringIO()
        with (self.pipeline_stubs(), mock.patch.object(b, "ROOT", self.source),
              mock.patch.object(b, "build", side_effect=functools.partial(real_build, source_root=self.source)),
              mock.patch.object(b, "Runner", functools.partial(CombinedRunner, self)),
              mock.patch.object(b, "assert_not_running", side_effect=functools.partial(ins.assert_not_running, processes="")),
              redirect_stdout(output)):
            rc = b.main(["--world", "combined", "--events", *map(str, args)])
        setup_kit.__path__ = self.package_path
        return rc, [json.loads(line) for line in output.getvalue().splitlines()]

    def check_cli(self, args, status=0):
        rc, events = self.cli(args)
        tail = ""
        if events and events[-1].get("log"):
            tail = Path(events[-1]["log"]).read_text(errors="replace")[-2000:]
        self.assertEqual(rc, status, (events[-2:], tail))
        return events[-1]

    def install_from(self, product, sources=None, status=0):
        sources = sources or (self.pc, self.carbon)
        return self.check_cli(["--game", product, "--build", "--pc", sources[0], "--carbon", sources[1],
                               "--work", self.paths.work, "--dest", self.dest], status)

    def root_values(self):
        return dict(line.split("=", 1) for line in (self.profile / "roots.txt").read_text().splitlines())

    def stamp(self, ready=None):
        roots = self.root_values() if ready is None else json.loads(ready.read_text())["roots"]
        base = self.profile if ready is None else ready.parent
        return json.loads((base / roots["combined_root"] / c.MARKER).read_text())["key"]

    def snapshot(self):
        roots = self.root_values()
        manifest_bytes = tuple((self.profile / name).read_bytes() for name in ("roots.txt", "app.txt", w.SOURCE_CHOICES))
        return (ins.digest_tree(self.app), ins.digest_tree(Path(roots["pc_root"]).parent), *manifest_bytes)

    def assert_originals(self):
        self.assertEqual({p: p.read_bytes() for p in self.originals}, self.originals)

    def signed_job(self, origin, label):
        job = self.home / label
        job.mkdir(mode=0o700)
        signer = UpdateProof(job)
        signer.write(job, origin, b.PUBLIC_VERSION if origin == "mw" else b.CARBON_VERSION)
        return signer, job / "staged"

    def stage_from(self, product, stage, sources=None, status=0):
        inputs = ["--pc", sources[0], "--carbon", sources[1]] if sources else []
        return self.check_cli(["--game", product, "--stage-only", "--stage", stage, *inputs], status)

    def newer(self, version="1.0.1"):
        return mock.patch.object(w, "COMBINED", replace(w.COMBINED, version=version))

    def acknowledge_without_game(self, ready):
        a = b.updating
        executable = self.app / "Contents/MacOS" / w.COMBINED.executable
        real_popen = a.subprocess.Popen
        launched = []

        def healthy_probe(command, **kwargs):
            if Path(command[0]) != executable:
                return real_popen(command, **kwargs)
            self.assertEqual(kwargs["env"]["BOOT_USERDATA"], str(self.profile.parent))
            self.assertEqual(command[1], "--port-update-ack")
            token = command[2]
            a.ack_path(self.profile, token).write_text(json.dumps(dict(token=token, identity=ins.ident(self.app))))
            child = mock.Mock()
            child.poll.return_value = None
            launched.append(command)
            return child

        with (mock.patch.object(a.subprocess, "Popen", side_effect=healthy_probe),
              mock.patch.object(ins, "assert_not_running", return_value=None)):
            a.supervise(self.profile, self.app, ready=ready)
        self.assertEqual(len(launched), 1)

    def kill_at(self, module, step, action):
        pid = os.fork()
        if not pid:
            def fault(name):
                if name == step:
                    os.kill(os.getpid(), signal.SIGKILL)
            with mock.patch.object(module, "_step", fault):
                try:
                    action()
                except BaseException:
                    os._exit(99)
            os._exit(98)
        _, status = os.waitpid(pid, 0)
        self.assertEqual(os.waitstatus_to_exitcode(status), -signal.SIGKILL, step)

    def test_both_origins_keep_signed_instance_and_sources(self):
        for product in ("mw", "carbon"):
            with self.subTest(product=product):
                self.drop_instance = True
                failure = self.install_from(product, status=1)
                self.assertEqual(failure["id"], "bundle")
                self.drop_instance = False
                result = self.install_from(product)
                self.assertEqual(result["app"], str(self.app))
                self.assertTrue(ins.app_complete(self.app))
                instance = w.bundle_instance(self.app)
                if product == "mw":
                    first = instance
                    shutil.rmtree(self.app)  # repair also survives loss of the bundle
                self.assertEqual(instance, first)
                self.assertEqual(w.load_choices(self.profile), w.choices_record(
                    w.Sources(self.pc, self.carbon), self.app, first))
                self.assertEqual(self.root_values()["instance_id"], first)
                self.assertEqual(len(ins.previous_generations(self.profile)), 1)
        self.assert_originals()
        print("Combined install/repair with signed instance and both folders 2/2, dropped identity 0/2")

    def test_interrupted_install_and_update_restore_all_files(self):
        a = b.updating
        self.install_from("mw")
        before = self.snapshot()
        moved_sources = tuple(self.home / name for name in ("MW moved", "Carbon moved"))
        for old, new in zip((self.pc, self.carbon), moved_sources):
            shutil.copytree(old, new)
        with self.newer():
            for part in ("roots.txt", w.SOURCE_CHOICES):
                with self.subTest(phase="install", part=part):
                    self.kill_at(ins, "place " + part, lambda: self.install_from("carbon", moved_sources))
                    self.assertNotEqual(self.snapshot(), before)
                    if part == w.SOURCE_CHOICES:
                        self.assertEqual(w.load_choices(self.profile)["carbon"], str(moved_sources[1]))
                    self.assertEqual(ins.recover_interrupted(self.profile), "restored")
                    self.assertEqual(self.snapshot(), before)
            for index, part in enumerate(("roots.txt", w.SOURCE_CHOICES)):
                with self.subTest(phase="update", part=part):
                    signer, stage = self.signed_job("carbon", f"interrupted-{index}")
                    with signer.trust(a.updates):
                        ready = Path(self.stage_from("carbon", stage, moved_sources)["descriptor"])
                        self.kill_at(a, "exchange-" + part, lambda: a.apply_ready(
                            ready, self.profile, self.app, running=lambda: None))
                    self.assertNotEqual(self.snapshot(), before)
                    if part == w.SOURCE_CHOICES:
                        self.assertEqual(w.load_choices(self.profile)["pc"], str(moved_sources[0]))
                    self.assertEqual(ins.recover_interrupted(self.profile), "restored")
                    self.assertEqual(self.snapshot(), before)
        self.assert_originals()
        print("Combined crash recovery 4/4, skipped recovery 0/4")

    def test_signed_stage_changes_stamp_and_rejects_foreign_instance(self):
        a = b.updating
        self.install_from("carbon")
        instance = w.bundle_instance(self.app)
        remembered = w.load_choices(self.profile)
        before = self.stamp()
        initial = c._identity(self.pc, self.carbon, self.source)
        cache = self.paths.cache / "combined"
        formats = self.source / "tools_snapshot/worldmerge/formats.py"
        with formats.open("a") as source:
            source.write("\n# changed converter stamp\n")
        for origin, version in (("mw", "1.0.1"), ("carbon", "1.0.2")):
            with self.newer(version):
                signer, stage = self.signed_job(origin, origin + "-release")
                self.calls.clear()
                with signer.trust(a.updates):
                    ready = Path(self.stage_from(origin, stage)["descriptor"])
                    stamp = self.stamp(ready)
                    if origin == "mw":
                        self.assertNotEqual(stamp, before)
                        self.assertEqual(self.calls.count("c1_world.py"), 1)
                        changed = stamp
                    else:
                        self.assertEqual(stamp, changed)
                        self.assertEqual(self.calls, [])
                    rec, app, _ = a.read_ready(ready, self.profile, self.app)
                    original = ins.digest_tree(self.app)
                    plist = app / "Contents/Info.plist"
                    saved = plist.read_bytes()
                    info = plistlib.loads(saved)
                    info["NFSInstanceID"] = "e" * 32
                    plist.write_bytes(plistlib.dumps(info))
                    export.sign_bundle(app)
                    rec["hashes"]["app"] = ins.digest_tree(app)
                    ready.write_text(json.dumps(rec))
                    with self.assertRaisesRegex(ins.InstallError, "different Combined instance"):
                        a.apply_ready(ready, self.profile, self.app, running=lambda: None)
                    real_instance = w.bundle_instance
                    with mock.patch.object(w, "bundle_instance",
                                           side_effect=lambda p: real_instance(self.app if p == app else p)):
                        a.read_ready(ready, self.profile, self.app)
                    self.assertEqual(ins.digest_tree(self.app), original)
                    self.assertTrue(ins.app_complete(app))
                    plist.write_bytes(saved)
                    export.sign_bundle(app)
                    rec["hashes"]["app"] = ins.digest_tree(app)
                    ready.write_text(json.dumps(rec))
                    self.acknowledge_without_game(ready)
                    self.assertEqual(self.stamp(), changed)
                    self.assertEqual(w.bundle_instance(self.app), instance)
                    self.assertEqual(w.load_choices(self.profile), remembered)
                    self.assertEqual(a.highest_healthy(self.profile, "combined"), version)
        self.assert_originals()
        with self.assertRaisesRegex(ins.InstallError, "newer"):
            a.verify_update(stage.parent, self.profile, self.app, "1.0.2", setup_product="carbon")

        # A later release can reuse the installed prepared world after cache cleanup.
        with self.newer("1.0.3"):
            self.calls.clear()
            signer, stage = self.signed_job("mw", "stale-stamp")
            with signer.trust(a.updates), mock.patch.object(c, "_identity", return_value=initial):
                ready = Path(self.stage_from("mw", stage)["descriptor"])
            self.assertEqual(self.stamp(ready), before)
            self.assertEqual(self.calls, [])
            shutil.rmtree(cache)
            for broken in (False, True):
                signer, stage = self.signed_job("mw", f"cold-cache-{broken}")
                ignore_world = mock.patch.object(w, "installed_world", return_value=None) if broken else nullcontext()
                with signer.trust(a.updates), ignore_world:
                    ready = Path(self.stage_from("mw", stage)["descriptor"])
                self.assertEqual(self.stamp(ready), changed)
                self.assertEqual(self.calls.count("c1_world.py"), int(broken))
        print("Combined signed updates applied 2/2; changed converter rebuilt 1/1 (stale 0/1); unchanged rebuilt 0/2 (forced 1/1)")
        print("Rehashed foreign stages refused 2/2; disabled instance comparison admits 2/2")

    def test_moved_signed_exports_open_embedded_world(self):
        self.install_from("carbon")
        before = self.snapshot()
        for origin in ("carbon", "mw"):
            out = self.home / (origin + "-export.app")
            self.check_cli(["--game", origin, "--export-all-in-one", "--app", self.app,
                            "--dest", out, "--work", self.paths.work])
            moved = self.home / (origin + "-moved.app")
            out.rename(moved)
            exe = moved / "Contents/MacOS" / w.COMBINED.executable
            manifest = moved / export.MANIFEST
            content = manifest.read_text()
            instance = w.bundle_instance(self.app)
            self.assertEqual(w.bundle_instance(moved), instance)
            self.assertIn(f"instance_id={instance}\n", content)
            self.assertTrue(ins.app_complete(moved))
            decoy = self.home / "decoy.txt"
            write(decoy, "combined_root=/some/other/world\n")
            result, values = launch(exe, self.carbon, self.home, NFS_ROOTS=str(decoy),
                                    BOOT_USERDATA=str(self.paths.data))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(values["redirects"], "2")
            self.assertEqual(values["pc"], str(manifest.parent / "pc_root"))
            self.assertEqual([values["file0"], values["file1"]], ["world"] * len(TRACKS))
            for bad in ("", "combined_root=" + self.root_values()["combined_root"] + "\n"):
                manifest.write_text(content.replace("combined_root=combined_root\n", bad))
                export.sign_bundle(moved)
                result, values = launch(exe, self.carbon, self.home, BOOT_USERDATA=str(self.paths.data))
                self.assertEqual((result.returncode, values), (2, {}), result.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assert_originals()
        print("Moved signed exports open embedded world 2/2 (two files each); omitted/absolute roots 0/2 each")


if __name__ == "__main__":
    unittest.main(verbosity=2)

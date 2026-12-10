"""Setup's product and world choice contract.

--game identifies the originating Setup product. --world defaults to Original.
Combined uses the Carbon engine and requires both installed PC folders: --pc
for Most Wanted and --carbon for Carbon. Its app has a fresh Carbon-format
profile under <data>/Combined, separate from both standalone profiles.

Both Setup products use the same Combined app, profile and source choices.
"""
from __future__ import annotations

from dataclasses import dataclass
import io
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import uuid

from .install import COMBINED as _COMBINED, COMBINED_CHOICES as SOURCE_CHOICES


@dataclass(frozen=True)
class AppIdentity:
    name: str
    executable: str
    bundle_id: str
    profile: str  # Relative to Setup's data directory. Empty means its root.
    version: str | None = None

    @property
    def bundle(self):
        return self.name + ".app"


COMBINED = AppIdentity(_COMBINED["name"], _COMBINED["exec"], _COMBINED["bundle_id"], _COMBINED["profile"], "1.0.0")


def valid_instance(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{32}", value) is not None


def bundle_instance(app):
    from .install import InstallError

    try:
        with (Path(app) / "Contents/Info.plist").open("rb") as file:
            info = plistlib.load(file)
        token = info["NFSInstanceID"]
        if (info.get("CFBundleIdentifier") != COMBINED.bundle_id
                or info.get("CFBundleExecutable") != COMBINED.executable
                or info.get("NFSProfile") != COMBINED.profile or not valid_instance(token)):
            raise ValueError("invalid Combined identity")
        return token
    except (OSError, ValueError, TypeError, KeyError, AttributeError, plistlib.InvalidFileException) as error:
        raise InstallError("The app has an invalid Combined instance identity.") from error


def manifest_identity(instance):
    return {"instance_id": instance, "profile": COMBINED.profile} if instance is not None else {}


def roots_body(roots, instance=None):
    return "".join(f"{k}={v}\n" for k, v in sorted({**roots, **manifest_identity(instance)}.items())).encode()


def choices_record(sources, destination, instance):
    return dict(format_version=1, pc=str(sources.mw), carbon=str(sources.carbon),
                destination=str(destination), **manifest_identity(instance))


def validate_choices(record, destination=None, instance=None):
    from .install import InstallError

    def absolute(value):
        return isinstance(value, str) and not any(c in value for c in "\n\r\0") and Path(value).is_absolute()

    if (not isinstance(record, dict) or record.get("format_version") != 1
            or record.get("profile") != COMBINED.profile or not valid_instance(record.get("instance_id"))
            or not all(absolute(record.get(k)) for k in ("pc", "carbon", "destination"))
            or Path(record["destination"]).name != COMBINED.bundle
            or destination is not None and Path(record["destination"]) != destination
            or instance is not None and record["instance_id"] != instance):
        raise InstallError("Combined source choices do not match this app and profile.",
                           "Select both original PC folders in Setup and repair the installation.")
    return record


def load_choices(profile):
    from .install import InstallError, exists, real_dir

    profile = Path(profile)
    if exists(profile) and not real_dir(profile):
        raise InstallError("Combined requires its own ordinary profile directory.")
    path = profile / SOURCE_CHOICES
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as file:
            if not stat.S_ISREG(os.fstat(file.fileno()).st_mode):
                raise ValueError("not a regular file")
            body = file.read(16385)
        if len(body) > 16384:
            raise ValueError("oversized file")
        return validate_choices(json.loads(body))
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as error:
        raise InstallError("Combined source choices are unreadable.",
                           "Select both original PC folders in Setup and repair the installation.") from error


def install_instance(profile, destination, proposed=None):
    """Recheck identity under the destination and profile locks before replacing anything."""
    from . import install as ins
    from .export import refuse_update

    refuse_update(destination)
    exists = ins.exists(destination)
    if exists and (not ins.real_dir(destination) or not ins.is_current_app(destination, COMBINED.bundle_id)):
        raise ins.InstallError("Choose the installed Combined app or a new destination.")
    if exists and ins.app_complete(destination):
        installed = bundle_instance(destination)
        try:
            saved = load_choices(profile)
        except ins.InstallError:
            saved = None  # explicit repair can replace damaged choices using the signed app identity
    else:
        saved = load_choices(profile)
        installed = None
        if exists and not saved:
            raise ins.InstallError("The Combined app is damaged and its instance cannot be recovered.")
    if saved:
        old = Path(saved["destination"])
        if old != destination and ins.exists(old):
            raise ins.InstallError("The Combined profile is already in use by " + str(old) + ".")
        if installed and installed != saved["instance_id"]:
            raise ins.InstallError("This Combined app belongs to a different instance.")
        installed = installed or saved["instance_id"]
    if proposed and installed and installed != proposed:
        raise ins.InstallError("The Combined instance changed during preparation. Run Setup again.")
    return installed or proposed or uuid.uuid4().hex


def installed_world(profile, destination, instance):
    """Find the current installation's world for verified reuse by prepare()."""
    from .export import current_roots
    from .install import GENERATION, InstallError

    try:
        root = current_roots(destination, profile, instance)["combined_root"]
    except (OSError, ValueError, InstallError):
        return None
    if (root.name == "combined" and root.parent.parent == profile / "installs"
            and GENERATION.fullmatch(root.parent.name)):
        return root
    return None


@dataclass(frozen=True)
class Choice:
    product: str
    world: str
    engine: str
    mode: str
    required_folders: tuple[str, ...]
    app: AppIdentity
    fresh_profile: bool


@dataclass(frozen=True)
class Sources:
    mw: Path | None
    carbon: Path | None


def select(product, world="original", mode="check"):
    """Resolve identity and source roles without I/O."""
    from . import backend as b

    if product not in ("mw", "carbon") or world not in ("original", "combined"):
        raise b.SetupError("Unknown Setup product or world choice.")
    combined = world == "combined"
    if mode not in ("check", "build", "stage", "export"):
        raise b.SetupError("World choice requires --check, --build, --stage-only or --export-all-in-one.")

    if combined:
        app = COMBINED
        folders = ("mw", "carbon")
    elif product == "carbon":
        carbon = b.CARBON_PRODUCT
        app = AppIdentity(carbon["name"], carbon["exec"], carbon["bundle_id"], carbon["data"])
        folders = ("carbon",)
    else:
        app = AppIdentity(b.PUBLIC_NAME, b.PUBLIC_EXEC, b.PUBLIC_ID, "")
        folders = ("mw",)
    return Choice(product, world, "carbon" if combined else product, mode,
                  () if mode == "export" else folders, app, combined)


def validate_sources(choice, pc, carbon, source_root):
    """Validate the installed PC folders required by the selected world."""
    from . import backend as b

    use_mw = "mw" in choice.required_folders
    use_carbon = "carbon" in choice.required_folders
    if (use_mw and not pc) or (use_carbon and not carbon):
        if choice.world == "combined":
            required = "both --pc (Most Wanted) and --carbon (Carbon) PC folders."
        elif use_carbon:
            required = "the --carbon (Carbon) PC folder."
        else:
            required = "the --pc (Most Wanted) PC folder."
        raise b.SetupError("WORLD_SOURCES_MISSING: This world requires " + required)

    mw = b.clean_path(pc) if use_mw else None
    cf = b.clean_path(carbon) if use_carbon else None
    if mw is not None:
        b.validate_pc(mw, source_root)
    if cf is not None:
        b.validate_carbon(cf)
    return Sources(mw, cf)


def execute(choice, sources, args):
    """Prepare a validated Combined selection for Setup's Check action."""
    from . import backend as b
    from . import combined_world

    paths = b.Paths(args.work)
    mw, carbon = sources.mw, sources.carbon
    output, cache = paths.work / "stage/data/combined", paths.cache / "combined"
    check_locations(choice, sources, args, paths, b.ROOT)
    combined_world.preflight(mw, carbon, b.ROOT)
    size = combined_world.required_bytes(mw, carbon)
    b.require_space(cache, size)
    if b.existing_parent(output).stat().st_dev != b.existing_parent(cache).stat().st_dev:
        b.require_space(output, size // 3)
    b.claim(paths.work, paths.work == paths.default_work, b.SETUP_WORK_NAMES, "work", paths.state)
    b.claim(paths.cache, paths.cache == paths.default_cache, b.SETUP_CACHE_NAMES, "cache", paths.state)
    events = b.Events(args.events, io.BytesIO())
    events.stage("pc")
    with b.cancellation(), b.exclusive(paths.work / ".setup.lock"):
        combined_world.prepare(mw, carbon, output, cache, b.ROOT, events=events)
    events.progress()
    return 0


def check_locations(choice, sources, args, paths, source_root):
    from . import backend as b
    from . import combined_world

    dest = b.clean_path(args.dest)
    stage = choice.mode == "stage"
    target = dest if stage else dest / choice.app.bundle
    profile = paths.data / choice.app.profile
    if profile.is_symlink() or profile.exists() and not b.real_dir(profile):
        raise b.SetupError("Combined requires its own ordinary profile directory.")
    if stage:
        b.check_stage_locations(args.stage, paths, sources.mw, None, target, source_root,
                                (sources.carbon,), bundle=choice.app.bundle)
    b.check_locations(paths, sources.mw, None, dest.parent if stage else dest, source_root,
                      (target,), carbon=sources.carbon, data_home=profile)
    for path in (paths.work / "stage", paths.cache / "combined", paths.work / ".setup.lock"):
        combined_world._safe(path, (sources.mw, sources.carbon), source_root)


def command(args, source_root):
    """Validate Combined inputs prior to entering the shared build or export flow."""
    from . import backend as b

    mode = ("check" if args.check else "build" if args.build else "stage" if args.stage_only
            else "export" if args.export_all_in_one else None)
    choice = select(args.game, args.world, mode)
    if any((args.x360, args.pc_disc, args.pc_update, args.pc_exe, args.x360_extras is not None,
            args.cars_spec, args.cars_mw_pc, args.cars_uc_x360, args.cars_measure, args.cars_repair)):
        raise b.SetupError("Combined world selection accepts installed PC folders, without Xbox, disc or extras options.")
    if mode == "export":
        if args.pc or args.carbon:
            raise b.SetupError("Combined export reads the selected --app and its installed world.")
        return choice, None
    if args.app:
        raise b.SetupError("--app is available for export only.")
    if mode == "stage":
        if not args.stage:
            raise b.SetupError("Combined --stage-only requires --stage.")
        stage = b.clean_path(args.stage)
        args.work = args.work or str(stage.parent / ("." + stage.name + "-work"))
        if not (args.pc and args.carbon and args.dest):
            saved = load_choices(b.Paths(args.work).data / choice.app.profile) or {}
            args.pc = args.pc or saved.get("pc")
            args.carbon = args.carbon or saved.get("carbon")
            args.dest = args.dest or saved.get("destination")
    sources = validate_sources(choice, args.pc, args.carbon, source_root)
    if not args.dest or (mode != "stage" and (not args.work or args.stage)):
        raise b.SetupError("Combined --check/--build require --dest and --work; --stage-only requires --dest and --stage.")
    return choice, sources

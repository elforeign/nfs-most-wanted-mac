"""Signed update primitives, mirrored by runtime/pub_update_manifest.h.

Call verify_for_update with the exact retained wire bytes and trusted
repo/product/tag, then verify_asset for BOTH files before using their contents.
verify checks proofs without touching application support. parse is schema-only.
ECDSA verification uses macOS Security/CoreFoundation, never an external package
or a downloaded key. All malformed/untrusted inputs raise ManifestError.
"""
import ctypes
from dataclasses import dataclass
import fcntl
from functools import lru_cache
import hashlib
import os
from pathlib import Path
import re
import secrets
import stat
import sys
import time

MANIFEST_MAX = 4096
SIGNATURE_MAX = 80
VERSION_MAX = 43
UINT64_MAX = (1 << 64) - 1
RETIRE_MAX = 32

# Publisher X9.63 P-256 points (A signs, B is the rotation backup). Kept literal
# for independent native/Python pin parity checks.
PIN_A = bytes.fromhex(
    "046f08c64142ae30d5ad25eb55be73f9cac1a1834d03c68993c48a7bfaa6f14e"
    "1b9effd4439e250cf945f8595e7bafe260cb29a35945ff60881fb777eab95962"
    "f3")
PIN_B = bytes.fromhex(
    "04678ddd10cd4fbd73b0f97f66e21efd161edf1524d71a7596dff2a37e3ce7e9"
    "922083c959a137aec9fd8dcc8b5b7ed25e791eebb322f8fcf3b5c009b2f29fdc"
    "db")
PINS = (PIN_A, PIN_B)

PRODUCTS = {
    "mw": ("elforeign/nfs-most-wanted-mac", "NFS-Most-Wanted-Native-Setup"),
    "carbon": ("elforeign/nfs-carbon-mac", "NFS-Carbon-Native-Setup"),
}


class ManifestError(ValueError):
    """Update proof is invalid or cannot be authenticated."""


@dataclass(frozen=True)
class Asset:
    name: str
    bytes: int
    sha256: str


@dataclass(frozen=True)
class Manifest:
    repo: str
    product: str
    version: str
    tag: str
    dmg: Asset
    checksum: Asset
    sequence: int = 0
    expires: int = 0
    retired: tuple = ()


@dataclass
class TrustState:
    sequence: int = 0
    retired: tuple = ()


def _decimal(text, maximum):
    if not re.fullmatch(r"0|[1-9][0-9]*", text) or len(text) > len(str(maximum)):
        raise ManifestError("Noncanonical or oversized integer")
    value = int(text)
    if value > maximum:
        raise ManifestError("Integer overflow")
    return value


def version_parts(version):
    """2–4 canonical uint32 decimal parts; return a zero-padded tuple of four."""
    if not isinstance(version, str) or len(version) > VERSION_MAX:
        raise ManifestError("Invalid version")
    parts = version.split(".")
    if not 2 <= len(parts) <= 4:
        raise ManifestError("Version needs 2–4 parts")
    values = tuple(_decimal(part, (1 << 32) - 1) for part in parts)
    return values + (0,) * (4 - len(values))


def compare_versions(a, b):
    """Return -1, 0 or 1; invalid versions raise instead of ranking as older."""
    x, y = version_parts(a), version_parts(b)
    return (x > y) - (x < y)


def _asset(text, expected):
    parts = text.split("|")
    if len(parts) != 3 or parts[0] != expected or not re.fullmatch(r"[0-9a-f]{64}", parts[2]):
        raise ManifestError("Unexpected asset name or SHA256")
    size = _decimal(parts[1], UINT64_MAX)
    if not size:
        raise ManifestError("Empty update asset")
    return Asset(parts[0], size, parts[2])


def _retired(text):
    ids = tuple(text.split(","))
    if (len(ids) > RETIRE_MAX or ids != tuple(sorted(set(ids)))
            or any(not re.fullmatch(r"[0-9a-f]{64}", key) for key in ids)):
        raise ManifestError("Malformed, repeated or unordered retired key fingerprint")
    return ids


def _lines(data):
    if not isinstance(data, bytes) or not 0 < len(data) <= MANIFEST_MAX or not data.endswith(b"\n"):
        raise ManifestError("Invalid manifest length or final LF")
    if any(c != 10 and not 32 <= c <= 126 for c in data):
        raise ManifestError("Manifest must be printable ASCII and LF")
    return data[:-1].decode("ascii").split("\n")


def parse(data, *, repo, product, tag):
    """Parse fixed ASCII/LF records bound to trusted caller expectations."""
    lines = _lines(data)
    if not 7 <= len(lines) <= 10 or lines[0] != "NFS-UPDATE-1":
        raise ManifestError("Invalid manifest records")
    fields = []
    for line, prefix in zip(lines[1:7], ("repo=", "product=", "version=", "tag=", "dmg=", "checksum=")):
        if not line.startswith(prefix):
            raise ManifestError("Missing or reordered manifest record")
        fields.append(line[len(prefix):])
    repository, game, version, signed_tag, dmg, checksum = fields
    if repository != repo or game != product or signed_tag != tag:
        raise ManifestError("Manifest identity does not match the requested update")
    fixed = PRODUCTS.get(game)
    if fixed is None or repository != fixed[0]:
        raise ManifestError("Unknown product or repository")
    version_parts(version)
    if signed_tag != "v" + version:
        raise ManifestError("Version and tag differ")
    sequence, expires, retired = 0, 0, ()
    extra = iter(lines[7:])
    line = next(extra, None)
    if line is not None:
        if not line.startswith("sequence=") or not (sequence := _decimal(line[9:], UINT64_MAX)):
            raise ManifestError("Expected a positive release sequence")
        line = next(extra, None)
    if line is not None and line.startswith("expires="):
        expires = _decimal(line[8:], UINT64_MAX)
        if not expires:
            raise ManifestError("Expected a positive expiry")
        line = next(extra, None)
    if line is not None and line.startswith("retire="):
        retired = _retired(line[7:])
        line = next(extra, None)
    if line is not None:
        raise ManifestError("Unexpected or repeated manifest record")
    name = f"{fixed[1]}-v{version}.dmg"
    return Manifest(repository, game, version, signed_tag,
                    _asset(dmg, name), _asset(checksum, name + ".sha256"),
                    sequence, expires, retired)


def serialize(manifest):
    """Return canonical wire bytes, including their signed final LF."""
    if not isinstance(manifest, Manifest):
        raise ManifestError("Expected a manifest")
    for asset in (manifest.dmg, manifest.checksum):
        if not isinstance(asset, Asset) or type(asset.bytes) is not int:
            raise ManifestError("Invalid asset")
    if (type(manifest.sequence) is not int or type(manifest.expires) is not int
            or not isinstance(manifest.retired, tuple)
            or any(not isinstance(key, str) for key in manifest.retired)):
        raise ManifestError("Invalid release sequence, expiry or retirement")
    if not manifest.sequence and (manifest.expires or manifest.retired):
        raise ManifestError("Expiry and retirement require a release sequence")
    try:
        data = (f"NFS-UPDATE-1\nrepo={manifest.repo}\nproduct={manifest.product}\n"
                f"version={manifest.version}\ntag={manifest.tag}\n"
                f"dmg={manifest.dmg.name}|{manifest.dmg.bytes}|{manifest.dmg.sha256}\n"
                f"checksum={manifest.checksum.name}|{manifest.checksum.bytes}|{manifest.checksum.sha256}\n")
        if manifest.sequence:
            data += f"sequence={manifest.sequence}\n"
        if manifest.expires:
            data += f"expires={manifest.expires}\n"
        if manifest.retired:
            data += "retire=" + ",".join(manifest.retired) + "\n"
        data = data.encode("ascii")
    except UnicodeError as error:
        raise ManifestError("Manifest must be ASCII") from error
    parse(data, repo=manifest.repo, product=manifest.product, tag=manifest.tag)
    return data


@lru_cache(maxsize=1)
def _frameworks():
    if sys.platform != "darwin":
        raise ManifestError("Signature verification requires macOS Security")
    try:
        cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        sec = ctypes.CDLL("/System/Library/Frameworks/Security.framework/Security")
        ptr = ctypes.c_void_p
        cf.CFDataCreate.argtypes = [ptr, ctypes.c_char_p, ctypes.c_long]
        cf.CFDataCreate.restype = ptr
        cf.CFDictionaryCreate.argtypes = [ptr, ctypes.POINTER(ptr), ctypes.POINTER(ptr), ctypes.c_long, ptr, ptr]
        cf.CFDictionaryCreate.restype = ptr
        cf.CFRelease.argtypes = [ptr]
        cf.CFRelease.restype = None
        sec.SecKeyCreateWithData.argtypes = [ptr, ptr, ctypes.POINTER(ptr)]
        sec.SecKeyCreateWithData.restype = ptr
        sec.SecKeyVerifySignature.argtypes = [ptr, ptr, ptr, ptr, ctypes.POINTER(ptr)]
        sec.SecKeyVerifySignature.restype = ctypes.c_bool
        return cf, sec
    except (OSError, AttributeError) as error:
        raise ManifestError("Cannot load signature verifier") from error


def verify_signature(data, signature, *, pins=PINS):
    """Return the pinned public point that authenticates the exact bytes.

    Unset/malformed slots cannot verify anything. CF Create/Copy ownership and
    CFError out parameters are released on both success and failure.
    """
    if not isinstance(data, bytes) or not 0 < len(data) <= MANIFEST_MAX:
        raise ManifestError("Invalid signed message length")
    if not isinstance(signature, bytes) or not 0 < len(signature) <= SIGNATURE_MAX:
        raise ManifestError("Invalid signature length")
    points = [pin for pin in pins if isinstance(pin, bytes) and len(pin) == 65 and pin[0] == 4]
    if not points:
        raise ManifestError("No configured publisher pin")
    cf, sec = _frameworks()
    ptr = ctypes.c_void_p

    def constant(library, name):
        return ptr.in_dll(library, name).value

    owned = []

    def keep(value):
        if not value:
            raise ManifestError("Cannot allocate signature verifier data")
        owned.append(value)
        return value

    def release_error(error):
        if error.value:
            cf.CFRelease(error)
            error.value = None

    try:
        message = keep(cf.CFDataCreate(None, data, len(data)))
        sig = keep(cf.CFDataCreate(None, signature, len(signature)))
        keys = (ptr * 2)(constant(sec, "kSecAttrKeyType"), constant(sec, "kSecAttrKeyClass"))
        values = (ptr * 2)(constant(sec, "kSecAttrKeyTypeECSECPrimeRandom"), constant(sec, "kSecAttrKeyClassPublic"))
        attrs = keep(cf.CFDictionaryCreate(None, keys, values, 2,
            ctypes.addressof(ctypes.c_byte.in_dll(cf, "kCFTypeDictionaryKeyCallBacks")),
            ctypes.addressof(ctypes.c_byte.in_dll(cf, "kCFTypeDictionaryValueCallBacks"))))
        algorithm = constant(sec, "kSecKeyAlgorithmECDSASignatureMessageX962SHA256")
        for pin in points:
            point = keep(cf.CFDataCreate(None, pin, len(pin)))
            error = ptr()
            key = sec.SecKeyCreateWithData(point, attrs, ctypes.byref(error))
            release_error(error)
            if not key:
                continue
            owned.append(key)
            valid = sec.SecKeyVerifySignature(key, algorithm, message, sig, ctypes.byref(error))
            release_error(error)
            if valid:
                return pin
    except (OSError, AttributeError) as error:
        raise ManifestError("Signature verification unavailable") from error
    finally:
        for value in reversed(owned):
            cf.CFRelease(value)
    raise ManifestError("Publisher signature does not match")


def _authenticate(data, signature, *, repo, product, tag, pins):
    manifest = parse(data, repo=repo, product=product, tag=tag)
    pin = verify_signature(data, signature, pins=pins)
    return manifest, hashlib.sha256(pin).hexdigest()


def _accept(manifest, signer, state, now):
    if signer in state.retired:
        raise ManifestError("The release signing key has been retired.")
    if manifest.sequence < state.sequence:
        raise ManifestError("Update replay: the release sequence is older than one already verified.")
    if now is None:
        now = int(time.time())
        if now < 0:
            now = UINT64_MAX
    if manifest.expires and now >= manifest.expires:
        raise ManifestError("The signed update manifest has expired.")
    if signer in manifest.retired:
        raise ManifestError("A release signing key cannot retire its own key.")
    retired = tuple(sorted(set(state.retired).union(manifest.retired)))
    if len(retired) > RETIRE_MAX:
        raise ManifestError("Too many retired release signing keys.")
    state.sequence, state.retired = manifest.sequence, retired


def verify(data, signature, *, repo, product, tag, pins=PINS, state=None, now=None):
    """Authenticate a manifest and apply the policy to an optional in-memory state."""
    manifest, signer = _authenticate(data, signature, repo=repo, product=product, tag=tag, pins=pins)
    _accept(manifest, signer, state if state is not None else TrustState(), now)
    return manifest


_DIRECTORY_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
_FILE_FLAGS = os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
_STATE_ERROR = "Cannot access the saved update trust state. Check Application Support permissions."


def _trust_directory(support, create):
    if support is None:
        support = Path.home() / "Library/Application Support/NFSMW-Setup"
    folder = support / "update-trust"
    if create:
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        directory = os.open(folder, _DIRECTORY_FLAGS)
    except FileNotFoundError:
        if create:
            raise
        return None
    try:
        _private(os.fstat(directory), stat.S_ISDIR)
    except (OSError, ManifestError):
        os.close(directory)
        raise
    return directory


def _private(info, kind):
    if (not kind(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077
            or kind is stat.S_ISREG and info.st_nlink != 1):
        raise ManifestError(_STATE_ERROR)


def _read_state(directory, name, product):
    try:
        fd = os.open(name, os.O_RDONLY | _FILE_FLAGS, dir_fd=directory)
    except FileNotFoundError:
        return TrustState()
    with os.fdopen(fd, "rb") as source:
        _private(os.fstat(fd), stat.S_ISREG)
        lines = _lines(source.read(MANIFEST_MAX + 1))
    if (not 3 <= len(lines) <= 4 or lines[:2] != ["NFS-UPDATE-STATE-1", f"product={product}"]
            or not lines[2].startswith("sequence=")):
        raise ManifestError("Invalid saved update trust state.")
    sequence = _decimal(lines[2][9:], UINT64_MAX)
    if not sequence or len(lines) == 4 and not lines[3].startswith("retire="):
        raise ManifestError("Invalid saved update trust state.")
    return TrustState(sequence, _retired(lines[3][7:]) if len(lines) == 4 else ())


def _write_state(directory, name, product, state):
    raw = f"NFS-UPDATE-STATE-1\nproduct={product}\nsequence={state.sequence}\n"
    if state.retired:
        raw += "retire=" + ",".join(state.retired) + "\n"
    temporary = ".trust-" + secrets.token_hex(16) + ".tmp"
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | _FILE_FLAGS, 0o600, dir_fd=directory)
    try:
        with os.fdopen(fd, "wb") as output:
            output.write(raw.encode("ascii"))
            output.flush()
            os.fchmod(fd, 0o600)
            os.fsync(fd)
        os.replace(temporary, name, src_dir_fd=directory, dst_dir_fd=directory)
    except BaseException:
        os.unlink(temporary, dir_fd=directory)
        raise
    os.fsync(directory)


def verify_for_update(data, signature, *, repo, product, tag, pins=PINS, support=None, now=None):
    """Verify and durably advance the per-product state shared with the native updater."""
    manifest, signer = _authenticate(data, signature, repo=repo, product=product, tag=tag, pins=pins)
    name = product + ".state"
    try:
        directory = _trust_directory(support, create=bool(manifest.sequence))
        if directory is None:
            _accept(manifest, signer, TrustState(), now)
            return manifest
        try:
            if not manifest.sequence:
                # A legacy proof only reads an atomically replaced snapshot.
                _accept(manifest, signer, _read_state(directory, name, product), now)
                return manifest
            lock = os.open(product + ".lock", os.O_RDWR | os.O_CREAT | _FILE_FLAGS, 0o600, dir_fd=directory)
            try:
                _private(os.fstat(lock), stat.S_ISREG)
                fcntl.flock(lock, fcntl.LOCK_EX)
                state = _read_state(directory, name, product)
                before = (state.sequence, state.retired)
                _accept(manifest, signer, state, now)
                if before != (state.sequence, state.retired):
                    _write_state(directory, name, product, state)
            finally:
                os.close(lock)
        finally:
            os.close(directory)
    except OSError as error:
        raise ManifestError(_STATE_ERROR) from error
    return manifest


def require_legacy_bootstrap(product, *, support=None):
    """The unsigned staging bridge closes when a signed sequence is recorded."""
    if product not in PRODUCTS:
        raise ManifestError("Unknown product")
    try:
        directory = _trust_directory(support, create=False)
        if directory is not None:
            try:
                if _read_state(directory, product + ".state", product).sequence:
                    raise ManifestError("Signed update proof is required after a sequenced release was verified.")
            finally:
                os.close(directory)
    except OSError as error:
        raise ManifestError(_STATE_ERROR) from error


def asset_matches(asset, size, sha256):
    """Check independently computed asset metadata against the signed values."""
    return (isinstance(asset, Asset) and type(size) is int and asset.bytes == size
            and isinstance(sha256, str) and re.fullmatch(r"[0-9a-f]{64}", sha256) is not None
            and asset.sha256 == sha256)


def verify_asset(path, asset):
    """Stream a retained asset and refuse changed size or SHA256."""
    digest, size = hashlib.sha256(), 0
    try:
        with open(path, "rb") as source:
            for block in iter(lambda: source.read(65536), b""):
                size += len(block)
                if size > asset.bytes:
                    raise ManifestError("Asset exceeds signed size")
                digest.update(block)
    except OSError as error:
        raise ManifestError("Cannot read update asset") from error
    if not asset_matches(asset, size, digest.hexdigest()):
        raise ManifestError("Asset does not match signed size/SHA256")
    return True

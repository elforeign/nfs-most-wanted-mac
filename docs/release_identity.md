# Release identity

Use these fields in each release's notes.

| Field | Value |
| --- | --- |
| Product and version | `<product> <version>` |
| Public source commit | `<full commit ID>` |
| Setup disk image | `<DMG filename>` |
| Setup disk image SHA-256 | `<64 lowercase hex digits>` |
| Manifest sequence | `<positive sequence for this product>` |
| Manifest signing key fingerprint | `<SHA-256 fingerprint>` |
| Other trusted public key fingerprints | `<SHA-256 fingerprints>` |
| Retired public key fingerprints | `<SHA-256 fingerprints, or none>` |

## Verify a release

Download the DMG, `.sha256`, `.manifest`, and `.manifest.sig` from the
same official release. Run `shasum -a 256 "path/to/Setup.dmg"` and compare its
output with the DMG SHA-256 in that release's notes.

From the public source archive for the published commit, run the following on
macOS with Python 3. Replace the DMG path, product (`mw` or `carbon`) and
version with the values for the release. Compare the printed fingerprint with
the manifest signing key fingerprint in the release notes. The fingerprint is
SHA-256 of the 65-byte uncompressed P-256 public point.

```sh
python3 -I - "/path/to/Setup.dmg" "<product>" "<version>" <<'PY'
import hashlib
from pathlib import Path
import sys

sys.path.insert(0, str(Path.cwd() / "tools"))
from setup_kit import update_manifest

dmg = Path(sys.argv[1])
product, version = sys.argv[2:]
wire = dmg.with_name(dmg.name + ".manifest").read_bytes()
sig = dmg.with_name(dmg.name + ".manifest.sig").read_bytes()
pin = update_manifest.verify_signature(wire, sig)
proof = update_manifest.parse(wire, repo=update_manifest.PRODUCTS[product][0],
                              product=product, tag="v" + version)
if dmg.name != proof.dmg.name:
    sys.exit("Setup filename differs from the signed manifest")
update_manifest.verify_asset(dmg, proof.dmg)
update_manifest.verify_asset(dmg.with_name(proof.checksum.name), proof.checksum)
print(hashlib.sha256(pin).hexdigest())
PY
```

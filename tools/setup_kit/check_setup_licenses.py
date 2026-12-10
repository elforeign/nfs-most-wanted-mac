#!/usr/bin/env python3
"""Check the license inventory against the staged release Setup payload."""
import argparse
from email.parser import BytesHeaderParser
import json
from pathlib import Path, PurePosixPath
import re
import sys
import tarfile
import zipfile


INVENTORY = 'media/licenses/INVENTORY.md'


def inventory_rows(source):
    rows = {}
    for line in (source / INVENTORY).read_text(encoding='utf-8').splitlines():
        if not line.startswith('| `'):
            continue
        name, version, license_name, locations = (cell.strip() for cell in line.split('|')[1:-1])
        name = name.strip('`')
        paths = re.findall(r'`([^`]+)`', locations)
        if not name or name in rows or not version or not license_name or not paths:
            raise ValueError(f'invalid or duplicate inventory row: {name}')
        rows[name] = version, paths
    return rows


def relative_path(value):
    path = PurePosixPath(value)
    if not path.parts or path.is_absolute() or '..' in path.parts:
        raise ValueError(f'invalid license location: {value}')
    return path


def read_license(resources, source, location):
    archive, _, member = location.partition('!')
    if archive == 'source.tar.gz' and member:
        return (source / relative_path(member)).read_bytes()
    path = resources / relative_path(archive)
    if not member:
        return path.read_bytes()
    member = str(relative_path(member))
    if path.suffix == '.whl':
        with zipfile.ZipFile(path) as wheel:
            return wheel.read(member)
    with tarfile.open(path) as bundle:
        text = bundle.extractfile(member)
        if text is None:
            raise ValueError(f'not a file: {location}')
        return text.read()


def package_name(name):
    return re.sub(r'[-_.]+', '-', name.lower())


def check(resources, source):
    lock = json.loads((resources / 'deps.lock.json').read_text())
    rows = inventory_rows(source)
    pins = [*lock['wheels'], *lock['sources']]
    required = {'cpython': lock['python']['version'],
                **{package_name(pin['name']): pin['version'] for pin in pins}}
    package_paths = {}
    installed = {}
    for dist in sorted(resources.glob('python/lib/python*/site-packages/*.dist-info')):
        data = BytesHeaderParser().parsebytes((dist / 'METADATA').read_bytes())
        if not data['Name'] or not data['Version']:
            raise ValueError(f'missing package name or version in {dist.name}/METADATA')
        name = package_name(data['Name'])
        if name in installed:
            raise ValueError(f'duplicate installed package: {name}')
        installed[name] = data['Version']
        package_paths[name] = dist.relative_to(resources).as_posix() + '/'
        # Modern metadata includes vendored license files as well as the package license.
        for license_file in data.get_all('License-File', []):
            license_path = relative_path(license_file)
            if not any(path.is_file() and path.read_bytes().strip()
                       for path in (dist / license_path, dist / 'licenses' / license_path)):
                raise ValueError(f'missing license text for {name}: {license_file}')
    for wheel in sorted(resources.glob('python/lib/python*/ensurepip/_bundled/*.whl')):
        name, version, *_ = wheel.name.split('-')
        name = 'ensurepip-' + package_name(name)
        required[name] = version
        package_paths[name] = wheel.relative_to(resources).as_posix() + '!'
    for pin in lock['wheels']:
        if installed.get(package_name(pin['name'])) != pin['version']:
            raise ValueError(f"missing pinned installed wheel: {pin['name']} {pin['version']}")
    required.update(installed)
    for name, version in required.items():
        if name not in rows:
            raise ValueError(f'missing inventory row for {name} {version}')
        recorded, locations = rows[name]
        if recorded != version:
            raise ValueError(f'inventory version for {name}: expected {version}, got {recorded}')
        if name in package_paths and not any(path.startswith(package_paths[name]) for path in locations):
            raise ValueError(f'no package license location for {name}')
    checked = set()
    for name, (_, locations) in rows.items():
        for location in locations:
            if location in checked:
                continue
            try:
                if not read_license(resources, source, location).strip():
                    raise ValueError('empty license text')
            except (OSError, KeyError, ValueError, tarfile.TarError, zipfile.BadZipFile) as err:
                raise ValueError(f'missing license text for {name}: {location}') from err
            checked.add(location)
    return len(rows), len(checked)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('resources', type=Path, help='Setup.app Contents/Resources')
    parser.add_argument('source', type=Path, help='extracted source.tar.gz')
    args = parser.parse_args()
    try:
        rows, texts = check(args.resources, args.source)
    except (OSError, ValueError) as err:
        print(f'Setup license inventory: {err}', file=sys.stderr)
        return 1
    print(f'Setup license inventory: {rows} rows, {texts} license locations verified')
    return 0


if __name__ == '__main__':
    sys.exit(main())

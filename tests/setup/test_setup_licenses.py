#!/usr/bin/env python3
"""Offline Setup inventory check with a missing row and missing text as controls."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    'check_setup_licenses', ROOT / 'tools/setup_kit/check_setup_licenses.py')
licenses = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(licenses)


class SetupLicenses(unittest.TestCase):
    def test_repository_inventory_matches_pins(self):
        rows = licenses.inventory_rows(ROOT)
        lock = json.loads((ROOT / 'tools/installer/deps.lock.json').read_text())
        self.assertEqual(rows['cpython'][0], lock['python']['version'])
        for pin in (*lock['sources'], *lock['wheels']):
            self.assertEqual(rows[pin['name']][0], pin['version'])
        for _, locations in rows.values():
            for location in locations:
                if location.startswith('source.tar.gz!'):
                    self.assertTrue(licenses.read_license(ROOT, ROOT, location).strip())

    def test_fails_closed_on_shipped_packages(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / 'source'
            resources = root / 'resources'

            def write(path, data):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(data)

            def row(name, version, path):
                return f'| `{name}` | {version} | MIT | `{path}` |\n'

            write(resources / 'deps.lock.json', json.dumps({
                'python': {'version': '3.12.15'},
                'wheels': [{'name': 'Example_Name', 'version': '1.0'}],
                'sources': [],
            }))
            python = 'python/lib/python3.12'
            dist = f'{python}/site-packages/example_name-1.0.dist-info'
            wheel = f'{python}/ensurepip/_bundled/pip-25.0.1-py3-none-any.whl'
            write(resources / f'{dist}/METADATA', 'Name: Example-Name\nVersion: 1.0\n')
            write(resources / f'{python}/LICENSE.txt', 'Runtime terms')
            (resources / wheel).parent.mkdir(parents=True)
            with zipfile.ZipFile(resources / wheel, 'w') as archive:
                archive.writestr('pip-25.0.1.dist-info/LICENSE.txt', 'Wheel terms')
            inventory = source / licenses.INVENTORY
            runtime = row('cpython', '3.12.15', f'{python}/LICENSE.txt')
            package = row('example-name', '1.0', f'{dist}/LICENSE')
            bundled = row('ensurepip-pip', '25.0.1', f'{wheel}!pip-25.0.1.dist-info/LICENSE.txt')

            write(inventory, runtime + bundled)
            with self.assertRaisesRegex(ValueError, 'missing inventory row for example-name'):
                licenses.check(resources, source)
            write(inventory, runtime + package)
            with self.assertRaisesRegex(ValueError, 'missing inventory row for ensurepip-pip'):
                licenses.check(resources, source)
            write(inventory, runtime + package + bundled)
            for missing in (None, ' \n'):
                if missing is not None:
                    write(resources / f'{dist}/LICENSE', missing)
                with self.assertRaisesRegex(ValueError, 'missing license text for example-name'):
                    licenses.check(resources, source)
            write(resources / f'{dist}/LICENSE', 'Package terms')
            self.assertEqual(licenses.check(resources, source), (3, 3))


if __name__ == '__main__':
    unittest.main()

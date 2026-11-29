#!/usr/bin/env python3
"""Offline release-assembly tests; no Apple account, signing or network."""
import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('package_preview', Path(__file__).with_name('package-design-preview.py'))
pack = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pack)


class DistributionTests(unittest.TestCase):
    def test_assemble_only_reviewed_inputs_and_never_overwrite(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            binary = root / 'harness-nano'
            binary.write_bytes(b'synthetic executable')
            binary.chmod(0o755)
            notice = root / 'LICENSE'
            notice.write_text('synthetic notice')
            (root / 'unrelated.txt').write_text('not a release input')
            app = root / 'out' / 'Harness Design Preview.app'
            pack.assemble_distribution(app, binary, '1.2.3', [(notice, Path('LICENSE'))])
            contents = app / 'Contents'
            info = plistlib.loads((contents / 'Info.plist').read_bytes())
            self.assertEqual(info['CFBundleIdentifier'], 'com.codegraff.harness.design-preview')
            self.assertEqual(info['CFBundleExecutable'], 'harness-design-preview')
            self.assertEqual((contents / 'MacOS' / info['CFBundleExecutable']).read_bytes(), binary.read_bytes())
            self.assertEqual((contents / 'Resources/LICENSE').read_bytes(), notice.read_bytes())
            self.assertFalse(any(p.name == 'unrelated.txt' for p in app.rglob('*')))
            with self.assertRaises(FileExistsError):
                pack.assemble_distribution(app, binary, '2.0.0', [(notice, Path('LICENSE'))])
            self.assertEqual(plistlib.loads((contents / 'Info.plist').read_bytes())['CFBundleVersion'], '1.2.3')

    def test_rejects_build_machine_paths_and_private_keys(self):
        pack.review_bytes(b'/cargo/registry/src/example', b'/private/build-home')
        for unsafe in (b'/private/build-home/project', b'/Users/example/build', b'-----BEGIN PRIVATE KEY-----\nEXAMPLE'):
            with self.subTest(unsafe=unsafe), self.assertRaises(ValueError):
                pack.review_bytes(unsafe, b'/private/build-home')

    def test_missing_notice_prevents_bundle_assembly(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            app = root / 'out' / 'Harness Design Preview.app'
            binary = root / 'binary'
            binary.write_bytes(b'synthetic')
            with self.assertRaises(FileNotFoundError):
                pack.assemble_distribution(app, binary, '1.2.3', [(root / 'absent', Path('LICENSE'))])
            self.assertFalse(app.exists())


if __name__ == '__main__':
    unittest.main()

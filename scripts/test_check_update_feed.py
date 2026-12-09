#!/usr/bin/env python3
"""Tests for scripts/check_update_feed.py, including the 0.2.262 -> 0.2.266
bug where the renamed CLI's output no longer matched the old app."""
from __future__ import annotations

import datetime
import hashlib
import io
import json
import os
import sys
import tarfile
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_update_feed as feed  # noqa: E402

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey  # noqa: E402
from cryptography.hazmat.primitives import serialization  # noqa: E402

VERSION = "0.2.300"


def legacy_classify(exited_zero: bool, stdout: str) -> str:
    """The 0.2.262 app's `classifyUpdateOutput` (view_updates.zig)."""
    if exited_zero and "relaunch Harness to finish" in stdout:
        return "installed"
    if exited_zero and "is up to date" in stdout:
        return "up_to_date"
    return "failed"


def legacy_confirmed(outcome: str, disk_version: str | None, stdout: str) -> str | None:
    """The 0.2.262 app's `confirmedAppVersion`."""
    if disk_version is None:
        return None
    if outcome == "installed":
        return disk_version
    if outcome == "up_to_date":
        first = next((l.strip() for l in stdout.splitlines() if l.strip()), "")
        expected = f"Harness {disk_version} is up to date (latest: {disk_version})."
        return disk_version if first == expected else None
    return None


def app_plist(bundle_id: str = "harness.codegraff.app", executable: str = "harness-nano") -> bytes:
    import plistlib
    return plistlib.dumps({"CFBundleIdentifier": bundle_id, "CFBundleExecutable": executable,
                           "CFBundleName": "CodeGraff"})


def write_app_tarball(path: str, cli: bytes = b"relaunch Harness to finish.", top: str = "Harness.app",
                      plist: bytes | None = None, nano: bool = True, extra: str | None = None):
    plist = app_plist() if plist is None else plist
    entries = [(f"{top}/Contents/MacOS/harness", cli), (f"{top}/Contents/Info.plist", plist)]
    if nano:
        entries.append((f"{top}/Contents/MacOS/harness-nano", b"nano"))
    if extra:
        entries.append((extra, b"x"))
    with tarfile.open(path, "w:gz") as tar:
        for name, data in entries:
            info = tarfile.TarInfo(name)
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))


def make_feed(tmp: str, version: str = VERSION, cli: bytes = b"relaunch Harness to finish.", drop=None,
              bad_sig=False, key: Ed25519PrivateKey | None = None):
    key = key or Ed25519PrivateKey.generate()
    assets = os.path.join(tmp, "dist")
    os.makedirs(assets, exist_ok=True)
    names = [p.format(v=version) for p in feed.LEGACY_ASSETS] + [f"CodeGraff-macos-arm64.dmg"]
    app = os.path.join(assets, f"harness-{version}-macos-arm64-app.tar.gz")
    write_app_tarball(app, cli)
    files = {}
    for n in names:
        p = os.path.join(assets, n)
        if not os.path.exists(p):
            open(p, "wb").write(n.encode())
        files[n] = {"sha256": hashlib.sha256(open(p, "rb").read()).hexdigest()}
    if drop:
        files.pop(drop)
    manifest = {"version": version, "files": files}
    sig = key.sign(feed.manifest_message(manifest)).hex()
    manifest["sig"] = ("0" * 128) if bad_sig else sig
    pub = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    return manifest, assets, app, pub


def hasher(assets):
    return lambda name: (
        hashlib.sha256(open(os.path.join(assets, name), "rb").read()).hexdigest()
        if os.path.isfile(os.path.join(assets, name)) else None
    )


class TarballLayoutTests(unittest.TestCase):
    """Shipped updaters (0.2.262 on) stage only a top-level Harness.app."""

    def errors_for(self, **kw):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "app.tar.gz")
            write_app_tarball(path, **kw)
            return feed.tarball_layout_errors(path)

    def test_harness_app_layout_passes(self):
        self.assertEqual(self.errors_for(), [])

    def test_codegraff_app_top_level_fails(self):
        errors = self.errors_for(top="CodeGraff.app")
        self.assertTrue(any("top-level Harness.app" in e for e in errors), errors)
        self.assertTrue(any("harness-nano" in e for e in errors), errors)

    def test_second_top_level_entry_fails(self):
        errors = self.errors_for(extra="CodeGraff.app/Contents/Info.plist")
        self.assertTrue(any("CodeGraff.app" in e for e in errors), errors)

    def test_missing_gui_executable_fails(self):
        errors = self.errors_for(nano=False)
        self.assertTrue(any("harness-nano" in e for e in errors), errors)

    def test_changed_bundle_id_fails(self):
        errors = self.errors_for(plist=app_plist(bundle_id="com.codegraff.app"))
        self.assertTrue(any("bundle ID" in e for e in errors), errors)

    def test_changed_executable_fails(self):
        errors = self.errors_for(plist=app_plist(executable="codegraff"))
        self.assertTrue(any("CFBundleExecutable" in e for e in errors), errors)

    def test_layout_error_fails_the_feed_check_without_a_waiver(self):
        with tempfile.TemporaryDirectory() as tmp:
            m, assets, app, pub = make_feed(tmp)
            write_app_tarball(app, top="CodeGraff.app")
            errors, _ = feed.check(m, VERSION, lambda _n: None, pub, app_tarball=app,
                                   waivers={"cli-legacy-protocol": {"expires": "2999-01-01", "reason": "t"}})
        self.assertTrue(any("top-level Harness.app" in e for e in errors), errors)


class FeedCheckTests(unittest.TestCase):
    def run_check(self, **kw):
        with tempfile.TemporaryDirectory() as tmp:
            m, assets, app, pub = make_feed(tmp, **{k: v for k, v in kw.items() if k in ("version", "cli", "drop", "bad_sig")})
            version = kw.get("version", VERSION)
            if "manifest_edit" in kw:
                kw["manifest_edit"](m)
            return feed.check(m, version, hasher(assets), pub, app_tarball=app, waivers=kw.get("waivers", {}))

    def test_good_feed_passes(self):
        errors, warnings = self.run_check()
        self.assertEqual((errors, warnings), ([], []))

    def test_missing_legacy_asset_fails(self):
        errors, _ = self.run_check(drop=f"harness-{VERSION}-macos-arm64-app.tar.gz")
        self.assertTrue(any("macos-arm64-app.tar.gz" in e and "does not list" in e for e in errors), errors)

    def test_missing_stable_alias_fails(self):
        errors, _ = self.run_check(drop="Harness-macos-arm64.dmg")
        self.assertTrue(any("Harness-macos-arm64.dmg" in e for e in errors), errors)

    def test_bad_signature_fails(self):
        errors, _ = self.run_check(bad_sig=True)
        self.assertTrue(any("sig" in e for e in errors), errors)

    def test_signature_from_other_key_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            m, assets, app, _pub = make_feed(tmp)
            other = Ed25519PrivateKey.generate().public_key().public_bytes(
                serialization.Encoding.Raw, serialization.PublicFormat.Raw)
            errors, _ = feed.check(m, VERSION, hasher(assets), other, waivers={})
        self.assertTrue(any("release_verify_key" in e for e in errors), errors)

    def test_sha_mismatch_fails(self):
        def edit(m):
            m["files"][f"harness-{VERSION}-linux-x86_64.tar.gz"]["sha256"] = "0" * 64
        errors, _ = self.run_check(manifest_edit=edit)
        self.assertTrue(any("sha256" in e for e in errors), errors)

    def test_listed_file_missing_from_assets_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            m, assets, app, pub = make_feed(tmp)
            os.remove(os.path.join(assets, f"harness-{VERSION}-windows-x86_64.zip"))
            errors, _ = feed.check(m, VERSION, hasher(assets), pub, waivers={})
        self.assertTrue(any("not found" in e for e in errors), errors)

    def test_wrong_version_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            m, assets, app, pub = make_feed(tmp)
            errors, _ = feed.check(m, "9.9.9", hasher(assets), pub, waivers={})
        self.assertTrue(any("is not '9.9.9'" in e for e in errors), errors)


class LegacyCliProtocolTests(unittest.TestCase):
    """Regression for 0.2.262 'The installer found no matching update'."""

    def test_old_app_accepts_the_old_cli_lines(self):
        out = "Harness 0.2.266 is up to date (latest: 0.2.266).\n"
        self.assertEqual(legacy_confirmed(legacy_classify(True, out), "0.2.266", out), "0.2.266")
        done = "updated /Applications/Harness.app \u2014 relaunch Harness to finish.\n"
        self.assertEqual(legacy_classify(True, done), "installed")

    def test_old_app_rejects_the_renamed_cli_lines(self):
        # What the 0.2.266 CLI prints once the bundle is already swapped. The old app
        # classifies it as a no-op, cannot confirm the version, and reports
        # "The installer found no matching update".
        out = "CodeGraff 0.2.266 is up to date (latest: 0.2.266).\n"
        self.assertEqual(legacy_classify(True, out), "up_to_date")
        self.assertIsNone(legacy_confirmed("up_to_date", "0.2.266", out))
        done = "updated /Applications/Harness.app \u2014 relaunch CodeGraff to finish.\n"
        self.assertEqual(legacy_classify(True, done), "failed")

    def test_gate_fails_when_cli_drops_legacy_lines(self):
        errors, warnings = self_check(cli=b"relaunch CodeGraff to finish.", waivers={})
        self.assertTrue(any("cli-legacy-protocol" in e for e in errors), errors)
        self.assertEqual(warnings, [])

    def test_gate_passes_with_live_waiver(self):
        waiver = {"cli-legacy-protocol": {"reason": "known", "expires": "2999-01-01"}}
        errors, warnings = self_check(cli=b"relaunch CodeGraff to finish.", waivers=waiver)
        self.assertEqual(errors, [])
        self.assertTrue(any("waived until 2999-01-01" in w for w in warnings), warnings)

    def test_expired_waiver_is_ignored(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "w.json")
            json.dump({"cli-legacy-protocol": {"reason": "x", "expires": "2020-01-01"}}, open(path, "w"))
            self.assertEqual(feed.load_waivers(path, today=datetime.date(2026, 12, 6)), {})
            self.assertIn("cli-legacy-protocol",
                          feed.load_waivers(path, today=datetime.date(2019, 1, 1)))

    def test_shipped_waiver_file_is_well_formed(self):
        w = json.load(open(feed.WAIVERS))
        for wid, entry in w.items():
            self.assertIn(wid, feed.LEGACY_CLI_MARKERS)
            self.assertTrue(entry["reason"])
            datetime.date.fromisoformat(entry["expires"])


def self_check(cli: bytes, waivers: dict):
    with tempfile.TemporaryDirectory() as tmp:
        m, assets, app, pub = make_feed(tmp, cli=cli)
        return feed.check(m, VERSION, hasher(assets), pub, app_tarball=app, waivers=waivers)


class KeyTests(unittest.TestCase):
    def test_release_verify_key_parses_from_updates_host(self):
        key = feed.release_verify_key()
        self.assertEqual(len(key), 32)
        self.assertEqual(key.hex(), "811b3c0421341b27dfbd46d090c2995d7ae57076162ce777390d12b2a5e5a8e1")


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Offline regression tests for first-install Computer Use discovery."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


CHECK = Path(__file__).resolve().with_name("check-graff-computer-use.py")
READY = {
    "name": "nanocua", "source": "shipped", "transport": "stdio", "origin": "harness",
    "enabled": True, "state": "ready", "auth": "none", "toolCount": 1,
    "tools": [{"name": "list_apps", "description": "List apps"}],
}


def report(**changes):
    return json.dumps({"version": 1, "servers": [{**READY, **changes}]})


class ComputerUsePackagingTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.app = self.root / "Harness Dev.app"
        self.record = self.root / "probe.json"
        self.config = self.root / ".mcp.json"
        self.config.write_text('{"mcpServers":{}}')
        self.graff = self.app / "Contents/Resources/bin/graff"
        self.graff.parent.mkdir(parents=True)
        self.alias = self.graff.parent / "nanocua.app/Contents/MacOS/nanocua"
        harness = self.app / "Contents/MacOS/harness"
        harness.parent.mkdir()
        harness.write_text("#!/bin/sh\nexit 0\n")
        harness.chmod(0o755)

    def check(self, stdout, status=0, stderr="", *, stage=False, legacy=False):
        self.graff.write_text(f"""#!{sys.executable}
import json, os, sys
from pathlib import Path
home = Path(os.environ['HOME'])
link = home / 'Applications/Harness.app'
Path({str(self.record)!r}).write_text(json.dumps(dict(
    args=sys.argv[1:], cwd=os.getcwd(), home=str(home.resolve()),
    linked=link.is_symlink() and str(link.resolve()),
    override=os.environ.get('GRAFF_MCP_CONFIG'),
    socket=os.environ.get('NANOCUA_SOCKET'),
    no_launch=os.environ.get('HARNESS_CUA_NO_LAUNCH'),
)))
if {legacy!r} and not Path({str(self.alias)!r}).is_file():
    sys.exit("error: mcp reconnect: nanocua.app is not installed")
print({stdout!r})
print({stderr!r}, file=sys.stderr)
sys.exit({status})
""")
        self.graff.chmod(0o755)
        return subprocess.run(
            [sys.executable, str(CHECK), *(["--stage"] if stage else []), str(self.app)], cwd=self.root,
            env={"PATH": os.defpath, "HOME": str(self.root), "GRAFF_MCP_CONFIG": str(self.config)},
            text=True, capture_output=True, timeout=10,
        )

    def assert_rejected(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("GRAFF_BINARY", result.stderr)
        self.assertIn("nanocua", result.stderr.lower())
        self.assertNotIn("Traceback", result.stderr)

    def test_reconnects_in_isolation(self):
        result = self.check(report())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.record.exists(), "staged Graff was never invoked")
        probe = json.loads(self.record.read_text())
        self.assertEqual(probe["args"], ["mcp", "reconnect", "nanocua", "--json"])
        self.assertEqual(probe["linked"], str(self.app))
        self.assertFalse(probe["override"])
        self.assertNotEqual(probe["cwd"], str(self.root))
        self.assertNotEqual(probe["home"], str(self.root))
        self.assertEqual(probe["cwd"], probe["home"])
        self.assertTrue(probe["socket"])
        self.assertEqual(Path(probe["socket"]).parent, Path(probe["home"]))
        self.assertEqual(probe["no_launch"], "1")
        self.assertFalse(Path(probe["home"]).exists())

    def test_dev_launch_uses_staged_graff_and_private_socket(self):
        # Exercise the LaunchServices arguments without building, signing or
        # opening an app. A managed Graff cannot locate a target/macos-dev host.
        script = CHECK.with_name("run-macos-dev.sh").read_text()
        launch = script[script.index("OPEN_ENV=("):script.index("exec open ")]
        self.graff.touch(mode=0o755)
        data = self.root / "Dev data"
        for override in ["", "/custom/graff"]:
            result = subprocess.run(
                ["bash", "-eu", "-c", launch + 'printf "%s\\n" "${OPEN_ENV[@]}"'],
                check=True, text=True, capture_output=True,
                env={
                    "PATH": "/usr/bin:/bin", "HOME": str(self.root),
                    "DATA_DIR": str(data), "IPC_PORT": "49999",
                    "CONTENTS": str(self.app / "Contents"),
                    "GRAFF_BINARY": str(self.graff), "GRAFF_EXECUTABLE": override,
                },
            )
            args = result.stdout.splitlines()
            self.assertIn("GRAFF_EXECUTABLE=" + (override or str(self.graff)), args)
            self.assertIn(f"NANOCUA_SOCKET={data}/cua.sock", args)

    def test_legacy_graff(self):
        self.assert_rejected(self.check("", 1, "error: mcp reconnect: nanocua.app is not installed"))

    def test_native_stage_needs_no_alias(self):
        result = self.check(report(), stage=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.graff.parent / "nanocua.app").exists())

    def test_release_stage_probes_the_private_alias(self):
        output = report(origin="nanocua")
        self.assert_rejected(self.check(output, legacy=True))
        self.assertFalse(self.alias.is_symlink())
        for stage in (True, True, False):
            result = self.check(output, stage=stage, legacy=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(os.readlink(self.alias), "../../../../../MacOS/harness")
            self.assertTrue(self.alias.samefile(self.app / "Contents/MacOS/harness"))

    def test_release_check_refuses_foreign_alias(self):
        self.alias.parent.mkdir(parents=True)
        self.alias.write_text("keep me")
        output = report(origin="nanocua")
        for stage in (False, True):
            self.assert_rejected(self.check(output, stage=stage))
            self.assertEqual(self.alias.read_text(), "keep me")
        self.alias.unlink()
        self.alias.symlink_to(self.graff)
        self.assert_rejected(self.check(output, stage=True))
        self.assertEqual(self.alias.readlink(), self.graff)

    def test_release_check_requires_ready_shipped_tool(self):
        self.alias.parent.mkdir(parents=True)
        self.alias.symlink_to("../../../../../MacOS/harness")
        for change in [{"source": "project"}, {"enabled": False}, {"state": "unknown"}, {"tools": []}]:
            with self.subTest(change=change):
                self.assert_rejected(self.check(report(origin="nanocua", **change)))

    def test_release_refuses_redirected_alias_parent(self):
        outside = self.root / "outside"
        outside.mkdir()
        (self.graff.parent / "nanocua.app").symlink_to(outside, target_is_directory=True)
        self.assert_rejected(self.check(report(origin="nanocua"), stage=True, legacy=True))
        self.assertFalse(self.record.exists())
        self.assertEqual(list(outside.iterdir()), [])

    def test_release_requires_a_real_bundled_cli(self):
        host = self.app / "Contents/MacOS/harness"
        outside = self.root / "outside"
        host.parent.rename(outside)
        for case in ("missing", "linked executable", "linked directory"):
            with self.subTest(case=case):
                if case == "linked executable":
                    host.parent.mkdir()
                    host.symlink_to(outside / "harness")
                elif case == "linked directory":
                    host.unlink()
                    host.parent.rmdir()
                    host.parent.symlink_to(outside, target_is_directory=True)
                self.assert_rejected(self.check(report(origin="nanocua"), stage=True, legacy=True))
                self.assertFalse(self.alias.is_symlink())
                self.assertFalse(self.record.exists())

    def test_release_does_not_retry_unrelated_failure(self):
        self.assert_rejected(self.check("", 1, "MCP connection failed", stage=True))
        self.assertFalse((self.graff.parent / "nanocua.app").exists())

    def test_release_removes_new_alias_when_reconnect_fails(self):
        for output, status in [(report(origin="nanocua", tools=[]), 0), ("bad JSON", 0), ("", 1)]:
            with self.subTest(output=output, status=status):
                self.assert_rejected(self.check(output, status, stage=True, legacy=True))
                self.assertFalse(self.alias.is_symlink())

    def test_wrong_server_or_catalog(self):
        for change in [
            {"name": "other"}, {"origin": "nanocua"}, {"source": "project"},
            {"transport": "http"}, {"enabled": False}, {"state": "on_demand"},
            {"origin": "Harness"}, {"enabled": 1}, {"tools": [None]},
            {"tools": [{"name": "other", "description": "list_apps"}]},
        ]:
            with self.subTest(change=change):
                self.assert_rejected(self.check(report(**change)))

    def test_invalid_probe(self):
        for output, status in [
            ("", 0), ("bad JSON", 0), ("null", 0), ('{"servers":[]}', 0),
            ('{"servers":[null]}', 0), (report(), 1),
        ]:
            with self.subTest(output=output, status=status):
                self.assert_rejected(self.check(output, status))


if __name__ == "__main__":
    unittest.main()

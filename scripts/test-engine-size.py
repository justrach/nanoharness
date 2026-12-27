#!/usr/bin/env python3
"""Tests for scripts/engine-size.sh, the shipped engine's size budget.

The release (scripts/package-macos.sh) and pull-request CI
(.github/workflows/engine-size.yml) must build the engine the same way and
measure it against the same number, so both go through the one script. These
run it against synthetic files and a fake `cargo`; nothing is compiled.
Python 3.11+, no packages.
"""
from pathlib import Path
import os
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "engine-size.sh"
BUDGET = 14_900_000


def budget_in_script() -> int:
    match = re.search(r"^ENGINE_MAX_BYTES_DEFAULT=(\d+)$", SCRIPT.read_text(encoding="utf-8"), re.M)
    assert match, "engine-size.sh sets ENGINE_MAX_BYTES_DEFAULT"
    return int(match.group(1))


def sized_file(directory: Path, name: str, size: int) -> Path:
    path = directory / name
    with open(path, "wb") as fh:
        fh.truncate(size)
    return path


def run(*args: str, env: dict | None = None) -> subprocess.CompletedProcess:
    full_env = {k: v for k, v in os.environ.items()
                if k not in ("HARNESS_ENGINE_MAX_BYTES", "PROFILE", "LIBSQLITE3_FLAGS")}
    full_env.update(env or {})
    return subprocess.run(["bash", str(SCRIPT), *args], capture_output=True, text=True, env=full_env, check=False)


FAKE_CARGO = """#!/usr/bin/env bash
# Records each call and, for `build`, writes an engine of $FAKE_ENGINE_BYTES bytes.
printf '%s\\n' "$*" >>"$FAKE_CARGO_LOG"
case "$1" in
  metadata) printf '{"packages":[],"target_directory":"%s","version":1}\\n' "$FAKE_TARGET_DIR" ;;
  build)
    printf '%s' "$LIBSQLITE3_FLAGS" > "$FAKE_CARGO_LOG.sqlite"
    profile=""
    while [ $# -gt 0 ]; do
      [ "$1" = "--profile" ] && profile="$2"
      shift
    done
    mkdir -p "$FAKE_TARGET_DIR/$profile"
    python3 -c 'import sys; open(sys.argv[1], "wb").truncate(int(sys.argv[2]))' \\
      "$FAKE_TARGET_DIR/$profile/harness-engine" "$FAKE_ENGINE_BYTES"
    ;;
esac
"""


class CheckTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_budget_is_the_documented_number(self) -> None:
        self.assertEqual(budget_in_script(), BUDGET)

    def test_at_or_under_the_budget_passes(self) -> None:
        for size in (BUDGET - 1, BUDGET):
            with self.subTest(size=size):
                result = run("check", str(sized_file(self.dir, f"e{size}", size)))
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"harness-engine is {size} bytes, within its {BUDGET}-byte budget", result.stderr)

    def test_one_byte_over_fails_with_the_release_message(self) -> None:
        result = run("check", str(sized_file(self.dir, "over", BUDGET + 1)))
        self.assertEqual(result.returncode, 1)
        self.assertIn(
            f"harness-engine is {BUDGET + 1} bytes, over its {BUDGET}-byte budget (scripts/engine-size.sh)",
            result.stderr,
        )

    def test_the_release_failure_size_fails_its_budget(self) -> None:
        # The v0.2.274 release engine, against the budget that stopped it.
        result = run(
            "check",
            str(sized_file(self.dir, "v0.2.274", 15_100_592)),
            env={"HARNESS_ENGINE_MAX_BYTES": "15000000"},
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("harness-engine is 15100592 bytes, over its 15000000-byte budget", result.stderr)

    def test_override_applies_for_one_build(self) -> None:
        binary = str(sized_file(self.dir, "e", BUDGET + 1))
        self.assertEqual(run("check", binary, env={"HARNESS_ENGINE_MAX_BYTES": str(BUDGET + 1)}).returncode, 0)
        self.assertEqual(run("check", binary, env={"HARNESS_ENGINE_MAX_BYTES": str(BUDGET)}).returncode, 1)

    def test_bad_override_missing_binary_and_usage_are_errors_not_passes(self) -> None:
        binary = str(sized_file(self.dir, "e", 10))
        for value in ("15e6", "-1", "lots", " 1"):
            with self.subTest(value=value):
                self.assertEqual(run("check", binary, env={"HARNESS_ENGINE_MAX_BYTES": value}).returncode, 2)
        # Empty is unset, as in the release script before it: the default applies.
        empty = run("check", binary, env={"HARNESS_ENGINE_MAX_BYTES": ""})
        self.assertEqual(empty.returncode, 0)
        self.assertIn(f"within its {BUDGET}-byte budget", empty.stderr)
        self.assertEqual(run("check", str(self.dir / "missing")).returncode, 2)
        self.assertEqual(run("check").returncode, 2)
        self.assertEqual(run().returncode, 2)
        self.assertEqual(run("measure", binary).returncode, 2)


class BuildTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        bin_dir = self.dir / "bin"
        bin_dir.mkdir()
        cargo = bin_dir / "cargo"
        cargo.write_text(FAKE_CARGO, encoding="utf-8")
        cargo.chmod(0o755)
        self.log = self.dir / "cargo.log"
        self.target = self.dir / "target"
        self.env = {
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_CARGO_LOG": str(self.log),
            "FAKE_TARGET_DIR": str(self.target),
        }

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def build(self, size: int, **env: str) -> subprocess.CompletedProcess:
        return run("build", env={**self.env, "FAKE_ENGINE_BYTES": str(size), **env})

    def test_builds_the_shipped_profile_with_remapped_paths(self) -> None:
        result = self.build(1000)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f"{self.target}/headless/harness-engine\n")
        build = self.log.read_text(encoding="utf-8").splitlines()[0]
        self.assertIn("--profile headless -p harness-engine --bin harness-engine", build)
        self.assertIn("--remap-path-prefix=", build)
        self.assertIn("harness-engine is 1000 bytes, within", result.stderr)

    def fake_uname(self, system: str) -> None:
        uname = self.dir / "bin" / "uname"
        uname.write_text(f"#!/bin/sh\necho {system}\n", encoding="utf-8")
        uname.chmod(0o755)

    def test_macos_builds_with_compact_unwind(self) -> None:
        self.fake_uname("Darwin")
        self.assertEqual(self.build(1000).returncode, 0)
        build = self.log.read_text(encoding="utf-8").splitlines()[0]
        self.assertIn("-Cllvm-args=-emit-compact-unwind-non-canonical", build)
        # Cargo joins the two rustflags lists; neither replaces the other.
        self.assertIn("--remap-path-prefix=", build)

    def test_other_systems_build_without_the_macos_flag(self) -> None:
        self.fake_uname("Linux")
        self.assertEqual(self.build(1000).returncode, 0)
        build = self.log.read_text(encoding="utf-8").splitlines()[0]
        self.assertNotIn("compact-unwind", build)
        self.assertIn("--remap-path-prefix=", build)

    def test_only_shipped_macos_builds_trim_unused_sqlite_extensions(self) -> None:
        flags = Path(f"{self.log}.sqlite")
        for os_name, profile in [("Darwin", "headless"), ("Darwin", "release"), ("Linux", "headless")]:
            with self.subTest(platform=os_name, profile=profile):
                self.fake_uname(os_name)
                self.assertEqual(self.build(1000, PROFILE=profile).returncode, 0)
                expected = set()
                if (os_name, profile) == ("Darwin", "headless"):
                    expected = {"-USQLITE_ENABLE_FTS3", "-USQLITE_ENABLE_FTS3_PARENTHESIS",
                                "-USQLITE_ENABLE_FTS5", "-USQLITE_ENABLE_RTREE", "-USQLITE_ENABLE_DBSTAT_VTAB"}
                self.assertEqual(set(flags.read_text().split()), expected)

    def test_custom_sqlite_build_is_preserved(self) -> None:
        self.fake_uname("Darwin")
        flags = "-DSQLITE_ENABLE_FTS5"
        self.assertEqual(self.build(1000, LIBSQLITE3_FLAGS=flags).returncode, 0)
        self.assertEqual(Path(f"{self.log}.sqlite").read_text(), flags)

    def test_an_engine_over_the_budget_fails_the_build(self) -> None:
        result = self.build(BUDGET + 1)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertIn(f"over its {BUDGET}-byte budget", result.stderr)

    def test_other_profiles_are_built_but_not_held_to_the_budget(self) -> None:
        result = self.build(BUDGET + 1, PROFILE="release")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f"{self.target}/release/harness-engine\n")
        self.assertNotIn("budget", result.stderr)


class CallerTests(unittest.TestCase):
    """The release and CI go through the script, not a copy of it."""

    def test_package_macos_builds_through_the_script(self) -> None:
        text = (ROOT / "scripts" / "package-macos.sh").read_text(encoding="utf-8")
        self.assertIn('"$ROOT/scripts/engine-size.sh" build', text)
        self.assertNotRegex(text, r"(?m)^[^#]*cargo build[^\n]*harness-engine")
        self.assertNotIn("15000000", text)

    def test_pull_request_ci_builds_through_the_script(self) -> None:
        text = (ROOT / ".github" / "workflows" / "engine-size.yml").read_text(encoding="utf-8")
        self.assertIn("scripts/engine-size.sh build", text)
        self.assertIn("pull_request:", text)
        self.assertIn("needs.changes.outputs.engine_size", text)


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""The shell scripts in scripts/ build and run only Cargo targets that exist.

`scripts/e2e-smoke.sh` and `scripts/dev-demo.sh` kept running
`cargo build -p harness` and `target/debug/harness` after that package was
gone (#279). This checks every `-p/--package`, `--bin` and `--example` on a
cargo line, and every `target/<profile>/[examples/]<name>` path, in
`scripts/*.sh` against the workspace's Cargo manifests. Python 3.11+, no packages.
"""
from pathlib import Path
import re
import sys
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[1]
NAME = r"([A-Za-z0-9_-]+)"
PACKAGE = re.compile(r"(?:\s-p|--package)[ =]+" + NAME)
BIN = re.compile(r"--bin[ =]+" + NAME)
EXAMPLE = re.compile(r"--example[ =]+" + NAME)
CARGO = re.compile(r"(?:^|[\s\"'(])cargo\s")
# target/debug/x, "$TARGET_DIR/debug/examples/x", ...
TARGET_PATH = re.compile(
    r"(?:target|TARGET_DIR\}?)/(?:debug|release|app-dev|headless|dist)/(examples/)?" + NAME
)


def workspace(root=ROOT):
    """{package: {"bins": set, "examples": set}} for every workspace member."""
    manifest = tomllib.loads((root / "Cargo.toml").read_text(encoding="utf-8"))
    packages = {}
    for member in manifest["workspace"]["members"]:
        crate = root / member
        data = tomllib.loads((crate / "Cargo.toml").read_text(encoding="utf-8"))
        name = data["package"]["name"]
        bins = {b["name"] for b in data.get("bin", [])}
        if (crate / "src/main.rs").is_file():
            bins.add(name)
        bins |= {p.stem for p in (crate / "src/bin").glob("*.rs")}
        examples = {e["name"] for e in data.get("example", [])}
        examples |= {p.stem for p in (crate / "examples").glob("*.rs")}
        packages[name] = {"bins": bins, "examples": examples}
    return packages


def logical_lines(text):
    """(first line number, text) with backslash continuations joined, so one
    cargo command is one line."""
    start, parts = None, []
    for number, line in enumerate(text.splitlines(), 1):
        start = start or number
        if line.endswith("\\"):
            parts.append(line[:-1])
            continue
        yield start, " ".join(parts + [line])
        start, parts = None, []
    if parts:
        yield start, " ".join(parts)


def problems(text, packages, where="script"):
    found = []
    all_bins = set().union(*(p["bins"] for p in packages.values()))
    all_examples = set().union(*(p["examples"] for p in packages.values()))
    for number, line in logical_lines(text):
        code = "" if line.lstrip().startswith("#") else line
        if CARGO.search(code):
            named = PACKAGE.findall(code)
            for package in named:
                if package not in packages:
                    found.append(f"{where}:{number}: no workspace package named {package!r}")
            scope = [packages[p] for p in named if p in packages] or list(packages.values())
            for kind, pattern in (("bins", BIN), ("examples", EXAMPLE)):
                for target in pattern.findall(code):
                    if not any(target in p[kind] for p in scope):
                        found.append(f"{where}:{number}: no {kind[:-1]} named {target!r}"
                                     f" in {', '.join(named) or 'the workspace'}")
        for example_dir, target in TARGET_PATH.findall(code):
            known = all_examples if example_dir else all_bins
            if target not in known:
                kind = "example" if example_dir else "binary"
                found.append(f"{where}:{number}: no Cargo {kind} builds {target!r}")
    return found


class DevScriptTests(unittest.TestCase):
    packages = {
        "harness-engine": {"bins": {"harness-engine"}, "examples": {"doc_inspect"}},
        "harness-rpc": {"bins": set(), "examples": {"e2e_driver", "rpc_probe"}},
    }

    def test_flags_a_removed_package_and_its_binary(self):
        text = 'cargo build -q -p harness\nHARNESS="$ROOT/target/debug/harness"\n'
        self.assertEqual(problems(text, self.packages), [
            "script:1: no workspace package named 'harness'",
            "script:2: no Cargo binary builds 'harness'",
        ])

    def test_flags_a_bin_or_example_the_named_package_lacks(self):
        text = ("cargo build -p harness-rpc --bin harness-engine\n"
                "cargo run -q --package=harness-engine --example rpc_probe -- ws://x\n")
        self.assertEqual(problems(text, self.packages), [
            "script:1: no bin named 'harness-engine' in harness-rpc",
            "script:2: no example named 'rpc_probe' in harness-engine",
        ])

    def test_accepts_real_targets_and_ignores_comments_and_other_tools(self):
        text = ('"$ROOT/scripts/heavy-build.sh" cargo build -q \\\n'
                "  -p harness-engine --bin harness-engine\n"
                "# cargo build -p harness (the old name, in a comment)\n"
                "zig build -p zig-out\n"
                'DRIVER="$TARGET_DIR/debug/examples/e2e_driver"\n'
                'ENGINE="$TARGET_DIR/$PROFILE_DIR/harness-engine"\n')
        self.assertEqual(problems(text, self.packages), [])

    def test_reads_the_workspace(self):
        packages = workspace()
        self.assertIn("harness-engine", packages["harness-engine"]["bins"])
        self.assertIn("e2e_driver", packages["harness-rpc"]["examples"])

    def test_every_shell_script_names_real_cargo_targets(self):
        packages = workspace()
        found = []
        for script in sorted((ROOT / "scripts").glob("*.sh")):
            text = script.read_text(encoding="utf-8")
            found += problems(text, packages, script.relative_to(ROOT).as_posix())
        self.assertEqual(found, [], "\n" + "\n".join(found))


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    unittest.main()

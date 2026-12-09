#!/usr/bin/env python3
"""Unit tests for scripts/ci-changed-scopes.py."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import subprocess
import unittest

SCRIPT_PATH = Path(__file__).resolve().parent / "ci-changed-scopes.py"
SPEC = importlib.util.spec_from_file_location("ci_changed_scopes", SCRIPT_PATH)
assert SPEC and SPEC.loader
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


class CiChangedScopesTests(unittest.TestCase):
    def setUp(self) -> None:
        self.repo_root = Path(__file__).resolve().parent.parent
        self.ws_crates = mod.discover_workspace_crate_names(self.repo_root)
        self.assertEqual(len(self.ws_crates), 6)
        self.assertIn("harness-proto", self.ws_crates)
        self.assertIn("harness-engine", self.ws_crates)

    def test_cargo_toml_version_only_detection(self) -> None:
        base = '[workspace]\nmembers = ["crates/engine", "apps/harness"]\n[workspace.package]\nversion = "0.2.202"\nedition = "2024"\n'
        same_bump = '[workspace]\nmembers = ["crates/engine", "apps/harness"]\n[workspace.package]\nversion = "0.2.203"\nedition = "2024"\n'
        dep_change = base + '\n[workspace.dependencies]\nanyhow = "1.0"\n'
        self.assertTrue(mod.is_version_only_cargo_toml(base, same_bump))
        self.assertFalse(mod.is_version_only_cargo_toml(base, dep_change))
        self.assertFalse(mod.is_version_only_cargo_toml(base, "not = [valid toml"))

    def test_cargo_lock_version_only_detection(self) -> None:
        base = (
            'version = 4\n\n'
            '[[package]]\nname = "harness-engine"\nversion = "0.2.202"\ndependencies = ["harness-proto"]\n\n'
            '[[package]]\nname = "anyhow"\nversion = "1.0.95"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "abc"\n'
        )
        ws_bump = (
            'version = 4\n\n'
            '[[package]]\nname = "harness-engine"\nversion = "0.2.203"\ndependencies = ["harness-proto"]\n\n'
            '[[package]]\nname = "anyhow"\nversion = "1.0.95"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "abc"\n'
        )
        ext_bump = (
            'version = 4\n\n'
            '[[package]]\nname = "harness-engine"\nversion = "0.2.202"\ndependencies = ["harness-proto"]\n\n'
            '[[package]]\nname = "anyhow"\nversion = "1.0.96"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "def"\n'
        )
        self.assertTrue(mod.is_version_only_cargo_lock(base, ws_bump, self.ws_crates))
        self.assertFalse(mod.is_version_only_cargo_lock(base, ext_bump, self.ws_crates))

    def test_pure_nano_pr_skips_all_rust_and_android(self) -> None:
        s = mod.classify_scopes(["apps/nano/src/member_card.zig", "apps/nano/assets/cards/daruma-zen/near.png"], False)
        self.assertTrue(s["nano_ui"])
        self.assertTrue(s["win_ui"])
        self.assertTrue(s["win_app"])
        self.assertTrue(s["ui_macos_job"])
        for k in ("rust_core", "ui_session_sync", "ui_macos_rust", "win_engine", "preview_rust", "preview_edge", "android"):
            self.assertFalse(s[k], f"expected {k}=False")

    def test_nano_release_pr_version_bump_skips_rust(self) -> None:
        s = mod.classify_scopes(
            ["Cargo.toml", "Cargo.lock", "docs/releases/v0.2.204.md", "apps/nano/src/member_card.zig"],
            cargo_meaningful=False,
        )
        self.assertTrue(s["nano_ui"])
        self.assertTrue(s["win_ui"])
        self.assertTrue(s["win_app"])
        self.assertTrue(s["ui_macos_job"])
        for k in ("rust_core", "ui_session_sync", "ui_macos_rust", "win_engine", "preview_rust", "preview_edge", "android"):
            self.assertFalse(s[k], f"expected {k}=False")

    def test_meaningful_cargo_change_enables_all_rust_and_android(self) -> None:
        s = mod.classify_scopes(["Cargo.toml", "Cargo.lock"], cargo_meaningful=True)
        for k in ("rust_core", "ui_session_sync", "ui_macos_rust", "ui_macos_job", "win_app", "win_engine", "preview_rust", "android"):
            self.assertTrue(s[k], f"expected {k}=True")
        self.assertFalse(s["nano_ui"])
        self.assertFalse(s["win_ui"])

    def test_crates_engine_enables_engine_and_preview_not_android(self) -> None:
        s = mod.classify_scopes(["crates/engine/src/lib.rs"], False)
        for k in ("rust_core", "ui_session_sync", "ui_macos_rust", "ui_macos_job", "win_app", "win_engine", "preview_rust"):
            self.assertTrue(s[k], f"expected {k}=True")
        for k in ("nano_ui", "win_ui", "preview_edge", "android"):
            self.assertFalse(s[k], f"expected {k}=False")

    def test_crates_proto_enables_preview_and_android(self) -> None:
        s = mod.classify_scopes(["crates/proto/src/lib.rs"], False)
        for k in ("rust_core", "preview_rust", "android"):
            self.assertTrue(s[k], f"expected {k}=True")

    def test_windows_workflow_alone_runs_its_test_groups(self) -> None:
        for path in (".github/workflows/windows.yml", "./.github/workflows/windows.yml"):
            with self.subTest(path=path):
                scopes = mod.classify_scopes([path], False)
                for key in ("win_ui", "win_app", "win_engine"):
                    self.assertTrue(scopes[key], f"expected {key}=True")
                for key in ("rust_core", "preview_rust", "android"):
                    self.assertFalse(scopes[key], f"expected {key}=False")

    def test_workflow_only_pr_runs_windows_but_skips_unrelated_rust_and_android(self) -> None:
        s = mod.classify_scopes(
            [".github/workflows/windows.yml", ".github/workflows/ui-tests.yml", "scripts/ci-changed-scopes.py"],
            False,
        )
        self.assertTrue(s["nano_ui"])
        self.assertTrue(s["win_ui"])
        self.assertTrue(s["win_app"])
        self.assertTrue(s["win_engine"])
        for k in ("rust_core", "ui_session_sync", "ui_macos_rust", "preview_rust", "preview_edge", "android"):
            self.assertFalse(s[k], f"expected {k}=False")

    def test_workflow_dispatch_and_missing_base_fail_open(self) -> None:
        for key, val in mod.detect_from_git(self.repo_root, "workflow_dispatch", "HEAD~1", "HEAD").items():
            self.assertTrue(val, f"expected fail-open True for {key}")
        for key, val in mod.detect_from_git(self.repo_root, "pull_request", "0" * 40, "HEAD").items():
            self.assertTrue(val, f"expected fail-open True for {key}")

    def test_lean_proofs_skip_docs_only_pr(self) -> None:
        s = mod.classify_scopes(["docs/releases/v0.2.257.md", "README.md", "DESIGN.md"], False)
        self.assertFalse(s["lean_proofs"])

    def test_lean_proofs_skip_unrelated_code_and_unread_nano_parts(self) -> None:
        for path in (
            "crates/engine/src/lib.rs",
            "edge/src/index.ts",
            "apps/ios/Harness/App.swift",
            "Cargo.toml",
            "apps/nano/README.md",
            "apps/nano/bench/resource.py",
            "apps/nano/parity/budget.json",
            "apps/nano/scenes/top-bar-density.json",
            "apps/nano/scripts/bundle.sh",
            ".github/workflows/windows.yml",
        ):
            with self.subTest(path=path):
                self.assertFalse(mod.classify_scopes([path], False)["lean_proofs"])

    def test_lean_proofs_run_for_nano_sources(self) -> None:
        for path in (
            "apps/nano/src/app.zig",
            "./apps/nano/src/ux_rules.zig",
            "apps/nano/src/ux_proof_vectors.csv",
            "apps/nano/src/telemetry_policy_vectors.csv",
            "apps/nano/nanoui/src/root.zig",
            "apps/nano/build.zig",
            "apps/nano/build.zig.zon",
            "apps/nano/mcp_tools_build.zig",
            "apps/nano/themes.json",
            "apps/nano/assets/icons/close.svg",
            "apps/nano/native_math/src/lib.rs",
            "protocol/mcp-tools.json",
            "rust-toolchain.toml",
            ".cargo/config.toml",
        ):
            with self.subTest(path=path):
                self.assertTrue(mod.classify_scopes([path], False)["lean_proofs"])

    def test_lean_proofs_run_for_lean_sources(self) -> None:
        for path in (
            "apps/nano/lean-proofs/Nano/UiMode3.lean",
            "apps/nano/lean-proofs/UxVectors.lean",
        ):
            with self.subTest(path=path):
                self.assertTrue(mod.classify_scopes([path], False)["lean_proofs"])

    def test_lean_proofs_run_for_gate_workflow_and_scripts(self) -> None:
        for path in (
            ".github/workflows/lean-proofs.yml",
            "scripts/check-nano-proofs.py",
            "scripts/check-nano-telemetry-proof.py",
            "scripts/heavy-build.sh",
            "scripts/ci-changed-scopes.py",
            "scripts/test-ci-changed-scopes.py",
        ):
            with self.subTest(path=path):
                self.assertTrue(mod.classify_scopes([path], False)["lean_proofs"])

    def test_lean_proofs_mixed_docs_and_nano_pr_runs(self) -> None:
        s = mod.classify_scopes(["docs/releases/v0.2.257.md", "apps/nano/src/top_bar_rules.zig"], False)
        self.assertTrue(s["lean_proofs"])

    def test_lean_proofs_fail_open_on_unknown_or_empty_diff(self) -> None:
        self.assertTrue(mod.classify_scopes([], False)["lean_proofs"])
        self.assertTrue(mod.classify_scopes(["", "  "], False)["lean_proofs"])
        for event in ("merge_group", "workflow_dispatch", ""):
            with self.subTest(event=event):
                self.assertTrue(mod.detect_from_git(self.repo_root, event, "HEAD~1", "HEAD")["lean_proofs"])
        self.assertTrue(mod.detect_from_git(self.repo_root, "pull_request", "", "HEAD")["lean_proofs"])
        self.assertTrue(mod.detect_from_git(self.repo_root, "push", "0" * 40, "HEAD")["lean_proofs"])
        self.assertTrue(mod.detect_from_git(self.repo_root, "pull_request", "HEAD", "HEAD")["lean_proofs"])

    def test_engine_size_runs_for_anything_that_changes_the_shipped_engine(self) -> None:
        for path in (
            "crates/engine/src/lib.rs",
            "crates/proto/src/mcp_paste.rs",
            "crates/harness/src/acp/agent_mcp.rs",
            "protocol/mcp-tools.json",
            "rust-toolchain.toml",
            ".cargo/config.toml",
            ".github/workflows/engine-size.yml",
            "scripts/engine-size.sh",
            "scripts/test-engine-size.py",
            "scripts/cargo-remap-paths.sh",
            "scripts/ci-changed-scopes.py",
        ):
            with self.subTest(path=path):
                self.assertTrue(mod.classify_scopes([path], False)["engine_size"])
        self.assertTrue(mod.classify_scopes(["Cargo.toml", "Cargo.lock"], cargo_meaningful=True)["engine_size"])

    def test_engine_size_skips_version_bumps_and_non_engine_changes(self) -> None:
        for paths in (
            ["Cargo.toml", "Cargo.lock", "docs/releases/v0.2.275.md"],
            ["apps/nano/src/app.zig"],
            ["apps/ios/Harness/App.swift"],
            ["edge/src/index.ts"],
            ["README.md", "DESIGN.md"],
        ):
            with self.subTest(paths=paths):
                self.assertFalse(mod.classify_scopes(paths, False)["engine_size"])

    def test_engine_size_fails_open(self) -> None:
        self.assertTrue(mod.classify_scopes([], False)["engine_size"])
        self.assertTrue(mod.detect_from_git(self.repo_root, "workflow_dispatch", "HEAD~1", "HEAD")["engine_size"])

    def test_actual_v02203_release_commit_if_present(self) -> None:
        probe = subprocess.run(
            ["git", "-C", str(self.repo_root), "cat-file", "-e", "66808c553^{commit}"],
            capture_output=True,
            check=False,
        )
        if probe.returncode != 0:
            self.skipTest("v0.2.203 commit not in shallow checkout")
        s = mod.detect_from_git(self.repo_root, "pull_request", "66808c553^", "66808c553")
        self.assertTrue(s["nano_ui"])
        self.assertTrue(s["win_ui"])
        self.assertTrue(s["ui_macos_job"])
        for k in ("rust_core", "ui_session_sync", "ui_macos_rust", "win_app", "win_engine", "preview_rust", "android"):
            self.assertFalse(s[k], f"expected v0.2.203 release to skip {k}")


if __name__ == "__main__":
    unittest.main()

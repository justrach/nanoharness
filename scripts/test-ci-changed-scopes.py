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

    def test_no_retired_ci_jobs_or_paths(self) -> None:
        retired = {"rust_core", "nano_ui", "ui_session_sync", "ui_macos_rust", "ui_macos_job", "android", "preview_edge"}
        self.assertFalse(retired.intersection(mod.all_true_scopes()))
        for path in (
            "apps/harness/src/main.rs",
            "apps/android/app/src/main/AndroidManifest.xml",
            ".github/actions/android-native/action.yml",
            ".github/workflows/ui-tests.yml",
        ):
            with self.subTest(path=path):
                self.assertFalse(any(mod.classify_scopes([path], False).values()))

    def test_windows_rust_setup_does_not_require_the_legacy_shader_compiler(self) -> None:
        action = (self.repo_root / ".github/actions/windows-rust/action.yml").read_text(encoding="utf-8")
        for stale in ("fxc.exe", "GPUI_FXC_PATH"):
            with self.subTest(stale=stale):
                self.assertNotIn(stale, action)

    def test_windows_gui_artifact_uses_the_packagers_staging_directory(self) -> None:
        package = (self.repo_root / "scripts/package-windows.ps1").read_text(encoding="utf-8-sig")
        workflow = (self.repo_root / ".github/workflows/windows.yml").read_text(encoding="utf-8")
        # The directory, zip and launcher share a basename. A second lookup
        # after packaging can fail or select a stale build on a reused runner.
        self.assertIn('"portable_path=$stage" >> $env:GITHUB_OUTPUT', package)
        self.assertIn("path: ${{ steps.portable.outputs.portable_path }}", workflow)
        self.assertNotIn("Get-Item 'target/package/harness-*", workflow)

    def test_pure_nano_pr_skips_rust_and_runs_windows_ui_and_app(self) -> None:
        s = mod.classify_scopes(["apps/nano/src/member_card.zig", "apps/nano/assets/cards/daruma-zen/near.png"], False)
        self.assertTrue(s["win_ui"])
        self.assertTrue(s["win_app"])
        for k in ("rust_workspace", "win_engine", "preview_rust", "engine_size"):
            self.assertFalse(s[k], f"expected {k}=False")

    def test_nano_release_pr_version_bump_skips_rust(self) -> None:
        s = mod.classify_scopes(
            ["Cargo.toml", "Cargo.lock", "docs/releases/v0.2.204.md", "apps/nano/src/member_card.zig"],
            cargo_meaningful=False,
        )
        self.assertTrue(s["win_ui"])
        self.assertTrue(s["win_app"])
        for k in ("rust_workspace", "win_engine", "preview_rust", "engine_size"):
            self.assertFalse(s[k], f"expected {k}=False")

    def test_meaningful_cargo_change_enables_rust_tests(self) -> None:
        s = mod.classify_scopes(["Cargo.toml", "Cargo.lock"], cargo_meaningful=True)
        for k in ("rust_workspace", "win_app", "win_engine", "preview_rust", "engine_size"):
            self.assertTrue(s[k], f"expected {k}=True")
        self.assertFalse(s["win_ui"])

    def test_preview_rust_runs_for_engine_proto_and_preview_inputs(self) -> None:
        for path in ("crates/engine/src/lib.rs", "crates/proto/src/lib.rs", "apps/nano/src/preview/proxy.zig"):
            with self.subTest(path=path):
                s = mod.classify_scopes([path], False)
                self.assertTrue(s["preview_rust"])
                self.assertTrue(s["rust_workspace"])
                self.assertEqual(s["win_ui"], path.startswith("apps/nano/"))

    def test_workspace_covers_crates_rust_config_vectors_and_ci(self) -> None:
        for path in (
            "crates/rpc/src/lib.rs",
            "protocol/chat2-vectors.json",
            "apps/parity/vectors/run-errors.json",
            ".cargo/config.toml",
            "rust-toolchain.toml",
            ".github/workflows/rust.yml",
            "scripts/heavy-build.sh",
            "scripts/ci-changed-scopes.py",
            "scripts/test-ci-changed-scopes.py",
        ):
            with self.subTest(path=path):
                self.assertTrue(mod.classify_scopes([path], False)["rust_workspace"])
        for path in ("README.md", "edge/src/index.ts", "apps/ios/Harness/App.swift"):
            with self.subTest(path=path):
                self.assertFalse(mod.classify_scopes([path], False)["rust_workspace"])

    def test_windows_workflow_alone_runs_its_test_groups(self) -> None:
        for path in (".github/workflows/windows.yml", "./.github/workflows/windows.yml"):
            with self.subTest(path=path):
                scopes = mod.classify_scopes([path], False)
                for key in ("win_ui", "win_app", "win_engine"):
                    self.assertTrue(scopes[key], f"expected {key}=True")
                for key in ("rust_workspace", "preview_rust"):
                    self.assertFalse(scopes[key], f"expected {key}=False")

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
            ".github/actions/fire/action.yml",
            "scripts/fire-engine.py",
            "scripts/test-fire-read.sh",
            "crates/engine/src/main.fire",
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
        self.assertTrue(s["win_ui"])
        for k in ("rust_workspace", "win_app", "win_engine", "preview_rust", "engine_size"):
            self.assertFalse(s[k], f"expected v0.2.203 release to skip {k}")


if __name__ == "__main__":
    unittest.main()

"""Cross-platform packaging contracts. The actual setup runs in test-windows-installer.ps1."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def source(path):
    return (ROOT / path).read_text(encoding="utf-8-sig")


def setup_directives():
    setup = source("dist/windows/CodeGraff.iss").split("[Setup]", 1)[1].split("\n[", 1)[0]
    return dict(re.findall(r"(?m)^\s*(\w+)\s*=\s*(.+?)\s*$", setup))


class WindowsInstallerTests(unittest.TestCase):
    def test_package_checks_and_stages_engine_from_cargos_target_directory(self):
        script = source("scripts/package-windows.ps1")
        # A custom target can leave a stale binary in the checkout, or no
        # target folder at all for the WebView2 download.
        self.assertRegex(script, r"\$targetDir = \(cargo metadata .*\)\.target_directory")
        self.assertIn('$engineExe = Join-Path $targetDir "$CargoProfile/harness-engine.exe"', script)
        self.assertIn("ReadAllBytes($engineExe)", script)
        self.assertIn("Copy-Item -LiteralPath $engineExe", script)
        self.assertIn("New-Item -ItemType Directory", script.split("Invoke-WebRequest", 1)[0])

    def test_package_builds_setup_instead_of_renaming_the_launcher(self):
        script = source("scripts/package-windows.ps1")
        self.assertIsNone(re.search(r'(?im)^\s*Copy-Item .*harness\.exe.*\$stage\.exe', script),
                          "The standalone download is still just harness.exe")
        self.assertIn("CodeGraff.iss", script)

    def test_per_user_install_matches_settings_update_path(self):
        recipe = "dist/windows/CodeGraff.iss"
        self.assertTrue((ROOT / recipe).is_file(), "No per-user setup recipe")
        # Read the actual setup directives. Let the Windows smoke test check the
        # resolved folders, icons and payload after compilation and installation.
        directives = setup_directives()
        install_name = re.search(r'const install_name = "([^"]+)";',
                                 source("apps/nano/src/windows_update.zig"))[1]
        self.assertEqual(directives.get("PrivilegesRequired"), "lowest")
        self.assertEqual(directives.get("DefaultDirName"), rf"{{localappdata}}\Programs\{install_name}")
        self.assertEqual(directives.get("DisableDirPage"), "yes")
        self.assertEqual(directives.get("UsePreviousAppDir"), "no")
        self.assertEqual(directives.get("UninstallFilesDir"), directives["DefaultDirName"] + " Uninstall")

    def test_codegraff_setup_uses_staged_payload_and_can_be_uninstalled(self):
        setup = setup_directives()
        self.assertEqual(setup.get("AppName"), "CodeGraff")
        self.assertEqual(setup.get("AppPublisher"), "CodeGraff")
        self.assertEqual(setup.get("SourceDir"), "{#StageDir}")
        self.assertEqual(setup.get("Uninstallable", "yes"), "yes")

    def test_shortcut_and_finish_launch_without_locking_the_app_folder(self):
        recipe = source("dist/windows/CodeGraff.iss")
        for section in ("Icons", "Run"):
            with self.subTest(section=section):
                block = recipe.split(f"[{section}]", 1)[1].split("\n[", 1)[0]
                line, = [row for row in block.splitlines() if row.strip() and not row.startswith(";")]
                fields = dict(re.findall(r'(\w+):\s*"?([^";]+)', line))
                self.assertEqual(fields.get("Filename"), r"{app}\harness.exe")
                self.assertEqual(fields.get("WorkingDir"), r"{localappdata}\Programs")
                if section == "Icons":
                    self.assertEqual(fields.get("Name"), r"{userprograms}\CodeGraff")
                else:
                    self.assertIn("skipifsilent", fields.get("Flags", "").split())

    def test_release_candidate_retains_the_tested_setup(self):
        workflow = source(".github/workflows/windows.yml")
        self.assertRegex(workflow, r"(?m)^\s*name: windows-setup-binary\s*\n\s*"
                                   r"path: \$\{\{ steps\.portable\.outputs\.portable_path \}\}\.exe\s*$")

    def test_stable_installer_and_zip_aliases_precede_manifest(self):
        publish = source(".github/workflows/release.yml").split("- name: updater manifest")[0]
        for extension in ("exe", "zip"):
            alias = f'cp "dist/harness-$ver-windows-x86_64.{extension}" dist/CodeGraff-windows-x86_64.{extension}'
            self.assertTrue(any(line.strip() == alias for line in publish.splitlines()), alias)

    def test_native_setup_smoke_runs_before_upload(self):
        for workflow in ("windows", "release"):
            with self.subTest(workflow=workflow):
                jobs = source(f".github/workflows/{workflow}.yml")
                steps = jobs.split("run: ./scripts/package-windows.ps1", 1)[1].split("uses: actions/upload-artifact", 1)[0]
                self.assertIn("./scripts/test-windows-installer.ps1", steps)


if __name__ == "__main__":
    unittest.main()

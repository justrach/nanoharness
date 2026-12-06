#!/usr/bin/env python3
"""Synthetic tests for leftover CodeGraff DMG mount cleanup.

Fails on main: package-macos.sh does not detach /Volumes/CodeGraff* before
dmgbuild, so a stale self-hosted mount makes dmgbuild raise PermissionError
on /Volumes/CodeGraff/.VolumeIcon.icns.
"""

from __future__ import annotations

import importlib.util
from pathlib import Path
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parent.parent
HELPER = Path(__file__).resolve().with_name("macos_dmg_volume.py")
PACKAGE = ROOT / "scripts" / "package-macos.sh"
SYNC = ROOT / ".github" / "workflows" / "codegraff-sync.yml"
RELEASE = ROOT / ".github" / "workflows" / "release.yml"

SPEC = importlib.util.spec_from_file_location("macos_dmg_volume", HELPER)
assert SPEC is not None and SPEC.loader is not None
vol = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(vol)

# Tab-separated `hdiutil info` rows, as printed on macOS. Mount points with a
# space (`CodeGraff 1`) are the usual leftover when /Volumes/CodeGraff is taken.
HDIUTIL_INFO = """\
framework          : 557.20.6
driver             : 557.20.6
================================================
image-path      : /private/tmp/stale-codegraff.dmg
image-alias     : /private/tmp/stale-codegraff.dmg
/dev/disk4	GUID_partition_scheme	
/dev/disk4s1	Apple_HFS	/Volumes/CodeGraff
================================================
image-path      : /private/tmp/unrelated.dmg
/dev/disk5	GUID_partition_scheme	
/dev/disk5s1	Apple_HFS	/Volumes/Applications
================================================
image-path      : /private/tmp/second-codegraff.dmg
/dev/disk6	GUID_partition_scheme	
/dev/disk6s1	Apple_HFS	/Volumes/CodeGraff 1
================================================
image-path      : /private/tmp/old-name.dmg
/dev/disk7	GUID_partition_scheme	
/dev/disk7s1	Apple_HFS	/Volumes/Harness
"""


class MountMatcherTests(unittest.TestCase):
    def test_volume_name_is_codegraff(self) -> None:
        self.assertEqual(vol.VOLUME_NAME, "CodeGraff")
        self.assertEqual(vol.VOLUME_PREFIX, "/Volumes/CodeGraff")

    def test_prefix_matches_exact_and_hdiutil_suffixes(self) -> None:
        self.assertTrue(vol.is_stale_codegraff_mount("/Volumes/CodeGraff"))
        self.assertTrue(vol.is_stale_codegraff_mount("/Volumes/CodeGraff/"))
        self.assertTrue(vol.is_stale_codegraff_mount("/Volumes/CodeGraff 1"))
        self.assertTrue(vol.is_stale_codegraff_mount("/Volumes/CodeGraff-123"))
        self.assertFalse(vol.is_stale_codegraff_mount(""))
        self.assertFalse(vol.is_stale_codegraff_mount("/Volumes/Applications"))
        self.assertFalse(vol.is_stale_codegraff_mount("/Volumes/Harness"))
        self.assertFalse(vol.is_stale_codegraff_mount("/Volumes/Code"))

    def test_hdiutil_info_selects_codegraff_mounts_only(self) -> None:
        self.assertEqual(
            vol.mount_points_from_hdiutil_info(HDIUTIL_INFO),
            ["/Volumes/CodeGraff", "/Volumes/CodeGraff 1"],
        )

    def test_empty_or_missing_hdiutil_info_is_none(self) -> None:
        self.assertEqual(vol.mount_points_from_hdiutil_info(""), [])
        self.assertEqual(vol.mount_points_from_hdiutil_info("framework : 1\n"), [])

    def test_cli_prints_mounts_one_per_line(self) -> None:
        result = subprocess.run(
            [sys.executable, str(HELPER), "--from-hdiutil"],
            input=HDIUTIL_INFO,
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertEqual(result.stdout.splitlines(), ["/Volumes/CodeGraff", "/Volumes/CodeGraff 1"])
        self.assertEqual(result.stderr, "")

    def test_well_known_paths_include_numbered_leftovers(self) -> None:
        paths = vol.well_known_codegraff_mounts()
        self.assertEqual(paths[0], "/Volumes/CodeGraff")
        self.assertIn("/Volumes/CodeGraff 1", paths)
        self.assertIn("/Volumes/CodeGraff 5", paths)

    def test_plist_selects_codegraff_mounts_only(self) -> None:
        import plistlib

        blob = plistlib.dumps({
            "images": [
                {"system-entities": [
                    {"dev-entry": "/dev/disk4"},
                    {"dev-entry": "/dev/disk4s1", "mount-point": "/Volumes/CodeGraff"},
                ]},
                {"system-entities": [
                    {"dev-entry": "/dev/disk5s1", "mount-point": "/Volumes/Applications"},
                ]},
                {"system-entities": [
                    {"dev-entry": "/dev/disk6s1", "mount-point": "/Volumes/CodeGraff 1"},
                ]},
            ]
        })
        self.assertEqual(
            vol.mount_points_from_hdiutil_plist(blob),
            ["/Volumes/CodeGraff", "/Volumes/CodeGraff 1"],
        )
        self.assertEqual(vol.mount_points_from_hdiutil_plist(b"not a plist"), [])

    def test_attach_args_insert_mountroot(self) -> None:
        self.assertEqual(
            vol.hdiutil_attach_args("attach", ("-nobrowse", "tmp.dmg"), "/tmp/dmg-mnt"),
            ("-mountroot", "/tmp/dmg-mnt", "-nobrowse", "tmp.dmg"),
        )
        self.assertEqual(
            vol.hdiutil_attach_args("attach", ("-mountroot", "/keep", "tmp.dmg"), "/tmp/dmg-mnt"),
            ("-mountroot", "/keep", "tmp.dmg"),
        )
        self.assertEqual(
            vol.hdiutil_attach_args("info", (), "/tmp/dmg-mnt"),
            (),
        )


class PackageMacosWiringTests(unittest.TestCase):
    def setUp(self) -> None:
        self.src = PACKAGE.read_text(encoding="utf-8")

    def test_detaches_stale_codegraff_volumes_before_dmgbuild(self) -> None:
        detach_at = self.src.index("detach_stale_codegraff_volumes")
        dmgbuild_at = self.src.index("dmgbuild.build_dmg")
        self.assertLess(detach_at, dmgbuild_at)
        self.assertIn("hdiutil detach -force", self.src)
        self.assertIn("macos_dmg_volume.py", self.src)
        self.assertIn("/Volumes/CodeGraff*", self.src)

    def test_trap_detaches_on_dmgbuild_failure(self) -> None:
        trap_at = self.src.index("trap 'detach_stale_codegraff_volumes' EXIT")
        dmgbuild_at = self.src.index("dmgbuild.build_dmg")
        clear_at = self.src.index("trap - EXIT")
        self.assertLess(trap_at, dmgbuild_at)
        self.assertLess(dmgbuild_at, clear_at)

    def test_user_visible_volume_name_stays_codegraff(self) -> None:
        self.assertIn('volume_name="CodeGraff"', self.src)
        self.assertNotIn('volume_name="Harness"', self.src)

    def test_dmgbuild_attach_uses_private_mountroot(self) -> None:
        self.assertIn('DMG_MOUNTROOT="$OUT_DIR/dmg-mnt"', self.src)
        self.assertIn("hdiutil_attach_args", self.src)
        self.assertIn("--well-known", self.src)

    def test_dmgbuild_is_pinned_to_hdiutil_release(self) -> None:
        # dmgbuild 2.x attaches with diskutil at /Volumes/<name> and ignores
        # the mountroot patch; the self-hosted runner can't write there.
        self.assertIn('DMGBUILD_VERSION="1.6.7"', self.src)
        self.assertIn('"dmgbuild==$DMGBUILD_VERSION"', self.src)
        self.assertNotIn("pip install --quiet --user dmgbuild", self.src)
        self.assertIn("dmgbuild has no core.hdiutil", self.src)

    def test_release_and_gui_sync_use_the_same_packaging_script(self) -> None:
        sync = SYNC.read_text(encoding="utf-8")
        release = RELEASE.read_text(encoding="utf-8")
        self.assertIn("scripts/package-macos.sh", sync)
        self.assertIn("scripts/package-macos.sh", release)


if __name__ == "__main__":
    unittest.main()

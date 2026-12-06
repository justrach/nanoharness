#!/usr/bin/env python3
"""Identify leftover CodeGraff DMG mounts that collide with dmgbuild.

dmgbuild writes `.VolumeIcon.icns` to `/Volumes/<volume_name>`. A stale
read-only mount at that path (common on a self-hosted Mac after an earlier
`package-macos.sh` run, including Codegraff GUI sync) raises
`PermissionError: [Errno 1] Operation not permitted`.
"""

from __future__ import annotations

import sys

VOLUME_NAME = "CodeGraff"
VOLUME_PREFIX = f"/Volumes/{VOLUME_NAME}"


def is_stale_codegraff_mount(path: str) -> bool:
    """True for `/Volumes/CodeGraff` and `/Volumes/CodeGraff*` (hdiutil suffixes)."""
    if not path:
        return False
    return path.rstrip("/").startswith(VOLUME_PREFIX)


def mount_points_from_hdiutil_info(text: str) -> list[str]:
    """Mount points from `hdiutil info` text that dmgbuild would collide with.

    `hdiutil info` prints `/dev/disk*` rows as tab-separated fields; the last
    field is the mount point when the image is attached.
    """
    found: list[str] = []
    seen: set[str] = set()
    for raw in text.splitlines():
        line = raw.rstrip("\n")
        if not line.startswith("/dev/"):
            continue
        if "\t" not in line:
            continue
        mount = line.split("\t")[-1].strip()
        if not is_stale_codegraff_mount(mount) or mount in seen:
            continue
        seen.add(mount)
        found.append(mount)
    return found


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if args and args != ["--from-hdiutil"]:
        print("usage: macos_dmg_volume.py [--from-hdiutil]", file=sys.stderr)
        return 2
    for mount in mount_points_from_hdiutil_info(sys.stdin.read()):
        print(mount)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

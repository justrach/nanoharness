#!/usr/bin/env python3
"""Identify leftover CodeGraff DMG mounts that collide with dmgbuild.

dmgbuild writes `.VolumeIcon.icns` to `/Volumes/<volume_name>`. A leftover
read-only mount at that path (common on a self-hosted Mac after an earlier
`package-macos.sh` run, including Codegraff GUI sync) raises
`PermissionError: [Errno 1] Operation not permitted`.

v0.2.264 still failed after detaching only what `hdiutil info` text listed:
bash never saw `/Volumes/CodeGraff*`, then dmgbuild attached at that path
and the icon copy hit EPERM. The packaging script therefore also force-detaches
the well-known paths and points dmgbuild's attach at a private mountroot.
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


def well_known_codegraff_mounts() -> list[str]:
    """Paths hdiutil may not list but dmgbuild still opens."""
    paths = [VOLUME_PREFIX]
    paths.extend(f"{VOLUME_PREFIX} {n}" for n in range(1, 6))
    return paths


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


def mount_points_from_hdiutil_plist(blob: bytes) -> list[str]:
    """Mount points from `hdiutil info -plist`."""
    import plistlib

    try:
        data = plistlib.loads(blob)
    except Exception:
        return []
    found: list[str] = []
    seen: set[str] = set()
    for image in data.get("images") or []:
        if not isinstance(image, dict):
            continue
        for entity in image.get("system-entities") or []:
            if not isinstance(entity, dict):
                continue
            mount = entity.get("mount-point")
            if not isinstance(mount, str) or not is_stale_codegraff_mount(mount):
                continue
            if mount in seen:
                continue
            seen.add(mount)
            found.append(mount)
    return found


def hdiutil_attach_args(cmd: str, args: tuple, mountroot: str) -> tuple:
    """Insert `-mountroot` so attach does not use /Volumes/CodeGraff."""
    if cmd != "attach" or not mountroot:
        return args
    if "-mountroot" in args:
        return args
    return ("-mountroot", mountroot) + tuple(args)


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if args == ["--from-hdiutil"]:
        for mount in mount_points_from_hdiutil_info(sys.stdin.read()):
            print(mount)
        return 0
    if args == ["--from-hdiutil-plist"]:
        for mount in mount_points_from_hdiutil_plist(sys.stdin.buffer.read()):
            print(mount)
        return 0
    if args == ["--well-known"]:
        for mount in well_known_codegraff_mounts():
            print(mount)
        return 0
    print(
        "usage: macos_dmg_volume.py [--from-hdiutil|--from-hdiutil-plist|--well-known]",
        file=sys.stderr,
    )
    return 2


if __name__ == "__main__":
    raise SystemExit(main())

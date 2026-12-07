#!/usr/bin/env python3
"""Fail a release before it publishes if the updaters already in the wild
could not match and install from the new feed.

Checked against the manifest the release workflow just generated:

  1. `version` is the release version and `sig` is a 128 hex char Ed25519
     signature that verifies with the public key baked into the app
     (`release_verify_key` in apps/nano/src/updates_host.zig).
  2. Every file the manifest lists exists and has the listed sha256.
  3. Every asset name a shipped updater asks for is listed (see
     LEGACY_ASSETS): the macOS app tarball the 0.2.x app and `harness update`
     download, the Linux tarballs the headless updater downloads, the Windows
     zip, and the stable download aliases.
  4. The `harness` CLI inside the macOS app tarball still prints the lines the
     previous app's update view matches (`relaunch Harness to finish`). The
     0.2.262 app runs the on-disk CLI and reads its stdout, so a CLI that only
     says CodeGraff makes a second "Try again" fail with "The installer found
     no matching update". A reviewed waiver in scripts/update-compat-waivers.json
     acknowledges a known break until it expires.
  5. The macOS app tarball holds exactly one top-level `Harness.app` with
     `Contents/MacOS/harness-nano`, bundle ID `harness.codegraff.app` and
     CFBundleExecutable `harness-nano`. Every shipped updater (0.2.262 on)
     stages only a top-level `Harness.app` and swaps it in under the installed
     name, so the DMG may say CodeGraff.app but the tarball must not. No
     waiver applies.

Usage:
  check_update_feed.py --manifest manifest.json --version 0.2.267 --assets dist \
      [--app-tarball dist/harness-0.2.267-macos-arm64-app.tar.gz]
  check_update_feed.py --manifest-url URL --version 0.2.266 --asset-base URL

`--asset-base` downloads each listed asset to hash it (live feed check).
"""
from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import plistlib
import re
import sys
import tarfile
import tempfile
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
UPDATES_HOST = os.path.join(ROOT, "apps/nano/src/updates_host.zig")
WAIVERS = os.path.join(ROOT, "scripts/update-compat-waivers.json")

# Names that updaters in the wild request, per release version. Taken from
# updates_host.zig (`macAppArtifactAlloc`, `headlessArtifactAlloc`),
# windows_update.zig, and the stable links the site and installers use.
LEGACY_ASSETS = [
    "harness-{v}-macos-arm64-app.tar.gz",
    "harness-{v}-macos-arm64.dmg",
    "harness-{v}-linux-x86_64.tar.gz",
    "harness-{v}-linux-aarch64.tar.gz",
    "harness-{v}-windows-x86_64.zip",
    "Harness-macos-arm64.dmg",
    "Harness-windows-x86_64.zip",
]

# Strings the previous app's update view needs in `harness update` output.
LEGACY_CLI_MARKERS = {
    "cli-legacy-protocol": b"relaunch Harness to finish.",
}


def release_verify_key(path: str = UPDATES_HOST) -> bytes:
    text = open(path, encoding="utf-8").read()
    block = re.search(r"release_verify_key:\s*\[32\]u8\s*=\s*\.\{(.*?)\};", text, re.S)
    if not block:
        raise SystemExit(f"cannot find release_verify_key in {path}")
    vals = re.findall(r"0x([0-9a-fA-F]{2})", block.group(1))
    if len(vals) != 32:
        raise SystemExit(f"release_verify_key has {len(vals)} bytes, expected 32")
    return bytes(int(v, 16) for v in vals)


def manifest_message(manifest: dict) -> bytes:
    """Same bytes as `manifestMessage` in updates_host.zig."""
    out = manifest["version"] + "\n"
    files = manifest.get("files") or {}
    for name in sorted(files, key=lambda n: n.encode()):
        meta = files[name]
        if isinstance(meta, dict) and isinstance(meta.get("sha256"), str):
            out += f"{name}={meta['sha256']}\n"
    return out.encode()


def verify_sig(manifest: dict, pubkey: bytes) -> str | None:
    sig = manifest.get("sig")
    if not isinstance(sig, str) or not re.fullmatch(r"[0-9a-fA-F]{128}", sig):
        return "manifest sig is missing or is not 128 hex characters"
    from cryptography.exceptions import InvalidSignature
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

    try:
        Ed25519PublicKey.from_public_bytes(pubkey).verify(
            bytes.fromhex(sig), manifest_message(manifest)
        )
    except InvalidSignature:
        return "manifest sig does not verify with the app's release_verify_key"
    return None


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _open(url: str, timeout: int):
    # Cloudflare in front of edge.codegraff.com rejects the default Python agent.
    req = urllib.request.Request(url, headers={"User-Agent": "harness-update-feed-check/1"})
    return urllib.request.urlopen(req, timeout=timeout)


def sha256_url(url: str) -> str:
    h = hashlib.sha256()
    with _open(url, 120) as r:
        for chunk in iter(lambda: r.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def load_waivers(path: str = WAIVERS, today: datetime.date | None = None) -> dict:
    today = today or datetime.date.today()
    if not os.path.exists(path):
        return {}
    live = {}
    for wid, w in json.load(open(path, encoding="utf-8")).items():
        if datetime.date.fromisoformat(w["expires"]) >= today:
            live[wid] = w
    return live


# The updater tarball's layout (see 5. above).
TARBALL_APP = "Harness.app"
APP_BUNDLE_ID = "harness.codegraff.app"
APP_EXECUTABLE = "harness-nano"


def tarball_layout_errors(app_tarball: str) -> list[str]:
    errors: list[str] = []
    with tarfile.open(app_tarball) as tar:
        members = {m.name.removeprefix("./").rstrip("/"): m for m in tar.getmembers()}
        members.pop("", None)
        if not members:
            return [f"{app_tarball}: empty app tarball"]
        outside = sorted(n for n in members if n != TARBALL_APP and not n.startswith(TARBALL_APP + "/"))
        if outside:
            errors.append(
                f"{app_tarball}: shipped updaters only stage a top-level {TARBALL_APP}, "
                f"but the tarball also holds {', '.join(outside[:3])}"
            )
        exe = members.get(f"{TARBALL_APP}/Contents/MacOS/{APP_EXECUTABLE}")
        if exe is None or not exe.isfile():
            errors.append(f"{app_tarball}: no {TARBALL_APP}/Contents/MacOS/{APP_EXECUTABLE}")
        plist = members.get(f"{TARBALL_APP}/Contents/Info.plist")
        if plist is None or not plist.isfile():
            errors.append(f"{app_tarball}: no {TARBALL_APP}/Contents/Info.plist")
        else:
            info = plistlib.loads(tar.extractfile(plist).read())
            if info.get("CFBundleIdentifier") != APP_BUNDLE_ID:
                errors.append(f"{app_tarball}: bundle ID {info.get('CFBundleIdentifier')!r} is not {APP_BUNDLE_ID!r}")
            if info.get("CFBundleExecutable") != APP_EXECUTABLE:
                errors.append(f"{app_tarball}: CFBundleExecutable {info.get('CFBundleExecutable')!r} is not {APP_EXECUTABLE!r}")
    return errors


def cli_has(app_tarball: str, needle: bytes) -> bool:
    with tarfile.open(app_tarball) as tar:
        member = next(
            (m for m in tar.getmembers() if m.name.endswith("Contents/MacOS/harness")),
            None,
        )
        if member is None:
            raise SystemExit(f"{app_tarball}: no Contents/MacOS/harness")
        return needle in tar.extractfile(member).read()


def check(manifest: dict, version: str, hash_of, pubkey: bytes,
          app_tarball: str | None = None, waivers: dict | None = None) -> tuple[list[str], list[str]]:
    """Returns (errors, warnings). `hash_of(name)` -> sha256 hex or None if absent."""
    errors: list[str] = []
    warnings: list[str] = []
    if manifest.get("version") != version:
        errors.append(f"manifest version {manifest.get('version')!r} is not {version!r}")
    err = verify_sig(manifest, pubkey)
    if err:
        errors.append(err)
    files = manifest.get("files") or {}
    for name, meta in sorted(files.items()):
        want = meta.get("sha256") if isinstance(meta, dict) else None
        got = hash_of(name)
        if got is None:
            errors.append(f"{name}: listed in the manifest but not found")
        elif got != want:
            errors.append(f"{name}: sha256 {got} does not match the manifest ({want})")
    for pattern in LEGACY_ASSETS:
        name = pattern.format(v=version)
        if name not in files:
            errors.append(f"{name}: an updater in the wild asks for it, but the manifest does not list it")
    if app_tarball:
        errors.extend(tarball_layout_errors(app_tarball))
        waivers = load_waivers() if waivers is None else waivers
        for wid, needle in LEGACY_CLI_MARKERS.items():
            if cli_has(app_tarball, needle):
                continue
            msg = (f"{wid}: the harness CLI no longer prints {needle.decode()!r}, which the "
                   "previous app's update view needs after it swaps the bundle")
            if wid in waivers:
                warnings.append(f"waived until {waivers[wid]['expires']}: {msg} ({waivers[wid]['reason']})")
            else:
                errors.append(msg)
    return errors, warnings


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--manifest")
    ap.add_argument("--manifest-url")
    ap.add_argument("--version", required=True)
    ap.add_argument("--assets", help="directory holding the release assets")
    ap.add_argument("--asset-base", help="URL prefix to download assets from")
    ap.add_argument("--app-tarball")
    ap.add_argument("--updates-host", default=UPDATES_HOST)
    ap.add_argument("--waivers", default=WAIVERS, help="waiver file (default: scripts/update-compat-waivers.json)")
    a = ap.parse_args(argv)
    if a.manifest:
        manifest = json.load(open(a.manifest, encoding="utf-8"))
    elif a.manifest_url:
        with _open(a.manifest_url, 60) as r:
            manifest = json.load(r)
    else:
        ap.error("need --manifest or --manifest-url")
    if a.assets:
        def hash_of(name):
            p = os.path.join(a.assets, name)
            return sha256_file(p) if os.path.isfile(p) else None
    elif a.asset_base:
        def hash_of(name):
            try:
                return sha256_url(f"{a.asset_base.rstrip('/')}/{name}")
            except Exception:
                return None
    else:
        ap.error("need --assets or --asset-base")
    errors, warnings = check(manifest, a.version, hash_of, release_verify_key(a.updates_host), a.app_tarball,
                             load_waivers(a.waivers))
    for w in warnings:
        print(f"warning: {w}")
    for e in errors:
        print(f"error: {e}", file=sys.stderr)
    if errors:
        print(f"update feed check FAILED ({len(errors)} problem(s))", file=sys.stderr)
        return 1
    print(f"update feed check ok: {len(manifest.get('files') or {})} files, version {a.version}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

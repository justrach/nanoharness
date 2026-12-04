#!/usr/bin/env bash
# Builds nanocua.app from the vendored apps/nanocua, for one macOS arch.
#
#   scripts/build-nanocua.sh <arm64|x86_64> <out-dir>     -> <out-dir>/nanocua.app
#
# The version comes from apps/nanocua/VENDORED.md. The vendored
# macos/package.sh builds and bundles it; this script then signs it the way
# package.sh signs a release (hardened runtime, secure timestamp, no
# entitlements, the bundle id as the identifier), with CODESIGN_IDENTITY and,
# when set, CODESIGN_KEYCHAIN, as scripts/package-macos.sh signs Harness.app.
#
# macOS ties nanocua's Accessibility and Screen Recording grants to its bundle
# id and its designated requirement, which for a Developer ID signature is the
# bundle id plus the signing team. So this refuses a build whose bundle id
# isn't com.justrach.nanocua, and, with NANOCUA_TEAM_ID set, one signed by any
# other team: either would make macOS ask the user again.
#
# Without CODESIGN_IDENTITY the app is signed ad hoc, which is only good for
# trying it on this Mac: macOS asks again for every ad hoc build.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
arch="${1:?usage: scripts/build-nanocua.sh <arm64|x86_64> <out-dir>}"
out="${2:?usage: scripts/build-nanocua.sh <arm64|x86_64> <out-dir>}"
case "$arch" in
  arm64 | aarch64) target=aarch64-macos ;;
  x86_64) target=x86_64-macos ;;
  *) echo "build-nanocua: unknown arch $arch" >&2; exit 2 ;;
esac
bundle_id=com.justrach.nanocua

version="$(sed -n 's/^- Version: `\([^`]*\)`.*/\1/p' "$root/apps/nanocua/VENDORED.md" | head -1)"
[ -n "$version" ] || { echo "build-nanocua: apps/nanocua/VENDORED.md has no version" >&2; exit 1; }
bash "$root/scripts/vendor-nanocua.sh" --check

mkdir -p "$out"
out="$(cd "$out" && pwd)"
# Ad hoc first (package.sh's own path); the real signature follows below.
(cd "$root/apps/nanocua" && env -u CODESIGN_IDENTITY VERSION="$version" "$root/scripts/heavy-build.sh" sh macos/package.sh "$target" "$out")
app="$out/nanocua.app"

plist() { plutil -extract "$1" raw -o - "$app/Contents/Info.plist"; }
[ "$(plist CFBundleIdentifier)" = "$bundle_id" ] || {
  echo "build-nanocua: bundle id is $(plist CFBundleIdentifier), not $bundle_id: macOS would ask for its permissions again" >&2
  exit 1
}
[ "$(plist CFBundleExecutable)" = nanocua ] || { echo "build-nanocua: unexpected executable $(plist CFBundleExecutable)" >&2; exit 1; }
[ "$(plist CFBundleShortVersionString)" = "$version" ] || { echo "build-nanocua: version is $(plist CFBundleShortVersionString), not $version" >&2; exit 1; }

if [ -n "${CODESIGN_IDENTITY:-}" ]; then
  keychain=()
  [ -n "${CODESIGN_KEYCHAIN:-}" ] && keychain=(--keychain "$CODESIGN_KEYCHAIN")
  codesign --force --timestamp --options runtime ${keychain[@]+"${keychain[@]}"} --sign "$CODESIGN_IDENTITY" "$app"
  codesign --verify --deep --strict "$app"
  requirement="$(codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p')"
  case "$requirement" in
    "identifier \"$bundle_id\" and anchor apple generic and "*) ;;
    *) echo "build-nanocua: unexpected designated requirement: $requirement" >&2; exit 1 ;;
  esac
  if [ -n "${NANOCUA_TEAM_ID:-}" ] && [[ "$requirement" != *"certificate leaf[subject.OU] = $NANOCUA_TEAM_ID" ]]; then
    echo "build-nanocua: signed by another team than NANOCUA_TEAM_ID: macOS would ask for its permissions again" >&2
    exit 1
  fi
fi
echo "built $app ($version)"

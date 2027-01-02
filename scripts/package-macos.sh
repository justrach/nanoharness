#!/usr/bin/env bash
# macOS packaging: build the release binary for the host arch and produce
#   target/package/harness-<version>-macos-<arch>.dmg          (user download)
#   target/package/harness-<version>-macos-<arch>-app.tar.gz   (auto-updater)
# (unsigned unless CODESIGN_IDENTITY is set). The DMG holds CodeGraff.app; the
# updater tarball holds the same signed bundle as Harness.app, because every
# shipped updater (0.2.262 on) stages only a top-level Harness.app. The app
# renames its installed copy to CodeGraff.app on first launch
# (apps/nano/src/bundle_rename.zig).
#
# Usage: scripts/package-macos.sh
# Env:   CODESIGN_IDENTITY="Developer ID Application: …" to sign the bundle.
#        CODESIGN_KEYCHAIN=/absolute/path/to/keychain-db to restrict signing
#        identity lookup to an ephemeral CI keychain.
#        GRAFF_BINARY=/absolute/path/to/graff to bundle an exact CLI build.
#        HARNESS_BINARY=/absolute/path/to/harness to package a tested build
#        without invoking a second Cargo profile (for local preview DMGs).
#        NOTARY_KEY_PATH + NOTARY_KEY_ID + NOTARY_ISSUER_ID — App Store Connect
#        API key (.p8) for notarization; all three set → notarize + staple the
#        app and the dmg, which removes the Gatekeeper warning entirely.
#        NOTARYTOOL_PROFILE — alternatively, a keychain profile saved with
#        `xcrun notarytool store-credentials` (local builds).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v cargo >/dev/null 2>&1 || PATH="$HOME/.cargo/bin:$PATH"
VERSION="$(grep -m1 '^version' "$ROOT/Cargo.toml" | sed 's/.*"\(.*\)".*/\1/')"
ARCH="$(uname -m)" # arm64 on Apple silicon runners
ZIG_ARCH="$ARCH"
[[ "$ZIG_ARCH" == "arm64" ]] && ZIG_ARCH=aarch64
# Pin Zig's deployment target to LSMinimumSystemVersion (12.0) so binaries built
# on newer macOS hosts (e.g. macOS 27) run on macOS 12.0 and every version above
# it. Keep this unexported: Rust's aarch64-apple-darwin already defaults to
# minos 11.0, and exporting MACOSX_DEPLOYMENT_TARGET into dist proc-macro builds
# breaks rustc dylib loading on macOS 27.
MIN_MACOS="${MIN_MACOS:-12.0}"
OUT_DIR="$ROOT/target/package"
APP="$OUT_DIR/Harness.app"
DMG_APP_NAME="CodeGraff.app"
DMG_STAGE="$OUT_DIR/dmg-stage"
DMG="$OUT_DIR/harness-$VERSION-macos-$ARCH.dmg"
APP_TARBALL="$OUT_DIR/harness-$VERSION-macos-$ARCH-app.tar.gz"
if [[ -n "${GRAFF_BINARY:-}" ]]; then
  [[ -x "$GRAFF_BINARY" ]] || { echo "GRAFF_BINARY is not executable" >&2; exit 1; }
fi

cd "$ROOT"
if [[ -n "${HARNESS_BINARY:-}" ]]; then
  [[ -x "$HARNESS_BINARY" ]] || { echo "HARNESS_BINARY is not executable" >&2; exit 1; }
  ENGINE_BINARY="${HARNESS_ENGINE_BINARY:-$(dirname "$HARNESS_BINARY")/harness-engine}"
else
  # PROFILE=release for a quicker local package; `headless` is the smaller
  # shipped engine. scripts/engine-size.sh builds it with this machine's paths
  # remapped and holds a `headless` build to the engine's size budget, the
  # same check pull-request CI runs (.github/workflows/engine-size.yml).
  ENGINE_BINARY="$("$ROOT/scripts/engine-size.sh" build)"
fi

rm -rf "$APP" "$DMG_STAGE" "$OUT_DIR"/harness-*-macos-*.dmg "$OUT_DIR"/harness-*-macos-*-app.tar.gz
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin"
(cd "$ROOT/apps/nano" && "$ROOT/scripts/heavy-build.sh" zig build -Doptimize=ReleaseSafe -Dtarget="${ZIG_ARCH}-macos.${MIN_MACOS}")
install -m 755 "$ENGINE_BINARY" "$APP/Contents/MacOS/harness-engine"
install -m 755 "$ROOT/apps/nano/zig-out/bin/harness" "$APP/Contents/MacOS/harness"
install -m 755 "$ROOT/apps/nano/zig-out/bin/harness-nano" "$APP/Contents/MacOS/harness-nano"
if [[ -f "$ROOT/apps/nano/zig-out/bin/harness-translate" ]]; then
  install -m 755 "$ROOT/apps/nano/zig-out/bin/harness-translate" "$APP/Contents/MacOS/harness-translate"
fi
install -m 755 "$ROOT/apps/nano/zig-out/bin/harness-github-runners" "$APP/Contents/Resources/bin/harness-github-runners"
sed "s/__VERSION__/$VERSION/" "$ROOT/dist/macos/Info.plist" >"$APP/Contents/Info.plist"
# ADR 0008: Verify both binaries inside the bundle carry the exact Cargo.toml
# release version so a stale build cache can never trigger an update loop.
CLI_VER="$("$APP/Contents/MacOS/harness" --version | awk '{print $2}')"
if [[ "$CLI_VER" != "$VERSION" ]]; then
  echo "error: harness CLI version ($CLI_VER) != Cargo.toml version ($VERSION)" >&2
  exit 1
fi
if [[ "$(strings "$APP/Contents/MacOS/harness-nano" | grep -Fc "version = \"$VERSION\"" || true)" -lt 1 ]]; then
  echo "error: harness-nano binary does not embed version $VERSION (stale .zig-cache)" >&2
  exit 1
fi
# graff ships inside the bundle (Contents/Resources/bin/graff): the app seeds
# ~/.harness/bin/graff from it and links `graff` onto the PATH. GRAFF_BINARY
# overrides; otherwise the latest codegraff release, checked against its
# SHA256SUMS. Release builds are already Developer ID signed and notarized.
GRAFF_ARCH="$ARCH"
[[ "$GRAFF_ARCH" == "arm64" ]] && GRAFF_ARCH=aarch64
mkdir -p "$APP/Contents/Resources/bin"
if [[ -n "${GRAFF_BINARY:-}" ]]; then
  install -m 755 "$GRAFF_BINARY" "$APP/Contents/Resources/bin/graff"
else
  GRAFF_ASSET="graff-$GRAFF_ARCH-macos.tar.gz"
  GRAFF_URL="${GRAFF_RELEASES_URL:-https://github.com/justrach/codegraff/releases/latest/download}"
  GRAFF_TMP="$(mktemp -d)"
  curl -fsSL "$GRAFF_URL/$GRAFF_ASSET" -o "$GRAFF_TMP/$GRAFF_ASSET"
  curl -fsSL "$GRAFF_URL/SHA256SUMS" -o "$GRAFF_TMP/SHA256SUMS"
  (cd "$GRAFF_TMP" && grep " $GRAFF_ASSET\$" SHA256SUMS | shasum -a 256 -c -)
  tar -xzf "$GRAFF_TMP/$GRAFF_ASSET" -C "$GRAFF_TMP"
  GRAFF_SRC="$GRAFF_TMP/graff-$GRAFF_ARCH-macos/graff"
  [[ -f "$GRAFF_SRC" ]] || GRAFF_SRC="$GRAFF_TMP/graff"
  install -m 755 "$GRAFF_SRC" "$APP/Contents/Resources/bin/graff"
  rm -rf "$GRAFF_TMP"
fi
echo "bundled $("$APP/Contents/Resources/bin/graff" --version | head -1)"
# Validate the actual pair before signing. A Graff release can run normally
# yet still look exclusively for the retired standalone nanocua.app.
python3 "$ROOT/scripts/check-graff-computer-use.py" --stage "$APP"
# codedb ships beside it (Contents/Resources/bin/codedb): the app seeds
# ~/.harness/tools/bin/codedb from it for the agents, then keeps that copy
# current from codedb's releases. CODEDB_BINARY overrides; otherwise the
# latest codedb release, checked against its checksums.sha256.
if [[ -n "${CODEDB_BINARY:-}" ]]; then
  install -m 755 "$CODEDB_BINARY" "$APP/Contents/Resources/bin/codedb"
else
  CODEDB_ASSET="codedb-darwin-$ARCH"
  CODEDB_URL="${CODEDB_RELEASES_URL:-https://github.com/justrach/codedb/releases/latest/download}"
  CODEDB_TMP="$(mktemp -d)"
  curl -fsSL "$CODEDB_URL/$CODEDB_ASSET" -o "$CODEDB_TMP/$CODEDB_ASSET"
  curl -fsSL "$CODEDB_URL/checksums.sha256" -o "$CODEDB_TMP/checksums.sha256"
  (cd "$CODEDB_TMP" && grep " $CODEDB_ASSET\$" checksums.sha256 | shasum -a 256 -c -)
  install -m 755 "$CODEDB_TMP/$CODEDB_ASSET" "$APP/Contents/Resources/bin/codedb"
  rm -rf "$CODEDB_TMP"
fi
echo "bundled $("$APP/Contents/Resources/bin/codedb" --version | head -1)"
# flint, nano, and nano-glimmer (justrach/nanoattention v0.3.96) ship inside
# Apple Silicon macOS bundles only (Contents/Resources/bin/{flint,nano,nano-glimmer})
# for managed local inference. v0.3.96 targets macOS 15.0 (minos 15.0) across
# all binaries and supports Flint INT4, Inkling 2 Mini, Qwen4-35B-A3B,
# Muse-Glimmer-1.5-30B (INT4 & INT8), Parakeet, and Cohere Transcribe 2.0.
# Pin each archive as well as the tag; FLINT_BINARY / NANO_BINARY /
# NANO_GLIMMER_BIN are local development overrides.
if [[ "$ARCH" == "arm64" ]]; then
  NANOATTENTION_URL="${FLINT_RELEASES_URL:-https://github.com/justrach/nanoattention/releases/download/v0.3.96}"
  FLINT_SHA256="7c415ff002b07fdb11db08c5d4a9b40c53fc5abf04e2a89ec69f9b4fecb48531"
  NANO_SHA256="eb4ff37dc3f62d3fefcb982e3db64eb9d4a9e4376555afa6fcc1bf1400726e7a"
  install_nanoattention_bin() {
    local name="$1"
    local override="$2"
    local sha256="$3"
    if [[ -n "$override" ]]; then
      [[ -x "$override" ]] || { echo "$name override is not executable: $override" >&2; exit 1; }
      install -m 755 "$override" "$APP/Contents/Resources/bin/$name"
      return
    fi
    local asset="${name}-aarch64-macos.tar.gz"
    local tmp
    tmp="$(mktemp -d)"
    curl -fsSL "$NANOATTENTION_URL/$asset" -o "$tmp/$asset"
    (cd "$tmp" && printf '%s  %s\n' "$sha256" "$asset" | shasum -a 256 -c -)
    tar -xzf "$tmp/$asset" -C "$tmp"
    local src="$tmp/${name}-aarch64-macos/${name}"
    [[ -f "$src" ]] || src="$tmp/${name}"
    install -m 755 "$src" "$APP/Contents/Resources/bin/$name"
    rm -rf "$tmp"
  }
  install_nanoattention_bin flint "${FLINT_BINARY:-}" "$FLINT_SHA256"
  echo "bundled flint ($APP/Contents/Resources/bin/flint)"
  install_nanoattention_bin nano "${NANO_BINARY:-}" "$NANO_SHA256"
  echo "bundled nano ($APP/Contents/Resources/bin/nano)"

  # nano-glimmer (justrach/nanoattention v0.3.96, minos 15.0) runs
  # Muse-Glimmer-1.5-30B (INT4 & INT8) with DFlash2 speculative decoding and
  # --prefix-cache. Its metallib shaders ship beside the binary in
  # Contents/Resources/bin/glimmer-shaders.
  GLIMMER_RELEASES_URL="${GLIMMER_RELEASES_URL:-https://github.com/justrach/nanoattention/releases/download/v0.3.96}"
  GLIMMER_SHA256="a462664b6685d958e696e15460133d6e0b7e4dc337144883797050be8d339226"
  install_nano_glimmer() {
    local override="${NANO_GLIMMER_BIN:-}"
    local shaders_dst="$APP/Contents/Resources/bin/glimmer-shaders"
    mkdir -p "$shaders_dst"
    if [[ -n "$override" ]]; then
      [[ -x "$override" ]] || { echo "nano-glimmer override is not executable: $override" >&2; exit 1; }
      install -m 755 "$override" "$APP/Contents/Resources/bin/nano-glimmer"
      local shaders_src="${NANO_GLIMMER_SHADERS:-$(dirname "$override")}"
      for lib in mg_kernels_m3.metallib mg_kernels_m4.metallib; do
        if [[ -f "$shaders_src/$lib" ]]; then
          install -m 644 "$shaders_src/$lib" "$shaders_dst/$lib"
        else
          echo "error: missing required Glimmer shader library $lib in $shaders_src" >&2
          exit 1
        fi
      done
      return
    fi
    local asset="nano-glimmer-aarch64-macos.tar.gz"
    local tmp
    tmp="$(mktemp -d)"
    curl -fsSL "$GLIMMER_RELEASES_URL/$asset" -o "$tmp/$asset"
    (cd "$tmp" && printf '%s  %s\n' "$GLIMMER_SHA256" "$asset" | shasum -a 256 -c -)
    tar -xzf "$tmp/$asset" -C "$tmp"
    local src="$tmp/nano-glimmer-aarch64-macos/nano-glimmer"
    [[ -f "$src" ]] || src="$tmp/nano-glimmer"
    install -m 755 "$src" "$APP/Contents/Resources/bin/nano-glimmer"
    for lib in mg_kernels_m3.metallib mg_kernels_m4.metallib; do
      if [[ -f "$tmp/build/glimmer/$lib" ]]; then
        install -m 644 "$tmp/build/glimmer/$lib" "$shaders_dst/$lib"
      elif [[ -f "$tmp/$lib" ]]; then
        install -m 644 "$tmp/$lib" "$shaders_dst/$lib"
      else
        echo "error: missing required Glimmer shader library $lib in $asset" >&2
        rm -rf "$tmp"
        exit 1
      fi
    done
    rm -rf "$tmp"
  }
  install_nano_glimmer
  echo "bundled nano-glimmer ($APP/Contents/Resources/bin/nano-glimmer)"

  # Optional nano-spark runtime (Muse-Spark-Open-816B-A42B) when supplied locally.
  if [[ -n "${NANO_SPARK_BIN:-}" ]]; then
    [[ -x "$NANO_SPARK_BIN" ]] || { echo "nano-spark override is not executable: $NANO_SPARK_BIN" >&2; exit 1; }
    if ! lipo -archs "$NANO_SPARK_BIN" 2>/dev/null | grep -qw "arm64"; then
      echo "nano-spark override is not an arm64 Mach-O binary: $NANO_SPARK_BIN" >&2
      exit 1
    fi
    install -m 755 "$NANO_SPARK_BIN" "$APP/Contents/Resources/bin/nano-spark"
    echo "bundled nano-spark ($APP/Contents/Resources/bin/nano-spark)"
  fi
fi

# Guard against host-stamped macOS deployment targets (e.g. building on a
# newer macOS host without pinning minos, which breaks launch on older macOS).
check_macho_minos() {
  local bin="$1"
  local max_minos="$2"
  local minos
  minos="$(otool -l "$bin" | awk '
    /cmd LC_BUILD_VERSION/ { in_bv = 1; next }
    in_bv && /minos / { print $2; exit }
    in_bv && /cmd / { in_bv = 0 }
  ')"
  if [[ -z "$minos" ]]; then
    echo "error: $bin has no LC_BUILD_VERSION minos" >&2
    exit 1
  fi
  if ! python3 -c '
import sys
def parse(v): return tuple(int(p) for p in v.split("."))
sys.exit(0 if parse(sys.argv[1]) <= parse(sys.argv[2]) else 1)
' "$minos" "$max_minos"; then
    echo "error: $bin requires macOS $minos (expected <= $max_minos)" >&2
    exit 1
  fi
}
check_macho_minos "$APP/Contents/MacOS/harness" "$MIN_MACOS"
check_macho_minos "$APP/Contents/MacOS/harness-nano" "$MIN_MACOS"
check_macho_minos "$APP/Contents/MacOS/harness-engine" "$MIN_MACOS"
if [[ -f "$APP/Contents/MacOS/harness-translate" ]]; then
  check_macho_minos "$APP/Contents/MacOS/harness-translate" "$MIN_MACOS"
fi
check_macho_minos "$APP/Contents/Resources/bin/harness-github-runners" "$MIN_MACOS"
check_macho_minos "$APP/Contents/Resources/bin/graff" "15.0"
check_macho_minos "$APP/Contents/Resources/bin/codedb" "15.0"
if [[ -f "$APP/Contents/Resources/bin/flint" ]]; then
  check_macho_minos "$APP/Contents/Resources/bin/flint" "15.0"
fi
if [[ -f "$APP/Contents/Resources/bin/nano" ]]; then
  check_macho_minos "$APP/Contents/Resources/bin/nano" "15.0"
fi
if [[ -f "$APP/Contents/Resources/bin/nano-glimmer" ]]; then
  check_macho_minos "$APP/Contents/Resources/bin/nano-glimmer" "15.0"
fi
if [[ -f "$APP/Contents/Resources/bin/nano-spark" ]]; then
  check_macho_minos "$APP/Contents/Resources/bin/nano-spark" "15.0"
fi

mkdir -p "$APP/Contents/Resources/licenses/fonts"
cp "$ROOT/apps/nano/assets/fonts/licenses/"* "$APP/Contents/Resources/licenses/fonts/"
cp "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/"
cp "$ROOT/third_party/licenses/Zeron-MIT.txt" "$APP/Contents/Resources/licenses/"
cp "$ROOT/third_party/licenses/CodeGraff-LICENSE.txt" "$APP/Contents/Resources/licenses/"
# Session chimes, by name, for the notification center to play: background
# chimes ride on their banner so Focus applies (apps/nano/src/sound.zig).
for chime in done request attention; do
  cp "$ROOT/apps/nano/assets/sounds/$chime.wav" "$APP/Contents/Resources/harness-$chime.wav"
done

# Icon: iconset from the pre-masked macOS icon (squircle + margins + shadow
# baked into dist/macos/icon-1024.png — sips can't alpha-mask, so the mask is
# applied ahead of time; dist/harness.png stays the full-bleed shared artwork).
ICONSET="$OUT_DIR/harness.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$ROOT/dist/macos/icon-1024.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  retina=$((size * 2))
  sips -z "$retina" "$retina" "$ROOT/dist/macos/icon-1024.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/harness.icns"
rm -rf "$ICONSET"

KEYCHAIN_ARGS=()
if [[ -n "${CODESIGN_KEYCHAIN:-}" ]]; then
  KEYCHAIN_ARGS=(--keychain "$CODESIGN_KEYCHAIN")
fi

if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  # Hardened runtime + secure timestamp are both notarization requirements.
  # (No --deep: Apple deprecated it; the bundle is a single Mach-O anyway.)
  # graff keeps codegraff's notarized signature unless it isn't Developer ID
  # signed yet (a local GRAFF_BINARY build).
  codesign --verify --strict "$APP/Contents/Resources/bin/graff" 2>/dev/null &&
    codesign -dv "$APP/Contents/Resources/bin/graff" 2>&1 | grep -q "Authority=Developer ID Application" ||
    codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/Resources/bin/graff"
  # codedb likewise: keep a Developer ID signature, else sign it ourselves so
  # the bundle notarizes.
  codesign --verify --strict "$APP/Contents/Resources/bin/codedb" 2>/dev/null &&
    codesign -dv "$APP/Contents/Resources/bin/codedb" 2>&1 | grep -q "Authority=Developer ID Application" ||
    codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/Resources/bin/codedb"
  if [[ -f "$APP/Contents/Resources/bin/flint" ]]; then
    codesign --verify --strict "$APP/Contents/Resources/bin/flint" 2>/dev/null &&
      codesign -dv "$APP/Contents/Resources/bin/flint" 2>&1 | grep -q "Authority=Developer ID Application" ||
      codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/Resources/bin/flint"
  fi
  if [[ -f "$APP/Contents/Resources/bin/nano" ]]; then
    codesign --verify --strict "$APP/Contents/Resources/bin/nano" 2>/dev/null &&
      codesign -dv "$APP/Contents/Resources/bin/nano" 2>&1 | grep -q "Authority=Developer ID Application" ||
      codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/Resources/bin/nano"
  fi
  if [[ -f "$APP/Contents/Resources/bin/nano-glimmer" ]]; then
    codesign --verify --strict "$APP/Contents/Resources/bin/nano-glimmer" 2>/dev/null &&
      codesign -dv "$APP/Contents/Resources/bin/nano-glimmer" 2>&1 | grep -q "Authority=Developer ID Application" ||
      codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/Resources/bin/nano-glimmer"
  fi
  if [[ -f "$APP/Contents/Resources/bin/nano-spark" ]]; then
    codesign --verify --strict "$APP/Contents/Resources/bin/nano-spark" 2>/dev/null &&
      codesign -dv "$APP/Contents/Resources/bin/nano-spark" 2>&1 | grep -q "Authority=Developer ID Application" ||
      codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/Resources/bin/nano-spark"
  fi
  # The entitlements let dictation reach the microphone, and dropped or
  # picked files from any folder stay readable, under the hardened runtime
  # (dist/macos/Harness.entitlements).
  codesign --force --options runtime --timestamp \
    --entitlements "$ROOT/dist/macos/Harness.entitlements" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/Resources/bin/harness-github-runners"
  codesign --force --options runtime --timestamp \
    --entitlements "$ROOT/dist/macos/Harness.entitlements" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/MacOS/harness-nano"
  codesign --force --options runtime --timestamp \
    --entitlements "$ROOT/dist/macos/Harness.entitlements" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/MacOS/harness-engine"
  codesign --force --options runtime --timestamp \
    --entitlements "$ROOT/dist/macos/Harness.entitlements" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/MacOS/harness"
  if [[ -f "$APP/Contents/MacOS/harness-translate" ]]; then
    codesign --force --options runtime --timestamp \
      --entitlements "$ROOT/dist/macos/Harness.entitlements" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP/Contents/MacOS/harness-translate"
  fi
  codesign --force --options runtime --timestamp \
    --entitlements "$ROOT/dist/macos/Harness.entitlements" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$APP"
else
  # Ad-hoc signature so the app launches on Apple silicon (Gatekeeper still
  # requires right-click → Open on first launch without notarization).
  codesign --deep --force --entitlements "$ROOT/dist/macos/Harness.entitlements" --sign - "$APP"
fi

# ADR 0008: Local live-bundle smoke gate before notarization/upload. Launch the
# signed app binary against an isolated temporary HOME for 3 seconds and assert
# that it stays alive (catching both startup crashes and self-update exit loops).
if [[ "${CI:-}" != "true" && "${SKIP_SMOKE_LAUNCH:-0}" != "1" ]]; then
  SMOKE_HOME="$(mktemp -d)"
  echo "running 3s live smoke check on $APP/Contents/MacOS/harness-nano..."
  HOME="$SMOKE_HOME" HARNESS_IPC_PORT=49877 HARNESS_NO_BUNDLE_RENAME=1 "$APP/Contents/MacOS/harness-nano" >/dev/null 2>&1 &
  SMOKE_PID=$!
  sleep 3
  if ! kill -0 "$SMOKE_PID" 2>/dev/null; then
    rm -rf "$SMOKE_HOME"
    echo "error: $APP/Contents/MacOS/harness-nano exited or crashed within 3s of launch" >&2
    exit 1
  fi
  kill "$SMOKE_PID" 2>/dev/null || true
  wait "$SMOKE_PID" 2>/dev/null || true
  pkill -f "$SMOKE_HOME" 2>/dev/null || true
  rm -rf "$SMOKE_HOME"
  echo "live smoke check passed: $APP/Contents/MacOS/harness-nano stayed up cleanly."
fi

# notarize <path>: submit to Apple and wait for the verdict. A rejection may
# still exit 0 depending on the notarytool version — the `stapler staple` that
# follows each call has no ticket to attach then, and fails the build for us.
NOTARY_AUTH=()
if [[ -n "${NOTARY_KEY_PATH:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER_ID:-}" ]]; then
  NOTARY_AUTH=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
elif [[ -n "${NOTARYTOOL_PROFILE:-}" ]]; then
  NOTARY_AUTH=(--keychain-profile "$NOTARYTOOL_PROFILE")
fi
notarize() {
  xcrun notarytool submit "$1" "${NOTARY_AUTH[@]}" --wait
}
NOTARIZE=false
[[ ${#NOTARY_AUTH[@]} -gt 0 ]] && NOTARIZE=true
if $NOTARIZE && [[ -z "${CODESIGN_IDENTITY:-}" ]]; then
  echo "notarization requires CODESIGN_IDENTITY (Developer ID Application)" >&2
  exit 1
fi

if $NOTARIZE; then
  # Staple the bundle BEFORE tarring it: the auto-updater swaps the .app with
  # no dmg involved, so the tarball copy must carry its own ticket to pass
  # Gatekeeper offline.
  ZIP="$OUT_DIR/harness-notarize.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  notarize "$ZIP"
  rm -f "$ZIP"
  xcrun stapler staple "$APP"
fi

# The auto-updater artifact. COPYFILE_DISABLE keeps macOS tar from adding
# AppleDouble `._Harness.app` entries (extended attributes) beside the bundle.
COPYFILE_DISABLE=1 tar -czf "$APP_TARBALL" -C "$OUT_DIR" Harness.app
echo "packaged: $APP_TARBALL"

# The DMG's copy carries the user-facing name. `ditto` keeps the signature
# and stapled ticket intact: neither covers the bundle's folder name.
rm -rf "$DMG_STAGE" && mkdir -p "$DMG_STAGE"
ditto "$APP" "$DMG_STAGE/$DMG_APP_NAME"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  codesign --verify --strict --deep "$DMG_STAGE/$DMG_APP_NAME"
fi

# The dmg presents the classic drag-into-Applications layout over the
# Codegraff workshop artwork (committed renders from scripts/dmg-background.swift).
# dmgbuild writes the .DS_Store (background, icon view, icon positions)
# directly — no Finder scripting, so it also works on headless CI runners.
# Always build with a pinned dmgbuild in a private venv. A user-local or
# system dmgbuild may be 2.x, which attaches through `diskutil image attach`
# at /Volumes/<volume_name> and ignores the private mountroot below; on the
# self-hosted Mac the runner may not write to /Volumes (macOS privacy
# controls), so copying `.VolumeIcon.icns` fails with EPERM. dmgbuild 1.6.x
# attaches with hdiutil, which honours `-mountroot`.
DMGBUILD_VERSION="1.6.7"
DMGBUILD_VENV="$OUT_DIR/dmgbuild-venv"
rm -rf "$DMGBUILD_VENV"
python3 -m venv "$DMGBUILD_VENV"
"$DMGBUILD_VENV/bin/pip" install --quiet --disable-pip-version-check \
  "dmgbuild==$DMGBUILD_VERSION"
PY_BIN="$DMGBUILD_VENV/bin/python"
"$PY_BIN" -c 'import dmgbuild, dmgbuild.core as c; print("dmgbuild", dmgbuild.__file__); assert hasattr(c, "hdiutil"), "dmgbuild without core.hdiutil"'

# dmgbuild writes `.VolumeIcon.icns` onto the attached volume. A leftover
# read-only /Volumes/CodeGraff (self-hosted Mac, including Codegraff GUI
# sync) makes that copy raise PermissionError. Detach well-known paths even
# when `hdiutil info` lists none, and attach the build image under a private
# mountroot so packaging never opens /Volumes/CodeGraff.
detach_stale_codegraff_volumes() {
  local mp p info plist
  if ! command -v hdiutil >/dev/null 2>&1; then
    return 0
  fi
  echo "detaching leftover CodeGraff DMG volumes"
  ls -la /Volumes 2>/dev/null || true
  info="$(hdiutil info 2>/dev/null || true)"
  plist="$(hdiutil info -plist 2>/dev/null || true)"
  while IFS= read -r mp; do
    [[ -n "$mp" ]] || continue
    echo "detaching leftover DMG volume: $mp"
    hdiutil detach -force "$mp" >/dev/null 2>&1 || true
    diskutil unmount force "$mp" >/dev/null 2>&1 || true
  done < <(
    { printf '%s\n' "$info" | python3 "$ROOT/scripts/macos_dmg_volume.py" --from-hdiutil || true
      printf '%s' "$plist" | python3 "$ROOT/scripts/macos_dmg_volume.py" --from-hdiutil-plist || true
      python3 "$ROOT/scripts/macos_dmg_volume.py" --well-known || true
    } | awk 'NF && !seen[$0]++'
  )
  (
    shopt -s nullglob
    for p in /Volumes/CodeGraff*; do
      echo "detaching leftover DMG volume: $p"
      hdiutil detach -force "$p" >/dev/null 2>&1 || true
      diskutil unmount force "$p" >/dev/null 2>&1 || true
    done
  )
  return 0
}

# Pair the 1x/2x background renders into a hidpi tiff so the artwork stays
# crisp on retina displays.
BG_TIFF="$OUT_DIR/dmg-background.tiff"
tiffutil -cathidpicheck "$ROOT/dist/macos/dmg-background.png" \
  "$ROOT/dist/macos/dmg-background@2x.png" -out "$BG_TIFF" >/dev/null 2>&1

detach_stale_codegraff_volumes
trap 'detach_stale_codegraff_volumes' EXIT

DMG_MOUNTROOT="$OUT_DIR/dmg-mnt"
mkdir -p "$DMG_MOUNTROOT"
APP="$DMG_STAGE/$DMG_APP_NAME" DMG="$DMG" BG_TIFF="$BG_TIFF" DMG_MOUNTROOT="$DMG_MOUNTROOT" ROOT="$ROOT" "$PY_BIN" - <<'PY'
import importlib.util
import os
import dmgbuild

# dmgbuild 1.6 attaches at /Volumes/<volume_name>. A leftover CodeGraff
# volume that bash did not list still captures that path. Point attach at a
# private mountroot; the HFS volume name stays CodeGraff.
mountroot = os.environ["DMG_MOUNTROOT"]
spec = importlib.util.spec_from_file_location(
    "macos_dmg_volume",
    os.path.join(os.environ["ROOT"], "scripts/macos_dmg_volume.py"),
)
vol = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vol)
try:
    from dmgbuild import core as dmg_core
except ImportError:
    dmg_core = None
if dmg_core is not None and hasattr(dmg_core, "hdiutil"):
    _hdiutil = dmg_core.hdiutil

    def hdiutil(cmd, *args, **kwargs):
        return _hdiutil(cmd, *vol.hdiutil_attach_args(cmd, args, mountroot), **kwargs)

    dmg_core.hdiutil = hdiutil
    print("dmgbuild attach mountroot:", mountroot)
else:
    raise SystemExit("dmgbuild has no core.hdiutil; cannot attach under the private mountroot")

app = os.environ["APP"]
dmgbuild.build_dmg(
    filename=os.environ["DMG"],
    volume_name="CodeGraff",
    settings={
        "format": "UDZO",
        "files": [app],
        "symlinks": {"Applications": "/Applications"},
        "icon": os.path.join(app, "Contents/Resources/harness.icns"),
        "background": os.environ["BG_TIFF"],
        "show_status_bar": False,
        "show_tab_view": False,
        "show_toolbar": False,
        "show_pathbar": False,
        "show_sidebar": False,
        "default_view": "icon-view",
        # Window and icon geometry must match scripts/dmg-background.swift.
        "window_rect": ((200, 120), (660, 400)),
        "icon_size": 104,
        "text_size": 12,
        "icon_locations": {os.path.basename(app): (165, 195), "Applications": (495, 195)},
    },
)
PY
trap - EXIT
detach_stale_codegraff_volumes
rm -rf "$DMG_MOUNTROOT" "$DMGBUILD_VENV" "$DMG_STAGE"
rm -f "$BG_TIFF"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  # Gatekeeper assesses the dmg's own signature too, not just the app inside.
  codesign --force --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$CODESIGN_IDENTITY" "$DMG"
fi
if $NOTARIZE; then
  notarize "$DMG"
  xcrun stapler staple "$DMG"
fi
echo "packaged: $DMG"

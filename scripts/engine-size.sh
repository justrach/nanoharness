#!/usr/bin/env bash
# The shipped engine's size budget, in one place for the macOS release
# (scripts/package-macos.sh) and pull-request CI (.github/workflows/engine-size.yml),
# so both build the same way and measure the same bytes.
#
# Usage: scripts/engine-size.sh build
#          Build harness-engine as macOS ships it (PROFILE, default `headless`,
#          with this machine's paths remapped), check a `headless` build
#          against the budget, and print the binary's path on stdout.
#        scripts/engine-size.sh check <binary>
#          Check a built engine against the budget.
#
# Budget: set by #353 at 15,000,000 bytes. Built this way on macOS arm64,
# #353's merge commit measures 14,701,744 bytes. Raised to 15,400,000 when
# v0.2.274's engine measured 15,100,592: the worktree cache sweep (#392),
# dictation, and MCP servers from Settings (#354), proposed by agents (#355)
# and handed to ACP agents (#358) added 398,848 bytes. That leaves 299,408
# bytes (2%), the headroom #353 left. Lowered to 14,900,000 when compact unwind
# took the engine from 15,366,832 to 14,590,768, which leaves 309,232 bytes
# (2%). A change that needs more raises the number here, in its own pull
# request, with the measured size and what it buys
# (node scripts/bench-engine-size.mjs main=<main's> branch=<yours>).
# HARNESS_ENGINE_MAX_BYTES overrides it for one local build.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE_MAX_BYTES_DEFAULT=14900000

usage() {
  echo "usage: scripts/engine-size.sh build | check <binary>" >&2
  exit 2
}

check() {
  local binary="$1"
  local max="${HARNESS_ENGINE_MAX_BYTES:-$ENGINE_MAX_BYTES_DEFAULT}"
  case "$max" in
    '' | *[!0-9]*)
      echo "HARNESS_ENGINE_MAX_BYTES must be a whole number of bytes: $max" >&2
      exit 2
      ;;
  esac
  [[ -f "$binary" ]] || { echo "no engine binary at $binary" >&2; exit 2; }
  local bytes
  bytes="$(wc -c <"$binary" | tr -d '[:space:]')"
  if (( bytes > max )); then
    echo "harness-engine is $bytes bytes, over its $max-byte budget (scripts/engine-size.sh)" >&2
    return 1
  fi
  echo "harness-engine is $bytes bytes, within its $max-byte budget ($((max - bytes)) to spare)" >&2
}

build() {
  command -v cargo >/dev/null 2>&1 || PATH="$HOME/.cargo/bin:$PATH"
  # PROFILE=release for a quicker local package; `headless` is the smaller
  # shipped engine, and the only profile the budget applies to.
  local profile="${PROFILE:-headless}"
  cd "$ROOT"
  # Strip this machine's paths from the engine (scripts/cargo-remap-paths.sh).
  local configs=(--config "$("$ROOT/scripts/cargo-remap-paths.sh")")
  # On Mach-O, LLVM describes a function to the unwinder in 4 bytes (compact
  # unwind) only when its personality is one it knows (C++, Objective-C, Swift).
  # Rust's isn't, so every function with a landing pad also got a DWARF record
  # of about 54 bytes: 756 KB of __eh_frame. This allows the compact form for
  # them too. It's safe while an image links at most three personalities; the
  # engine links one. Functions compact unwind can't describe keep DWARF.
  if [[ "$(uname -s)" == "Darwin" ]]; then
    configs+=(--config "target.'cfg(target_os = \"macos\")'.rustflags=['-Cllvm-args=-emit-compact-unwind-non-canonical']")
    # Our migrations use ordinary tables. Omit unused full-text, spatial
    # and dbstat modules from the bundled library. Keep SQLite's WAL, JSON,
    # virtual-table support and safety checks, and honor explicit builds.
    if [[ "$profile" == "headless" && -z "${LIBSQLITE3_FLAGS+x}" ]]; then
      export LIBSQLITE3_FLAGS="-USQLITE_ENABLE_FTS3 -USQLITE_ENABLE_FTS3_PARENTHESIS -USQLITE_ENABLE_FTS5 -USQLITE_ENABLE_RTREE -USQLITE_ENABLE_DBSTAT_VTAB"
    fi
  fi
  cargo build "${configs[@]}" --profile "$profile" -p harness-engine --bin harness-engine >&2
  local target_dir
  target_dir="$(cargo metadata --format-version 1 --no-deps | sed -n 's/.*"target_directory":"\([^"]*\)".*/\1/p')"
  local binary="$target_dir/$profile/harness-engine"
  if [[ "$profile" == "headless" ]]; then
    check "$binary"
  fi
  printf '%s\n' "$binary"
}

case "${1:-}" in
  build)
    [[ $# -eq 1 ]] || usage
    build
    ;;
  check)
    [[ $# -eq 2 ]] || usage
    check "$2"
    ;;
  *) usage ;;
esac

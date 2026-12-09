#!/usr/bin/env bash
# Print a `cargo --config` value that keeps the build machine's paths out of a
# shipped binary: panic locations and other source paths from crates.io and
# git dependencies read `tokio-1.54.1/src/...` instead of
# `<home>/.cargo/registry/src/index.crates.io-<hash>/tokio-1.54.1/src/...`.
# Workspace crates are already relative (`crates/engine/src/...`).
#
# Usage: cargo build --config "$(scripts/cargo-remap-paths.sh)" --profile headless ...
#
# The flags go in `target.'cfg(all())'.rustflags`, which Cargo joins with the
# per-target flags in .cargo/config.toml (the Windows static CRT) rather than
# replacing them, as RUSTFLAGS would. scripts/package-windows.ps1 builds the
# same list. rustc applies the last prefix that matches, so the most specific
# come last.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CARGO_HOME_DIR="${CARGO_HOME:-$HOME/.cargo}"

flags=()
remap() {
  case "$1" in *"'"*) echo "cargo-remap-paths: a path holds a quote: $1" >&2; exit 2 ;; esac
  flags+=("'--remap-path-prefix=$1=$2'")
}
remap "$HOME" "~"
remap "$CARGO_HOME_DIR" "cargo"
[[ -n "${CARGO_TARGET_DIR:-}" ]] && remap "$CARGO_TARGET_DIR" "target"
remap "$ROOT" ""
shopt -s nullglob
for index in "$CARGO_HOME_DIR"/registry/src/*/; do remap "${index%/}" ""; done
remap "$CARGO_HOME_DIR/git/checkouts" ""

joined="$(IFS=,; echo "${flags[*]}")"
printf "target.'cfg(all())'.rustflags=[%s]\n" "$joined"

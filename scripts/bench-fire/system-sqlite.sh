#!/usr/bin/env bash
# Local comparison only. The macOS 12 release must retain patched, bundled
# SQLite: older system libraries lack STRICT tables and newer SQLite APIs.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $(uname -s) == Darwin ]] || { echo 'Requires macOS.' >&2; exit 1; }
# Restrict this experiment to the tested SQLite family or newer. Check the
# Apple tool, not the version installed by Homebrew or the build SDK.
version=$(/usr/bin/sqlite3 -init /dev/null :memory: 'SELECT sqlite_version()')
if ! awk -F. '/^3\.[0-9]+\.[0-9]+$/ && $2 >= 54 { ok = 1 } END { exit !(ok && NR == 1) }' <<< "$version"; then
  echo "Unsupported Apple SQLite $version; use the bundled engine." >&2
  exit 1
fi

# libsqlite3-sys checks the first switch before its Cargo bundled feature.
# Disable .pc discovery to get the SDK's -lsqlite3, not a third-party dylib.
export LIBSQLITE3_SYS_USE_PKG_CONFIG=1 SQLITE3_NO_PKG_CONFIG=1 SQLITE3_STATIC=0
unset SQLITE3_LIB_DIR SQLITE3_INCLUDE_DIR
export CARGO_TARGET_DIR="$PWD/target/system-sqlite"
case ${1:-} in
  build)
    engine=$(scripts/engine-size.sh build)
    links=$(otool -L "$engine" | awk '/^[[:space:]]/ && /libsqlite3/ {
      sub(/^[[:space:]]+/, ""); sub(/ \(compatibility version [^()]*\)$/, ""); print
    }')
    case $links in
      /usr/lib/libsqlite3.dylib|/usr/lib/libsqlite3.0.dylib) printf '%s\n' "$engine" ;;
      *) echo "Expected Apple SQLite; linked: ${links:-none}" >&2; exit 1 ;;
    esac ;;
  test) exec cargo test --locked -p harness-sync --lib store:: ;;
  *) echo 'usage: system-sqlite.sh build | test' >&2; exit 2 ;;
esac

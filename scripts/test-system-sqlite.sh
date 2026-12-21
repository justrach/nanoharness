#!/usr/bin/env bash
# Check the packaged (bundled) and opt-in system SQLite engines, then cross-read mock chats.
set -euo pipefail

fail() { echo "$*" >&2; exit 1; }
if [[ $# -ne 2 ]]; then
  echo 'usage: scripts/test-system-sqlite.sh <bundled-engine> <system-engine>' >&2
  exit 2
fi
[[ $(uname -s) == Darwin ]] || fail 'This test requires macOS.'
for engine in "$@"; do
  [[ -f "$engine" && -x "$engine" ]] || fail "Not an executable: $engine"
done

sqlite_links() {
  otool -L "$1" | awk '/^[[:space:]]/ && /libsqlite3/ {
    sub(/^[[:space:]]+/, ""); sub(/ \(compatibility version [^()]*\)$/, ""); print
  }'
}

bundled=$(sqlite_links "$1")
[[ -z "$bundled" ]] || fail "Bundled engine directly links SQLite: $bundled"
system=$(sqlite_links "$2")
case "$system" in
  /usr/lib/libsqlite3.dylib | /usr/lib/libsqlite3.0.dylib) ;;
  *) fail "System engine must link only Apple's SQLite; found: ${system:-none}" ;;
esac

# A load command alone doesn't prove the engine uses the dylib. Reject local
# definitions and imports from other libraries, and require a real query API.
nm -m "$2" | awk '
  /[[:space:]]_sqlite3/ {
    if ($1 != "(undefined)" || $0 !~ /\(from libsqlite3(\.0)?\)$/) bad = 1
    if ($3 == "_sqlite3_step") step = 1
  }
  END { exit (bad || !step) }
' || fail 'System engine must import sqlite3_step and define no SQLite symbols.'

# Stripping hides even the bundled SQLite definitions from nm, not the file header.
LC_ALL=C grep -aFq 'SQLite format 3' "$1" || fail 'Bundled engine lacks the SQLite file header.'
if LC_ALL=C grep -aFq 'SQLite format 3' "$2"; then
  fail 'System engine still contains the bundled SQLite file header.'
else
  [[ $? == 1 ]] || fail 'Could not inspect the system engine for a bundled SQLite header.'
fi

exec node "$(dirname "$0")/bench-engine-size.mjs" --port-parity --repeat=200 "baseline=$1" "candidate=$2"

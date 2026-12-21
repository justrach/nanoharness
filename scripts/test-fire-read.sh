#!/bin/sh
# Run from the repository root with the pinned native Fire driver. Only the
# fault-test archive resolves its two OS calls to the scripted test functions.
set -eu
: "${HARNESS_FIREC:?set HARNESS_FIREC to the Fire release driver}"
work=$(mktemp -d "${TMPDIR:-/tmp}/fire-read.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
sed -e 's/sys_pread(/sys_journal_probe(/g' -e 's/sys___error()/sys_journal_errno()/g' \
    crates/engine/src/read_at.fire > "$work/test.fire"
"${HARNESS_FIREC%/*}/.fire-build/firec" --system nanoharness_read_at \
    < "$work/test.fire" > "$work/read_at.o"
ar rcs "$work/libnanoharness_fire.a" "$work/read_at.o"
rustc --edition 2024 --cfg fire_native --test crates/engine/tests/fire_read_at/faults.rs \
    -L "native=$work" -o "$work/faults"
"$work/faults"

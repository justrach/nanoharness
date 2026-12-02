#!/usr/bin/env bash
# Vendors nanocua, the macOS computer-use app, into apps/nanocua from a pinned
# commit of nanoui (https://github.com/justrach/nanoui, folder apps/nanocua).
# Harness builds and ships it from here (scripts/build-nanocua.sh).
#
#   scripts/vendor-nanocua.sh                  copy the pinned commit again
#   scripts/vendor-nanocua.sh --update [REF]   pin REF (default: main), then copy it
#   scripts/vendor-nanocua.sh --check          the tree matches the hash in VENDORED.md
#   scripts/vendor-nanocua.sh --check --upstream
#                                              and matches the pinned commit itself
#
# The pin lives in apps/nanocua/VENDORED.md. Copying is idempotent: the same
# pin gives the same bytes. Only two things differ from upstream, both made by
# this script: build.zig.zon fetches nanoui at the pinned commit (upstream
# builds against the nanoui checkout around it), and LICENSE is nanocua's
# license from that commit (upstream keeps it at third_party/licenses/). It
# also adds nanoui-notices/, nanoui's license and notices at that commit, which
# ship with the app because it links nanoui.
#
# Env: NANOUI_DIR  a nanoui checkout to read from instead of the network. It is
#                  only read: objects are fetched into it, its work tree and
#                  branches are never touched.
#      NANOUI_URL  default https://github.com/justrach/nanoui
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dest="$root/apps/nanocua"
pin_file="$dest/VENDORED.md"
url="${NANOUI_URL:-https://github.com/justrach/nanoui}"
url="${url%.git}"

check=false
upstream=false
update=false
ref=main
while [ $# -gt 0 ]; do
  case "$1" in
    --check) check=true ;;
    --upstream) upstream=true ;;
    --update)
      update=true
      if [ $# -gt 1 ] && [ "${2#-}" = "$2" ]; then ref="$2"; shift; fi
      ;;
    -h | --help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "vendor-nanocua: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

# A field from VENDORED.md: the backticked value on the line "- <name>: `value`".
pin_field() {
  [ -f "$pin_file" ] || return 0
  sed -n "s/^- $1: \`\\([^\`]*\\)\`.*/\\1/p" "$pin_file" | head -1
}

sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi
}

# One hash for a tree: every file but VENDORED.md, by path, in byte order.
tree_hash() {
  (
    cd "$1"
    find . -type f ! -path ./VENDORED.md ! -path './zig-out/*' ! -path './.zig-cache/*' ! -path './zig-pkg/*' |
      LC_ALL=C sort |
      while IFS= read -r f; do printf '%s  %s\n' "$(sha256_stdin <"$f")" "${f#./}"; done |
      sha256_stdin
  )
}

work="$(mktemp -d "${TMPDIR:-/tmp}/vendor-nanocua.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# A git directory that has `commit`: NANOUI_DIR, or a shallow, blob-less clone
# of the one commit (blobs come on demand, so only apps/nanocua's are fetched).
source_git() {
  local commit="$1"
  if [ -n "${NANOUI_DIR:-}" ]; then
    if ! git -C "$NANOUI_DIR" cat-file -e "$commit^{commit}" 2>/dev/null; then
      git -C "$NANOUI_DIR" fetch -q origin "$commit" >&2
    fi
    git -C "$NANOUI_DIR" rev-parse --absolute-git-dir
    return
  fi
  local repo="$work/nanoui.git"
  if [ ! -d "$repo" ]; then
    git init -q --bare "$repo"
    git -C "$repo" remote add origin "$url"
  fi
  git -C "$repo" fetch -q --depth 1 --filter=blob:none origin "$commit" >&2
  echo "$repo"
}

resolve_ref() {
  if [ -n "${NANOUI_DIR:-}" ]; then
    git -C "$NANOUI_DIR" fetch -q origin "$1" >&2
    git -C "$NANOUI_DIR" rev-parse FETCH_HEAD
  else
    git ls-remote "$url" "refs/heads/$1" | cut -f1
  fi
}

# Writes apps/nanocua as the pin makes it into `out`. Needs commit and the
# nanoui package hash; the version comes from the commit.
generate() {
  local commit="$1" package_hash="$2" out="$3"
  local gitdir
  gitdir="$(source_git "$commit")"
  mkdir -p "$work/export"
  git --git-dir "$gitdir" archive "$commit" apps/nanocua LICENSE THIRD_PARTY_NOTICES.md third_party/licenses |
    tar -x -C "$work/export"
  [ -f "$work/export/apps/nanocua/build.zig.zon" ] || { echo "vendor-nanocua: $commit has no apps/nanocua" >&2; exit 1; }
  rm -rf "$out"
  mkdir -p "$out"
  (cd "$work/export/apps/nanocua" && tar -cf - --exclude zig-out --exclude .zig-cache --exclude zig-pkg --exclude VENDORED.md .) |
    (cd "$out" && tar -xf -)
  cp "$work/export/third_party/licenses/codegraff-LICENSE.txt" "$out/LICENSE"
  # nanoui's own notices at that commit: nanocua.app links it.
  mkdir -p "$out/nanoui-notices/third_party"
  cp "$work/export/LICENSE" "$work/export/THIRD_PARTY_NOTICES.md" "$out/nanoui-notices/"
  cp -R "$work/export/third_party/licenses" "$out/nanoui-notices/third_party/"
  python3 -I - "$out/build.zig.zon" "$url" "$commit" "$package_hash" <<'PY'
import re, sys
path, url, commit, package_hash = sys.argv[1:]
text = open(path).read()
dep = '.nanoui = .{\n            .url = "git+%s#%s",\n            .hash = "%s",\n        },' % (url, commit, package_hash)
text, n = re.subn(r'\.nanoui = \.\{[^{}]*\},', lambda _: dep, text, flags=re.S)
if n != 1:
    sys.exit(f"{path}: expected one nanoui dependency, found {n}")
open(path, "w").write(text)
PY
  local day zon_version
  day="$(TZ=UTC git --git-dir "$gitdir" log -1 --date=format-local:%Y%m%d --format=%cd "$commit")"
  zon_version="$(sed -n 's/^ *\.version = "\([0-9.]*\)",/\1/p' "$out/build.zig.zon" | head -1)"
  echo "$zon_version.$day"
}

write_pin() {
  local commit="$1" package_hash="$2" version="$3" hash="$4"
  cat >"$pin_file" <<MD
# Vendored nanocua

This folder is generated from \`apps/nanocua\` in
[nanoui]($url) by \`scripts/vendor-nanocua.sh\`. Don't edit it here: change
nanocua upstream, then run \`scripts/vendor-nanocua.sh --update\` to move the pin
and copy it again. CI runs \`scripts/vendor-nanocua.sh --check --upstream\`, which
fails when this folder differs from the pinned commit.

- Source: \`$url\`
- Commit: \`$commit\`
- nanoui package hash: \`$package_hash\`
- Version: \`$version\`
- Content SHA-256: \`$hash\`

Two files differ from upstream, both written by the script: \`build.zig.zon\`
fetches nanoui at the same commit (upstream builds against the nanoui checkout
around it), and \`LICENSE\` is nanocua's license at that commit (upstream keeps it
at \`third_party/licenses/codegraff-LICENSE.txt\`). \`nanoui-notices/\` is
nanoui's own license and notices at that commit, which ship with the app
because it links nanoui.

**nanocua is not under Harness's license.** It keeps its own, in
[\`LICENSE\`](LICENSE), verbatim. nanoui, which it links, is MIT; its notices are in
the root \`THIRD_PARTY_NOTICES.md\`.

The version is nanocua's own (\`build.zig.zon\`) and the pinned commit's UTC date,
so every new pin builds a newer \`nanocua.app\`. Harness puts its copy in
\`~/Applications\` only when none is there or the one there is older
(\`crates/harness/src/nanocua_bundle.rs\`).
MD
}

if $check; then
  commit="$(pin_field Commit)"
  want="$(pin_field 'Content SHA-256')"
  [ -n "$commit" ] && [ -n "$want" ] || { echo "vendor-nanocua: $pin_file has no pin" >&2; exit 1; }
  got="$(tree_hash "$dest")"
  if [ "$got" != "$want" ]; then
    echo "vendor-nanocua: apps/nanocua changed since it was vendored (content $got, pinned $want)." >&2
    echo "Change nanocua upstream and run scripts/vendor-nanocua.sh --update." >&2
    exit 1
  fi
  if $upstream; then
    version="$(generate "$commit" "$(pin_field 'nanoui package hash')" "$work/expected")"
    if ! diff -r -q "$work/expected" "$dest" -x VENDORED.md >&2; then
      echo "vendor-nanocua: apps/nanocua differs from nanoui $commit." >&2
      exit 1
    fi
    if [ "$version" != "$(pin_field Version)" ]; then
      echo "vendor-nanocua: version $(pin_field Version) is not $version for $commit." >&2
      exit 1
    fi
  fi
  if $upstream; then echo "apps/nanocua matches nanoui $commit"; else echo "apps/nanocua matches its recorded hash (nanoui $commit)"; fi
  exit 0
fi

if $update; then
  commit="$(resolve_ref "$ref")"
  [ -n "$commit" ] || { echo "vendor-nanocua: no branch $ref at $url" >&2; exit 1; }
  # The package hash nanoui has at that commit, as zig computes it.
  package_hash="$(zig fetch "git+$url#$commit")"
else
  commit="$(pin_field Commit)"
  package_hash="$(pin_field 'nanoui package hash')"
  [ -n "$commit" ] && [ -n "$package_hash" ] || { echo "vendor-nanocua: no pin yet; run with --update" >&2; exit 1; }
fi

version="$(generate "$commit" "$package_hash" "$work/out")"
# Replace the folder's contents, keeping nothing upstream no longer has.
mkdir -p "$dest"
find "$dest" -mindepth 1 -maxdepth 1 ! -name VENDORED.md -exec rm -rf {} +
(cd "$work/out" && tar -cf - .) | (cd "$dest" && tar -xf -)
write_pin "$commit" "$package_hash" "$version" "$(tree_hash "$dest")"
echo "vendored nanocua $version from nanoui $commit into apps/nanocua"

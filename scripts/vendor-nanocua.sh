#!/usr/bin/env bash
# Vendors nanocua, the macOS computer-use app, into apps/nanocua from a pinned
# commit of its upstream source (https://github.com/justrach/codegraff, folder
# apps/nanocua). Harness builds and ships it from here (scripts/build-nanocua.sh).
#
#   scripts/vendor-nanocua.sh                  copy the pinned commit again
#   scripts/vendor-nanocua.sh --update [REF]   pin REF (default: main), then copy it
#   scripts/vendor-nanocua.sh --check          the tree matches the hash in VENDORED.md
#   scripts/vendor-nanocua.sh --check --upstream
#                                              and matches the pinned commit itself
#
# The pin lives in apps/nanocua/VENDORED.md. Copying is idempotent: the same
# pin gives the same bytes. apps/nanocua is upstream's folder byte for byte
# (its build.zig.zon already fetches nanoui at a pinned commit), plus two
# things the script adds, because the app ships from here: LICENSE, upstream's
# license at that commit, and nanoui-notices/, the license and notices of the
# nanoui commit build.zig.zon pins, which the app links.
#
# Env: CODEGRAFF_DIR  a checkout of the upstream repository to read instead of
#                     the network. Only read: objects are fetched into it; its
#                     work tree and branches are never touched.
#      CODEGRAFF_URL  default https://github.com/justrach/codegraff
#      NANOUI_URL     default https://github.com/justrach/nanoui
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dest="$root/apps/nanocua"
pin_file="$dest/VENDORED.md"
url="${CODEGRAFF_URL:-https://github.com/justrach/codegraff}"
url="${url%.git}"
nanoui_url="${NANOUI_URL:-https://github.com/justrach/nanoui}"
nanoui_url="${nanoui_url%.git}"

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
    -h | --help) sed -n '2,24p' "$0"; exit 0 ;;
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

# A bare, blob-less clone of `remote` holding `commit` (blobs come on demand,
# so only the archived folders' are fetched).
fetch_commit() {
  local name="$1" remote="$2" commit="$3"
  local repo="$work/$name.git"
  if [ ! -d "$repo" ]; then
    git init -q --bare "$repo"
    git -C "$repo" remote add origin "$remote"
  fi
  git -C "$repo" fetch -q --depth 1 --filter=blob:none origin "$commit" >&2
  echo "$repo"
}

# The upstream git directory, with `commit` in it.
upstream_git() {
  local commit="$1"
  if [ -n "${CODEGRAFF_DIR:-}" ]; then
    if ! git -C "$CODEGRAFF_DIR" cat-file -e "$commit^{commit}" 2>/dev/null; then
      git -C "$CODEGRAFF_DIR" fetch -q origin "$commit" >&2
    fi
    git -C "$CODEGRAFF_DIR" rev-parse --absolute-git-dir
  else
    fetch_commit codegraff "$url" "$commit"
  fi
}

# Writes apps/nanocua as the pin makes it into `out`.
generate() {
  local commit="$1" out="$2"
  local gitdir nanoui_commit nanoui_git
  gitdir="$(upstream_git "$commit")"
  rm -rf "$work/export" "$work/nanoui"
  mkdir -p "$work/export"
  git --git-dir "$gitdir" archive "$commit" apps/nanocua LICENSE | tar -x -C "$work/export"
  [ -f "$work/export/apps/nanocua/build.zig.zon" ] || { echo "vendor-nanocua: $commit has no apps/nanocua" >&2; exit 1; }
  rm -rf "$out"
  mkdir -p "$out"
  (cd "$work/export/apps/nanocua" && tar -cf - --exclude zig-out --exclude .zig-cache --exclude zig-pkg --exclude VENDORED.md .) |
    (cd "$out" && tar -xf -)
  cp "$work/export/LICENSE" "$out/LICENSE"
  # The nanoui the app links, as build.zig.zon pins it.
  nanoui_commit="$(sed -n 's|.*\.url = "git+[^#]*nanoui#\([0-9a-f]\{40\}\)".*|\1|p' "$out/build.zig.zon" | head -1)"
  [ -n "$nanoui_commit" ] || { echo "vendor-nanocua: build.zig.zon pins no nanoui commit" >&2; exit 1; }
  nanoui_git="$(fetch_commit nanoui "$nanoui_url" "$nanoui_commit")"
  mkdir -p "$work/nanoui" "$out/nanoui-notices"
  git --git-dir "$nanoui_git" archive "$nanoui_commit" LICENSE THIRD_PARTY_NOTICES.md third_party/licenses | tar -x -C "$work/nanoui"
  cp -R "$work/nanoui/." "$out/nanoui-notices/"
}

# Upstream's version at `commit`: its newest stable release tag at or before
# it, plus how many commits came after, so a copy from between releases is
# newer than the release before it and older than the one after.
version_at() {
  local commit="$1" gitdir tag count
  if [ -n "${CODEGRAFF_DIR:-}" ]; then
    gitdir="$(git -C "$CODEGRAFF_DIR" rev-parse --absolute-git-dir)"
    git -C "$CODEGRAFF_DIR" fetch -q --tags origin >&2
  else
    gitdir="$work/history.git"
    git init -q --bare "$gitdir"
    git -C "$gitdir" remote add origin "$url"
    git -C "$gitdir" fetch -q --filter=tree:0 --tags origin "$commit" >&2
  fi
  tag="$(git --git-dir "$gitdir" describe --tags --abbrev=0 --match 'v[0-9]*' --exclude '*-*' "$commit")"
  count="$(git --git-dir "$gitdir" rev-list --count "$tag..$commit")"
  tag="${tag#v}"
  if [ "$count" -eq 0 ]; then echo "$tag"; else echo "$tag.$count"; fi
}

write_pin() {
  local commit="$1" version="$2" hash="$3"
  cat >"$pin_file" <<MD
# Vendored nanocua

This folder is generated from \`apps/nanocua\` in the upstream nanocua source,
[codegraff]($url), by \`scripts/vendor-nanocua.sh\`. Don't edit it here: change
nanocua upstream, then run \`scripts/vendor-nanocua.sh --update\` to move the pin
and copy it again. CI runs \`scripts/vendor-nanocua.sh --check --upstream\`, which
fails when this folder differs from the pinned commit.

- Source: \`$url\`
- Commit: \`$commit\`
- Version: \`$version\`
- Content SHA-256: \`$hash\`

Everything but this file is upstream's \`apps/nanocua\` byte for byte, plus
\`LICENSE\` (upstream's license at that commit) and \`nanoui-notices/\` (the
license and notices of the nanoui commit \`build.zig.zon\` pins, which the app
links). Both ship with the app.

**nanocua is not under Harness's license.** It keeps its own, in
[\`LICENSE\`](LICENSE), verbatim.

The version is upstream's newest stable release at or before the commit, plus
the number of commits after it, so a copy from between releases is newer than
the release before and older than the next. Harness puts its copy in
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
    generate "$commit" "$work/expected"
    if ! diff -r -q "$work/expected" "$dest" -x VENDORED.md >&2; then
      echo "vendor-nanocua: apps/nanocua differs from upstream $commit." >&2
      exit 1
    fi
    echo "apps/nanocua matches upstream $commit"
  else
    echo "apps/nanocua matches its recorded hash (upstream $commit)"
  fi
  exit 0
fi

if $update; then
  if [ -n "${CODEGRAFF_DIR:-}" ]; then
    git -C "$CODEGRAFF_DIR" fetch -q origin "$ref" >&2
    commit="$(git -C "$CODEGRAFF_DIR" rev-parse FETCH_HEAD)"
  else
    commit="$(git ls-remote "$url" "refs/heads/$ref" | cut -f1)"
  fi
  [ -n "$commit" ] || { echo "vendor-nanocua: no branch $ref at $url" >&2; exit 1; }
  version="$(version_at "$commit")"
else
  commit="$(pin_field Commit)"
  version="$(pin_field Version)"
  [ -n "$commit" ] && [ -n "$version" ] || { echo "vendor-nanocua: no pin yet; run with --update" >&2; exit 1; }
fi

generate "$commit" "$work/out"
# Replace the folder's contents, keeping nothing upstream no longer has.
mkdir -p "$dest"
find "$dest" -mindepth 1 -maxdepth 1 ! -name VENDORED.md -exec rm -rf {} +
(cd "$work/out" && tar -cf - .) | (cd "$dest" && tar -xf -)
write_pin "$commit" "$version" "$(tree_hash "$dest")"
echo "vendored nanocua $version from upstream $commit into apps/nanocua"

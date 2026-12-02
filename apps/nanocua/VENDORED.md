# Vendored nanocua

This folder is generated from `apps/nanocua` in
[nanoui](https://github.com/justrach/nanoui) by `scripts/vendor-nanocua.sh`. Don't edit it here: change
nanocua upstream, then run `scripts/vendor-nanocua.sh --update` to move the pin
and copy it again. CI runs `scripts/vendor-nanocua.sh --check --upstream`, which
fails when this folder differs from the pinned commit.

- Source: `https://github.com/justrach/nanoui`
- Commit: `29bd2f37b347a8cc9f81b0c38b52580d73eeb92c`
- nanoui package hash: `nanoui-0.14.13-we0KMYBiZwDUWsln0omuafR20TJoXw46X5GZmFoxamJk`
- Version: `0.1.0.20261130`
- Content SHA-256: `19f7fa40119ca7f3704039d2bbb1fab14fb4432219edae0de55bb3d32846099d`

Two files differ from upstream, both written by the script: `build.zig.zon`
fetches nanoui at the same commit (upstream builds against the nanoui checkout
around it), and `LICENSE` is nanocua's license at that commit (upstream keeps it
at `third_party/licenses/codegraff-LICENSE.txt`). `nanoui-notices/` is
nanoui's own license and notices at that commit, which ship with the app
because it links nanoui.

**nanocua is not under Harness's license.** It keeps its own, in
[`LICENSE`](LICENSE), verbatim. nanoui, which it links, is MIT; its notices are in
the root `THIRD_PARTY_NOTICES.md`.

The version is nanocua's own (`build.zig.zon`) and the pinned commit's UTC date,
so every new pin builds a newer `nanocua.app`. Harness puts its copy in
`~/Applications` only when none is there or the one there is older
(`crates/harness/src/nanocua_bundle.rs`).

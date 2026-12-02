# Vendored nanocua

This folder is generated from `apps/nanocua` in the upstream nanocua source,
[codegraff](https://github.com/justrach/codegraff), by `scripts/vendor-nanocua.sh`. Don't edit it here: change
nanocua upstream, then run `scripts/vendor-nanocua.sh --update` to move the pin
and copy it again. CI runs `scripts/vendor-nanocua.sh --check --upstream`, which
fails when this folder differs from the pinned commit.

- Source: `https://github.com/justrach/codegraff`
- Commit: `562ebf9e585c18e0e13506c6072c833f4f0557b6`
- Version: `0.302.74.88`
- Content SHA-256: `0635f05189a077623c8c06a2931dbc966ecf65582fbceb89a2a437ebc0248b03`

Everything but this file is upstream's `apps/nanocua` byte for byte, plus
`LICENSE` (upstream's license at that commit) and `nanoui-notices/` (the
license and notices of the nanoui commit `build.zig.zon` pins, which the app
links). Both ship with the app.

**nanocua is not under Harness's license.** It keeps its own, in
[`LICENSE`](LICENSE), verbatim.

The version is upstream's newest stable release at or before the commit, plus
the number of commits after it, so a copy from between releases is newer than
the release before and older than the next. Harness puts its copy in
`~/Applications` only when none is there or the one there is older
(`crates/harness/src/nanocua_bundle.rs`).

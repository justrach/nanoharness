# macOS updater bridge

Every stable release ships two same-version macOS arm64 updater archives with separate manifest entries. The existing `-macos-arm64-app.tar.gz` name remains a genuine macOS 12.0 bridge so an updater that knows only that name can update without a manual DMG install. The `-macos-arm64-min15-app.tar.gz` archive and the default DMG remain macOS 15.0 builds. Once a bridge-aware client checks a newer release, it can choose the native archive on macOS 15 or later; macOS 12–14 and unknown hosts keep choosing the bridge archive.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| MB-1 | Requests an artifact name for the same release with macOS major 12, 13, 14, 15, 26 or unavailable | 12–14 and unknown select `-macos-<arch>-app.tar.gz`; 15 and 26 select `-macos-<arch>-min15-app.tar.gz` | Pure rule | `bridge: select the app archive for the macOS host major version` |
| MB-2 | Stages on macOS 15 with both checksums available and a same-version legacy bundle already in the old `updates/<version>/Harness.app` cache | The updater fetches and verifies the native archive, unpacks it once, and returns the newly staged bundle, not the old cached path | State / fake HTTP and extraction | `bridge: native staging does not reuse a legacy bundle staged for the same version` |
| MB-3 | Stages with a manifest whose checksum exists only under the non-selected archive name (for legacy, unknown and native hosts) | The updater names the missing selected checksum and does not download or extract anything, even though the other checksum matches the synthetic bytes | Refusal / fake HTTP and extraction | `bridge: staging refuses a checksum listed only under the other app archive name` |
| MB-4 | Stages on macOS 15 first without a checksum, then twice with the selected checksum | Missing checksum is refused; verified staging returns `Harness.app`, and the second verified call reuses the same staged path without downloading or unpacking again | Regression / fake HTTP and extraction | `fix-sec 8 bridge: stage_mac_app requires the tarball's checksum and stages Harness.app` |

Run the updater tests from `apps/nano`:

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter=bridge
```

The pure selector runs on any host. The staging tests run on macOS and inject the host major so their results do not depend on the OS version running the test. All bundle paths and archive bytes are synthetic; no real app is launched or replaced. These tests do not validate release packaging, signing, an actual boot on macOS 12, or the runtime OS detection source.

## Independent breaker review

- Mutated the selector's `>= 15` boundary to `> 15` and ran the bridge-filtered command above. It produced no test output before the harness terminated it after 120 seconds; the follow-up run with `-Dtest-filter='bridge: select the app archive'` killed the same mutant at 15 (legacy instead of native). Restored the boundary exactly afterward.
- Static routing review: 12–14 and an unknown host choose the unsuffixed archive, while 15 and later choose the min15 archive. The updater fetches the latest release directly, so a bridge-aware install need not visit intermediate releases. This does not verify that every later published release actually contains both archives.
- `bridge: retry after partial extraction and never reuse a different digest` reproduced a failed extraction leaving an executable that the retry accepted (expected two tar calls, got one). The updater now extracts into a unique temporary directory and only renames a completed extraction into the archive- and SHA-256-specific cache. The regression also checks that a changed manifest digest forces verification again.

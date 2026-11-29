# Live design artboards

| Case | Action | Expected | Layer |
|---|---|---|---|
| Open | Open Design Canvas and choose **Open live artboards** | A local, usable preview without a running server, signed-in account, or browse.app pairing | Nano UI and hidden WebKit |
| Resize | Choose 390 px, 768 px, then Fit pane | The WebKit content rectangle changes, capped at the actual pane width; no reload or lost state | Nano UI / layout |
| Return | Return to the canvas and reopen | Reuse the artboard tab for its owner; retain the chat and its draft | Nano UI |
| Review | Select Index then Detail in a rendered starter | Different visible content in the same viewport, no horizontal overflow or external navigation | Nonpersistent, offscreen WKWebView |
| Sources | Open a generated HTML page versus an ordinary URL | Local HTML gets width controls; public pages retain their original browser and pairing policy | Nano UI |
| Packaged capture | Run the native preview bundle hidden and export its initial desktop frame | The WebKit pixels are inside the actual mounted viewport, not just an empty rectangle below the native toolbar | macOS application / image check |

## Verification

The preview-specific Nano tests pass on the isolated Apple Silicon release build. Removing the viewport width clamp makes the 390-point assertion fail. A hidden launch of the signed app verifies that the mounted WebKit artboard is present in the snapshot, not just the surrounding toolbar. The viewport checks are not tests on a physical phone.

## Reproduce

From the repository root, with this checkout's cached Zig/Rust dependencies:

```sh
(cd apps/nano && CARGO_NET_OFFLINE=true ../../scripts/heavy-build.sh zig build test -Dtest-filter='design artboard')
(cd apps/nano && CARGO_NET_OFFLINE=true ../../scripts/heavy-build.sh zig build snap -- scenes/live-design-artboards.json ../../target/design-preview/scene)
python3 scripts/package-design-preview.py
swift scripts/render-design-artboard.swift
out="$PWD/target/design-preview"
"$out/Harness Design Preview.app/Contents/MacOS/harness-design-preview" --nanoui-hidden --nanoui-wait=1 --nanoui-snapshot="$out/nano-live-artboards.png"
swift scripts/render-design-artboard.swift --verify-app-snapshot "$out/nano-live-artboards.png"
```

The default packaging command creates a local ad-hoc build. `python3 scripts/package-design-preview.py --distribution` instead stages a fresh release bundle with the distribution identifier and license notices. That command does not sign, notarize, install or publish the app. The release archive requires Developer ID signing, Apple notarization and stapling before distribution.

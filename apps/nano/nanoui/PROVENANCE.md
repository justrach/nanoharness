# Vendored nanoui

Source: https://github.com/justrach/nanoui

Pinned revision: `0029f7bccecc6007d995aff81ed6b9954a01ee87` (tag `v0.14.18`,
nanoui 0.14.18). Zig package hash of that tag's unmodified distribution:
`nanoui-0.14.18-we0KMZVIbwDy2E1GxAGVIZa6QkXA2VUr5Ub9mo3eEWg5`.

The previous base was `09033e1fc9a2fe99fe9d276bb5e548914f4733a5`
(`v0.13.0-184-g09033e1`, reported as 0.13.0) with patches carried here.
The update to v0.14.18 took 648 upstream commits.

## What is copied

The upstream package's declared distribution paths: `build.zig`,
`build.zig.zon`, `src`, `tools/ios`, `tools/android`, `tools/web/build.zig`,
`tools/fixtures/runtime_signal_policy.zig`, `LICENSE`,
`THIRD_PARTY_NOTICES.md` and `third_party/licenses`. Also
`tools/fixtures/startup_alert_build.zig` and `tools/fixtures/startup_alert.zig`:
`build.zig` imports the first on macOS, but upstream's path list leaves it
out, so a package without it does not build. Examples, docs, CI, the web host,
the `nui` tool, benchmarks and other tools are not vendored. The MIT license
and every bundled third-party notice and license are kept unchanged.

## Local deviations from v0.14.18

Each item is a CodeGraff change that v0.14.18 does not have. Everything else
is upstream's file, byte for byte.

Package and build:
- `build.zig`: the runtime library builds with LLVM unless `-Dllvm=false`
  asks otherwise (never Zig's self-hosted backend by default), and the
  `test-scroll-fade` / `check-scroll-fade` gate steps.
- `build.zig.zon`: `PROVENANCE.md` and the two startup-alert fixtures in
  `paths`.
- `.gitignore`, `.gitattributes` for this checkout, and executable bits on
  the `tools/ios` and `tools/android` scripts.

App and window options:
- `Options.display_name` / `shownName()` (`src/app.zig`, `src/{linux,windows,ios,android}/app.zig`):
  the menu bar, About, Dock menu and tray show it, while `name` stays the
  data-directory name.
- Reduce Motion override: `Context.system_reduce_motion` and
  `Context.reduce_motion_override` (`src/ui/context.zig`), applied before each
  frame by `src/ui/a11y.zig` (macOS), `src/ios/surface.zig` and
  `src/android/{app,surface}.zig`.
- Font family overrides: `Context.setFontFamilies` and `cache_drops` in
  `src/ui/text_{mac,tt}.zig`.

Text and selection:
- In `src/ui/text_mac_wrap.zig`, a paragraph's characters are placed in one
  pass (`Carets`, `CTLineEnumerateCaretOffsets` in `src/ui/cf.zig`), so
  breaking one long line no longer takes time that grows with its square.
  A paragraph with text that reads from right to left is broken by CoreText's
  typesetter instead (`breakTurning`), and each of its lines is measured as it
  is drawn, so none of it falls outside the width.
- In `src/ui/text_tt.zig`, the portable renderer skips CR and LF when
  advancing the pen and resets kerning at line breaks. This keeps a link
  preview that fits on two lines from wrapping onto a third line.
- Prose multi-click selection: `text_selection.proseWordRange`,
  `sentenceRange`, `paragraphRange`, `proseRange` on top of upstream's UAX #29
  word and grapheme rules; `TextStyle.prose_selection`
  (`src/ui/text_style.zig`); the held multi-click unit and its drag in
  `src/ui/selection.zig`; `SelectionMode`/`Granularity` in
  `src/ui/textedit.zig`; `Options.selection_mode` in `src/ui/textfield.zig`;
  `clusterAtPoint` in `src/ui/textfield_lines.zig`.
- Positioned selection lines (`Content.Text.positioned_lines`,
  `ui.PositionedTextLine`): selectable text drawn by other nodes (inline
  math), in `content.zig`, `layout.zig`, `paint.zig` and `selection.zig`.
- Selected text for macOS accessibility: `src/ui/accessible_text.zig` and the
  selected-text, range and document element in `src/ui/a11y.zig`. A focused
  field's selection is reported as the focused element while the view is the
  first responder, whether or not the window is key.
- Text fields: `RangeWash` byte-range washes, sideways scrolling for
  non-wrapping multi-line fields, and cancelling a preedit before pointer
  selection, undo and programmatic caret moves (`textfield.zig`,
  `textfield_lines.zig`, `textfield_keys.zig`, `textedit.zig`).
- `Theme.selection` and `Theme.caret` (`src/ui/theme.zig`).
- `Context.leafImpl` copies a text leaf's string into the frame, for every
  `c.leaf` caller, not only `ui.text`.

Layout and scrolling:
- Measure reuse (`Node.measured_at`, `Context.layout_measures`,
  `Context.layout_reuse`): a box measured again at the width it was last
  measured at keeps its size, so nested growing rows do not cost 2^depth.
  Ported onto upstream's `measureAt`; a refit at an assigned width is never
  reused. The layout tests compare every rect with reuse off.
- `Style.scroll_anchor` / `ScrollAnchor` and `scroll.holdAnchor`: hold a
  named box or the first visible content through reflow. `Style.scroll_tail`
  keeps the last block reachable at the top when the viewport grows.
  `Style.scroll_editor` keeps a reader in place as a sibling editor grows.
- `tweenWithStep` allows transcript follow to limit one late frame without
  changing the clock for other animations.
- Overlay scrollbars: the thumb is its own hit target, hover strips
  (`Context.overlay_strips`, `pointerOverOverlayStrip`), the thumb stays while
  dragged and its fade restarts on release, a smooth fade at display refresh;
  `retain.zig` repaints for overlay thumbs.
- Scrollbar flash: a held or dragged bar leaves a distinct watched value, so
  release starts a fresh countdown (`paintScrollbars`).

Input and platform:
- Pointer cancellation: `Context.cancelPointer` / `reconcilePointer`, called
  as the window loses focus (`frame.zig`, once per loss via
  `Context.focus_seen`, so a press in a window that never had focus stays)
  and on real mouse moves (`surface_events.zig`).
- Drag and drop: file-reference URLs resolve to native paths, local files and
  PNG/TIFF image data are read during the drop (`surface_drop.zig`,
  `input.DropFile`, the drag types in `surface_events.zig`), and files copied
  in Finder resolve through `filePathURL`, local hosts only
  (`clipboard.readFiles` in `desktop.zig`).
- `Clipboard.write_image` (`input.zig`, `platform.zig`, `desktop.zig`,
  `tester.zig`).
- `NSView` hit testing reaches native children (`surface_events.zig`).
- Pacing: the link stays running for a `frameIn` due within 1.5 refreshes
  (`pacing.keepLinkForFrameIn`), `setRate` runs up to the screen's rate,
  `setPreferredFrameLatency(1)`, and a hidden window's frame-arena trim waits
  for `Context.begin` (`trim_frame_arena`, `Surface.setOcclusionVisible`).

Motion and look:
- Motion schemes: `src/ui/motion/{scheme,tests_scheme}.zig`,
  `Motion.effects_transition`, `springFrame`/`springNumber`,
  `Spring.fromRatio`/`dampingRatio`, `Easing.quint_out`.
- Tooltips: one warm group (`warm_until`, `cool_after`), hung below the
  control or right of a tall edge handle (`Options.side`, `ui.TooltipSide`).
- `Div.roundedCorners` and corner-selective fills and borders (`paintQuad`).
- SVGs register without decoding (`Images.registerSvg`, `svg.isValid`).

Upstream tests changed to match: `tests_page_drop.zig`'s Finder drop on a
native view expects the file's name and bytes (CodeGraff reads readable
local files during the drop) rather than a path URL.

Tests that cover these deviations: `tests_access.zig` (label lifetime),
`tests_overlay_bar.zig`, `tests_svg.zig` (its offscreen SVGs now sit past
the 384-point paint skirt upstream decodes ahead into), `tests_tooltip_parity.zig`,
`motion/tests_scheme.zig`, and the tests in `layout.zig`, `pacing.zig` and
`text_selection.zig`.

## Desktop rendering and text caches

These patches adapt local work in the nanoui tree based on `b4ebf0b` to
the pinned release. `src/ui/metal4.zig` shares the existing pipeline and
three buffer slots. A compatible device uses Metal 4 for single-pass SDR
frames. Glass, groups, external textures, HDR, app-owned encodes, logged
frames and live resize keep the original queue. Set `NANOUI_METAL4=0`
to force it. When switching queues, wait for submitted frames and release
their retained resources. An app may hold unsubmitted commands while
taking a snapshot, so readback has a private buffer fallback. Group
composites bind the gradient resource and the backdrop arguments use the
shader's alignment.

`text_keys.zig` shares font and layout keys across the native and portable
text backends. Keep the marker for scoped CoreText eviction. The Apple
run-font cache checks object identity first. Portable glyph keys are packed.

Run `../../../scripts/heavy-build.sh zig build test-harness-render` here
on native Metal and with `-Dportable=true`. Rebuild the runtime and desktop
client together after changing the renderer layout.

## Taken from upstream instead of the old local copies

These were carried here before and v0.14.18 now has them: scroll edge fades
(`scroll_fade.zig`), UAX #29 grapheme and word selection, `should_terminate`
and the Linux `should_close`, `View.after_frame`, EXIF orientation, the
native timeline row, haptics and detents (now with Android's backend),
D3D11/DirectWrite parity and negative clip radii (now with the HDR files),
the bottom overscroll rubber band (with upstream's limit: the viewport height,
at most 160 points; the local 35% limit is dropped), colour glyphs (upstream draws them through
the image atlas; the local BGRA glyph atlas is gone), and the sidebar
scrollbar idle timeout (`Style.scroll_bar_idle` replaces
`scroll_bar_idle_timeout`).

## Updating

Start from the new tag's distribution paths (plus the startup-alert fixtures
while upstream's list lacks them), merge the deviations above, and keep this
file's list in step. Run `zig build test` from `apps/nano`, and
`test-scroll-fade` here in native and `-Dportable=true` modes with LLVM.
Changed public structs (`Node`, `Context`, `Style`, `Theme`, options) need the
native runtime rebuilt through the package graph.

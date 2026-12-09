# UI SDK patterns in the native desktop UI

This is a behavioral adaptation, not an installation of `@ui-sdk/core`.
Harness packages the Zig/NanoUI desktop frontend. Vercel's beta SDK and its
framework adapters operate on browser elements; introducing a webview just for
focus handling would duplicate the existing native input and accessibility tree.

## Guidance reviewed

- [Focus and keys](https://ui-sdk.dev/docs/core/behaviors/focus): distinguish
  focus from selection; use roving focus for composite groups; support typeahead;
  recover focus after removal without taking it from a newer interaction.
- [Popups](https://ui-sdk.dev/docs/core/behaviors/popups): choose interaction
  behavior, not just a visual role. A modal task contains keyboard focus;
  Escape/Close return focus to its trigger. Nested dismissal belongs to the
  topmost layer. Outside-press dismissal is a policy, not a universal requirement.
- [Selection](https://ui-sdk.dev/docs/core/behaviors/selection): choosing an
  item or range is separate from moving keyboard focus.

The upstream source is [vercel-labs/ui](https://github.com/vercel-labs/ui),
particularly `apps/docs/content/docs/core/behaviors/`.

## First native adaptation: image inspectors

The app's one image viewer (`apps/nano/src/view_image_zoom.zig`), for chat and
GitHub pictures alike, keeps its focus with `apps/nano/src/preview_focus.zig`:

- Opening the viewer focuses Close, a safe first action.
- Tab and Shift+Tab cycle through Close and the bar's controls (Zoom out, the
  percentage, Zoom in, Copy image, Annotate, Open in side panel), without
  transferring keyboard focus into background controls.
- Enter and Space activate controls through NanoUI's existing interaction path,
  also used for pointer and assistive activation.
- A keyboard-only focus ring identifies the current control.
- Native accessibility button labels describe preview controls and image triggers.
- Escape and Close return focus to the opening image if it is still mounted;
  recovery does not overwrite focus already owned by another control.
- While it is up the viewer covers the window and owns the keyboard; from the
  moment it starts to close, keys are the app's again.

This does not establish full screen-reader dialog parity. No browser ARIA attributes are added to native UI.

## Shared controls and GitHub navigation

`control_behavior.zig` centralizes activation and keyboard-only focus indication.
It is used by the shared icon-button component (toolbar/sidebar/composer callers),
preview controls, account/checkout/branch menu rows, GitHub action buttons,
repository item cards and file disclosures. Native accessibility descriptions
include labels, enabled state and selection. Disabled controls are not Tab stops
and reject pointer, keyboard and assistive activation.

GitHub item-type tabs, detail sections and state filters use
`control_group.zig`: one Tab stop per group, Left/Right wrapping and Home/End.
Focus is separate from selection: only Enter/Space or a click commits a change,
so arrow navigation does not trigger host requests. Focus can recover after
loading temporarily disables a group, but not from a newer focused control.

The GitHub regression also addresses a concrete failure: the old focus-ring
helper consumed keyboard activation before a second pointer-only interaction
checked it. Each migrated control now uses exactly one activation interaction.
These menu-row changes do not add a global popup focus trap or dismissal stack.

## Deliberately not bundled

Roving focus/typeahead in pickers, hierarchical navigation, list-range selection,
and a global nested-popup dismissal stack need separate surface-specific work.
Project/model-picker Enter fixes and text-selection work already have existing
PRs, so they are not reimplemented here. Existing reduced-motion support is
retained rather than replaced by an animation dependency.

## Verification

Synthetic offscreen tests exercise Tab/Shift+Tab boundaries, Enter/Space,
keyboard focus indication, return-to-trigger/reopening, GitHub description and
activity pictures in the viewer. From `apps/nano`:

```sh
zig build test -Dtest-filter="reply images"
zig build test -Dtest-filter="github"
zig build test -Dportable=true -Dtest-filter="reply images"
zig build test -Dtest-filter="shared icon controls"
zig build test -Dtest-filter="native choices"
zig build test -Dtest-filter="native checkout menu"
```

The last three cover common controls, disabled states, roving focus and real
menu activation.
OS screen-reader navigation is not covered by these offscreen checks.

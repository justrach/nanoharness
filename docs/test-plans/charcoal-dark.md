# Codegraff Dark on charcoal

Use the existing default theme ID and synthetic scenes. Keep the contrast
requirements for text, controls, focus, selections, syntax and inline code.
The desktop and iOS catalogs share the same color roles.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CD-1 | Opens the app with default dark appearance | The page is charcoal, the shell is darker and peach actions stay distinct from the caret. Text, borders and selected rows meet their contrast bounds. | Palette | `Codegraff Dark is the default with peach accents on charcoal` |
| CD-2 | Reads labels on a card, input, overlay, active row or composer | The shell, page, card, raised surface and overlay increase in brightness in order. Small labels reach 4.5∶1 and body text reaches 9∶1. | Palette | `Codegraff Dark keeps neutral surfaces distinct and small labels readable` |
| CD-3 | Types in the compact or expanded composer | The real composer paints a charcoal fill and its blended peach focus edge reaches 3∶1. | UI tree | `Codegraff Dark paints a charcoal composer with a readable peach focus edge` |
| CD-4 | Reads Markdown and code | Dark syntax roles reach 7∶1, Light retains its colors and heading punctuation uses the new dark ink. | Highlighter | `Light and Codegraff Dark split dusty syntax roles at 4.5:1 on the code surface`, `Markdown: a heading's #s punctuation and its text the heading's; list markers punctuation` |
| CD-5 | Restores a saved Graff Moon preference or previews a different palette | The saved ID resolves to the default and a preview leaves a single, unchanged stock dark entry. | State | `a saved graff-moon selection aliases to Codegraff Dark`, `a snap overlay paints over Codegraff Dark without adding a picker row` |
| CD-6 | Opens the same theme on iOS | Both catalogs match the desktop vector and each other. Inline code retains at least 9∶1 contrast. | Parity | `theme: the Codegraff roles`, `testHostOutcomesCodegraffRolesMatchTheDesktopThemeVector`, `testHostOutcomesCodegraffVariantsMatchTheDesktopCatalog`, `testCodegraffDarkPaintsTintedWarmChips` |
| CD-7 | Opens a synthetic chat, selects a draft and enters fullscreen | The sidebar, messages, chips, diff and text selection remain legible at both sizes. | Snap | `scenes/codegraff-dark-workspace.json` |
| CD-8 | Checks a one-step change to the desktop card color against the bundled theme | The desktop runner reports the affected variant and the mismatched card role. | Parity | `theme: the Codegraff roles` |

From `apps/nano`, run the focused palette and composer checks, then the full
suite for the highlighter, custom imports and desktop vector.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter='Codegraff'
../../scripts/heavy-build.sh zig build test
../../scripts/heavy-build.sh zig build snap -- scenes/codegraff-dark-workspace.json /tmp/charcoal-dark
```

## Mutation and contrast checks

Seven mutations tried on the desktop. Six failed the existing tests. One
survived until CD-8 added the missing card comparison, leaving zero survivors.
For the catalog mutations, a temporary test build read `themes.json` from the
working tree instead of embedding it. Each run changed one field, then restored
it. The desktop vector runner already reads its file at runtime.

| Mutation | Test that caught it |
|---|---|
| Match the shell to the page at `#191A1D` | CD-1, CD-2 |
| Dim faint labels to `#777777` | CD-2 and the sidebar time test |
| Dim the caret and focus edge to `#46474B` | CD-3 |
| Dim syntax comments to `#808080` | CD-4 |
| Make the selection wash opaque with `#B3C3EEFF` | CD-2 and the sidebar time test |
| Change only the vector background from `#191a1d` to `#191a1c` | CD-6 |
| Change only the vector card from `#212226` to `#212227` | CD-8 after adding the card role |

Independent checks of the catalog colors after byte-rounded blending measured
4.66∶1 for faint labels on active rows, 3.28∶1 for the focused composer edge,
9.04∶1 for inline code and 7.00008∶1 for comments on the code surface.
The `Codegraff Dark` and updated `theme: the Codegraff roles` binaries each
passed 20 consecutive runs with the original palette and vector.

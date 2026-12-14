# Sidebar chat preview

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| SH-1 | Pause on Field guide, then move to Archive and Chat options in each theme | The delayed preview sits beside the row. The title appears above smaller, readable harness, project and age text. Each row action keeps its own quick hint. Leaving dismisses the hint. | UI | `sidebar simplicity: delayed chat preview separates title and context and yields to row actions` |
| SH-2 | Hover a long Codex conversation in a 390pt window | Its complete title wraps above the details and the preview stays in the window, clear of the hovered title. | UI | `sidebar simplicity: a long chat preview wraps inside the narrow window clear of the title` |
| SH-3 | Search for guide, then hover Field guide | The preview includes the title, project, harness and age of the result. | UI | `sidebar simplicity: hovering a Zen search result reveals its full context` |
| SH-4 | Hover a chat in Bookends, then its harness mark | Compare the preview and the short harness hint in Light and Dark, windowed and fullscreen. | Scene | `apps/nano/scenes/sidebar-simplicity.json` |
| SH-5 | Compare three unseen replies, hover the idle one, then expand the rows | The idle reply gets an accent ring and reads Unread in the preview and expanded list. A pending question and a failure retain distinct icons even when both are unseen. | UI | `sidebar simplicity: unread replies use a ring while input and failure have distinct shapes` |

Run from `apps/nano` with synthetic data.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="sidebar simplicity:"
../../scripts/heavy-build.sh zig build snap -- scenes/sidebar-simplicity.json /tmp/sidebar-hover
```

The baseline compiled and ran 26 tests. SH-1 caught the fixed charcoal
background in Light. SH-2 found the project, harness and age appended
to the long title. The other 24 checks passed.

## Breaker results

Raising the detail text from 12pt to the title's 13pt in a scratch copy
failed SH-1. All 28 combined font and sidebar checks passed on 20 consecutive
runs of the unmodified build. Twelve synthetic captures covered both themes
in compact, windowed and fullscreen layouts at 1× and 2×. At 318pt and 390pt
the preview appeared below the hovered row without covering its actions.
A long unbroken title stopped at five lines with an ellipsis and kept the
metadata visible.

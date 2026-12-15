# Similar chat titles and shortcut hints

Use synthetic conversations. The sidebar may shorten a title to fit its row. Hover and keyboard focus should still expose the full title. A pane number is local to the open list and never changes the saved conversation name.

| ID | Action | Expected result | Layer | Test |
| --- | --- | --- | --- | --- |
| AT-1 | Open two release chats at the default sidebar width. Click each in a window and fullscreen. | Desktop and mobile remain visible in both lists. Each shortened title has one ellipsis and selects the right chat. | UI tree | adaptive title keeps the different middle word in open panes and history |
| AT-2 | Split chats with the same title. Click each pane number. | Both buttons name the original chat and the pane. Selection follows the click and stored titles stay intact. | UI tree | adaptive title marks identical open panes by position without renaming chats |
| AT-3 | Use Tab and Enter in compact history. | The full title appears on focus and Enter opens that conversation. | UI tree | adaptive title distinguishes compact history and keeps keyboard navigation |
| AT-4 | Compare production, preproduction and postproduction chats. | All three endings fit and remain different. | UI tree | adaptive title keeps different beginnings of long final words |
| AT-5 | Compare three platforms for one issue. | Both the platform and issue number survive. | UI tree | adaptive title retains the platform alongside a shared issue number |
| AS-1 | Hover the first shortcut in tall and short wrapped layouts. | The hint leaves the greeting, other actions and composer visible. Buttons stay put. | UI tree | adaptive starters keep every wrapped action visible on hover |
| AS-2 | Hover a shortcut at 800 × 480. | The hint clears the composer even when all actions fit in a single row. | UI tree | adaptive starters keep a single row hint clear of the composer at minimum height |
| AT-6 | Open the second matching chat and enter fullscreen. | Both pane numbers remain visible after the change. | Native scene | workspace-adaptive.json |

Run from `apps/nano` in separate calls.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="adaptive "
../../scripts/heavy-build.sh zig build snap -- scenes/workspace-adaptive.json /tmp/workspace-adaptive
```

## Mutation checks

Disabling the shared-word lookup failed AT-1 and AT-3. Disabling hint placement failed AS-1. Both changes were reverted. Additional cases AT-4, AT-5 and AS-2 reproduced failures in the first implementation.

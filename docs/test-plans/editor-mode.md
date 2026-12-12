# Editor workspace mode

Editor is a fourth workspace preset alongside Zen, Developer and Design. It is selected by the user, not by opening a file; it does not add a Chat preset or a Files preference.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| ED-1 | Opens **Settings → Appearance** and selects **Editor** from the workspace presets | Zen, Developer and Design still appear; Editor becomes active and the Files explorer opens and lists the synthetic workspace | UI tree | `editor mode is a fourth Appearance choice and opens the Files explorer` |
| ED-2 | Opens a text file in the current preset, then chooses Editor with that file open | Opening the file alone doesn't switch presets; in Editor the text field is wider than before and takes more than half of the 1200-point window unless an explicit width is set | UI tree | `editor mode gives a text file most of the window` |
| ED-3 | Moves to the start of a text file, inserts a newline, types, and moves left | The visible status is one-based and moves from `Ln 1, Col 1` to `Ln 2, Col 4` to `Ln 2, Col 3` | UI tree | `editor mode status follows caret movement and typing` |
| ED-4 | Persists `uiMode: "editor"` to a disposable settings file and starts a new settings store | The store restores Editor as the effective workspace mode, not only as an unrecognized string | State | `editor mode is restored from the persisted workspace preset` |
| ED-5 | Opens the same Markdown fixture in Zen, Developer, Design and Editor; chooses Preview in Editor | The first three render Markdown first; Editor opens editable source first, and Preview still renders Markdown | UI tree | `editor mode opens Markdown source first without changing the existing presets` |
| ED-6 | Types into a file in Editor, switches to Developer, then returns to Editor and reopens the file | The unstaged edit is still dirty and visible, without forcing a save or fetching a replacement; Developer does not show the caret status | UI tree / state | `editor mode preserves dirty file text when switching away and back` |
| ED-7 | Opens a text file from a synthetic transcript tool card in an Editor-mode workspace, then toggles fullscreen | The file text and caret status are drawn in both snapshots, irrespective of the initial caret position | Snap | `apps/nano/scenes/editor-mode.json` |
| ED-8 | Moves across newlines and non-ASCII characters in both directions | Columns count Unicode scalars rather than UTF-8 bytes | Rule | `editor mode logical caret counts Unicode scalars and newlines in both directions` |

Mutation review: disabling automatic Files failed ED-1; disabling Markdown source-first failed ED-5. Both mutations were reverted. The resize check also exercised manual explorer closure at 1600 points and another round trip through 1200 points.

This change adds no new file access or save path; the existing file-editor tests continue to cover read-only snapshots, conflicts and failure handling. Run from `apps/nano`:

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter='editor mode'
../../scripts/heavy-build.sh zig build snap -- scenes/editor-mode.json /tmp/editor-mode-snap
```

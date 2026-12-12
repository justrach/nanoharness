# Editor source coloring and line numbers

Only the desktop Editor preset changes. The editable source buffer remains the source of truth for keystrokes, the caret, and the gutter.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| ES-1 | Opens Zig source in Editor, replaces a literal via native text input, moves left, then switches to Developer | The editable text colors the original tokens and the new literal, the caret and buffer reflect the edit, and Developer shows the same edited text without syntax colors or a gutter | UI tree / state | `editor source colors Zig tokens live while Developer stays plain` |
| ES-2 | Enables word wrap on a file with a long comment and a blank line, then inserts a newline above the last line | The blank line has a number; soft wraps don't add numbers; the last number stays aligned to the last source row and increments after the real newline | UI tree | `editor source numbers logical lines, not soft wraps` |
| ES-3 | Opens a short Zig file from a synthetic transcript in Editor, then enters fullscreen | The editable source and gutter numbers are drawn in both captures | Snap | `apps/nano/scenes/editor-source.json` |
| ES-4 | Scrolls into a wrapped multiline string after its opening quotes are offscreen | The visible fragment inherits the string color with offsets relative to the visible text | Rule | `editor source carries an offscreen multiline string through soft wraps` |
| ES-5 | Changes a multiline comment to a single-line comment without changing the total byte length | The next line regains its token colors; unknown languages remain plain | Rule | `editor source invalidates a same-length edit above the viewport` |

Mutation review: disabling token spans failed the color tests; numbering every visual row failed ES-2. Both changes were reverted. The unmodified implementation passed the focused tests.

Coloring is bounded to 256 KiB of source. A line over 4 KiB stops coloring from that point so that the lexer doesn't guess the state after a skipped line. Editing and line numbers remain available.

Run from `apps/nano`:

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter='editor source'
../../scripts/heavy-build.sh zig build snap -- scenes/editor-source.json /tmp/editor-source-snap
```

# Compact work details

A completed reply keeps its work folded. Opening the work should reveal short lists in one step while leaving command results under their own controls. All examples use synthetic transcripts.

| Id | The user | Then | Layer | Test |
|---|---|---|---|---|
| WD-1 | Opens **Worked for 27s** on a reply loaded from history | One command is visible. Hidden reasoning stays hidden. Its result stays hidden until the command is opened. Closing the work hides both and keeps the answer. | UI tree | `work details show one command from history and leave its result folded` |
| WD-2 | Watches a file read and command finish with reduced motion, then opens and closes the work | The live rows fold on completion. One click brings both back, another hides them. The answer remains visible. | UI tree | `work details reopen the live rows after completion with reduced motion` |
| WD-3 | Opens completed work with one through six file reads | One through five show every filename immediately. Six retain a summary that opens to all six rows. | UI tree | `work details show up to five files and keep six grouped` |
| WD-4 | Switches from detailed to compact mode, presses Enter on the work line, then activates it through accessibility | Detailed mode keeps its grouped summary and plain divider. In compact mode one focusable button reports the open state and toggles both rows. | UI tree | `work details open by keyboard and close by accessibility only in compact mode` |
| WD-5 | Watches a release summary finish and reopens its work | The command and both filenames appear on the first click and disappear on the second. The release summary stays visible. | Scene | `finished-work.json` |
| WD-6 | Reviews a command after a file read separated by narration | Ordinary calls qualify together. Streaming, interrupted, unresolved, failed, agent, plan, MCP and unknown calls retain their existing presentation. | Rule | `work details count ordinary calls across narration and protect special groups` |
| WD-7 | Opens a binary file or picture from a single read | The filename is ready to open on the first click in both appearances. | Scene | `file-pane-binary.json`, `file-pane-image-preview.json` and the light variants |
| WD-8 | Opens a command and two edits | The command and both filenames appear in the expanded work in both appearances. | Scene | `type-roles.json` and `type-roles-light.json` |

Run from `apps/nano` with `../../scripts/heavy-build.sh zig build test -Dtest-filter="work details"`, then `../../scripts/heavy-build.sh zig build snap -- scenes/finished-work.json /tmp/work-details`.

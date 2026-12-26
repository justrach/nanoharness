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
| WD-9 | Opens a short list split by narration in a narrow window, then widens the window and opens Tool access | The accented filename, narration and command appear in order. The command result stays hidden. A single Tool access link opens the map for the right chat. | UI tree | `work details preserve one Tool access link after steps split by narration` |
| WD-10 | Closes and reopens a completed turn with no answer twice | The group keeps its command summary on each reopening. The command and reasoning stay hidden. | UI tree | `work details leave work-only groups unchanged on repeated reopening` |
| WD-11 | Receives a tool call carrying a saved view, agent communication or compaction metadata | Each specialized call is excluded from the short-list rule even when its base kind is an ordinary command. | Rule | `work details preserve specialized metadata on otherwise ordinary calls` |

Run from `apps/nano` with `../../scripts/heavy-build.sh zig build test -Dtest-filter="work details"`, then `../../scripts/heavy-build.sh zig build snap -- scenes/finished-work.json /tmp/work-details`.

## Mutation and interaction checks

The first pass caught four of eight deliberate regressions. After adding WD-9, WD-10 and WD-11, the same four surviving changes each failed their new test. The final pass recorded **8 tried, 8 caught, 0 surviving**. Each run changed a single condition or removed one call. All changes were restored between runs.

| Change | First pass | Test catching the change |
|---|---|---|
| Exclude the fifth call from the short list | Caught | WD-3 |
| Permit unresolved calls | Caught | WD-6 |
| Invert the selected state exposed to accessibility | Caught | WD-4 |
| Show rows only when the user has made no explicit choice | Caught | WD-1 through WD-4 |
| Omit the Tool access footer | Survived | WD-9 failed with `MissingAccess` |
| Bypass specialized metadata checks | Survived | WD-11 rejected the changed rule |
| Require all calls to belong to one uninterrupted run | Survived | WD-9 failed with `MissingRead` |
| Treat reopened work-only groups as replies with answers | Survived | WD-10 lost the expected summary |

The additional UI cases run offline, with synthetic data. They exercise a 740-point window, a non-ASCII filename, narration between calls, resizing while open, navigation to the access map and repeated closing and reopening. The rule test also supplies a saved view, agent communication and compaction metadata directly.

With the production code restored, all 28 filtered tests passed in 20 consecutive runs. To repeat, run `../../scripts/heavy-build.sh zig build test-build -Dtest-filter="work details"` from `apps/nano`, then `for i in $(seq 20); do zig-out/bin/test || break; done`.

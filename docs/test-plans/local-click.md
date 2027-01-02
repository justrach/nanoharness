# Choose an installed local model from the composer

Run `../../scripts/heavy-build.sh zig build test -Dtest-filter='local click:'` from `apps/nano` on macOS. The test names below follow the `local click: ` prefix.

The desktop tests drive nanoui's actual composer, model picker and RPC handlers with an in-memory engine. The synthetic Mac has an Inkling checkpoint and a Glimmer INT8 checkpoint, with no INT4 weights. The selected model, draft and recorded requests are observed independently. Opening the picker may read status. Choosing a model must never open Settings, download weights, stop the server or call the unconditional start method.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| LC-1 | Clicks the composer chip, expands its model row and picks Glimmer INT8 while the server is off | The list offers both installed models. One request names `glimmer_int8`. The cloud choice remains until success. An outdated refreshed list cannot replace the exact INT8 route or restore cloud reasoning. | UI and RPC | `Glimmer INT8 starts from the chip and survives a stale cloud-only list` |
| LC-2 | Opens the chip without a preferred model or any catalog entries, then clicks Inkling | The request names `inkling`. Success selects `nanoattention/inkling-2-mini`. | UI and RPC | `Inkling starts even with an empty catalog and no preferred model` |
| LC-3 | Picks the running Glimmer instance | One `EnsureNativeModel` request confirms its route without an explicit restart. | UI and RPC | `selecting the running server reuses it` |
| LC-4 | Chooses Inkling while Glimmer is idle | The engine receives just one switch request, and the draft uses Inkling on success. | UI and RPC | `an idle Glimmer can switch to Inkling through one request` |
| LC-5 | Tries to switch away from Glimmer while another chat on this Mac is using it | The active turn blocks a replacement request. The draft retains its previous model. | UI and refusal | `a Glimmer turn in another chat prevents replacement` |
| LC-6 | Changes the draft to another computer before the reply arrives | The old computer's reply leaves the new target and its selection untouched. | UI and state | `a late start cannot change the draft on another device` |
| LC-7 | Receives an unknown-method error, a busy error, a different model or a stopped status | The picker surfaces the engine errors and keeps the previous choice in all four cases. | UI and failure | `failed or mismatched starts never select the requested route` |
| LC-8 | Searches for Inkling and presses Return | The filter narrows the choices and Return sends the same safe request as a click. | UI and keyboard | `typing a local model and pressing Return starts only that choice` |
| LC-9 | Starts a draft on a second Mac and chooses Inkling | Both status and activation name the selected Mac. The result stays on that host. | UI and routing | `a remote draft checks and starts on the chosen Mac` |
| LC-10 | Waits for Graff to finish returning an empty catalog | The chip visibly says “Choose model” so the user can discover the installed choices. | UI tree | `the chip names the action when Graff returns an empty catalog` |
| LC-11 | Picks External Inkling from Graff on a Mac with an external endpoint override and installed weights | The catalog keeps its label and route. No managed choices appear and the click sends no activation request. | UI and routing | `an external override preserves the catalog and bypasses managed activation` |
| LC-12 | Opens installed INT4 and INT8 choices at UI size 20 in a 760 × 480 window or fullscreen, Light or Dark | The visible row retains the precision suffix inside its clip bounds, and its accessible name remains the exact full model name. | UI tree and layout | `managed precision stays visible at maximum UI scale` |
| LC-13 | Receives the real missing-runtime error at UI size 20 in the same narrow layouts | The complete reason remains inside the picker and its clipping ancestors. The prior model and draft are unchanged. | UI tree and failure | `the runtime failure fits inside the picker at maximum UI scale` |
| LC-14 | Selects managed Glimmer INT8 in a narrow new draft at UI size 20 | The selected composer chip visibly retains INT8 and the exact INT8 route stays selected. | UI tree and layout | `the selected composer chip keeps its INT8 suffix at maximum UI scale` |

## Narrow layout reproduction

Before the layout fix, the combined filtered run passed 36/38 tests. LC-12 failed because the visible Glimmer row lost its precision suffix. LC-13 failed because the complete runtime reason extended beyond a clipped ancestor. LC-14's narrow draft case already passed. The snapshot pass separately reproduced the composer clipping in existing chats with two and three panes; LC-14 does not claim that split coverage.

The tests use only synthetic checkpoints and scripted engine replies, including the engine's missing-runtime error. Precision assertions allow a shortened visible name or separate suffix badge while retaining the exact accessible name. They check actual visible text and clip bounds rather than requiring one particular layout.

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
| LC-15 | Searches for a non-matching right-to-left name and activates Manage local models through accessibility, locally and on a second Mac | Settings opens the selected Mac's NanoAttention page. The draft and model remain unchanged, with no activation, download or stop request. | UI, accessibility and routing | `empty search opens local model settings through accessibility on the chosen Mac` |
| LC-16 | Opens the composer chip while host status is held and a stale INT4 route is cached, tries to use it, then receives status and chooses installed Inkling | The previous choice stays put while status is pending and the installed choice can still be activated afterward. | UI and delayed RPC | `a stale catalog route cannot bypass a pending host status` |
| LC-17 | Receives running state and the requested kind with a different model ID | The route is refused, the previous model remains selected, and the error names Settings → Agents → NanoAttention. | Confirmation and failure | `a running reply with the right kind but wrong route never selects it` |

## Narrow layout reproduction

Before the layout fix, the combined filtered run passed 36/38 tests. LC-12 failed because the visible Glimmer row lost its precision suffix. LC-13 failed because the complete runtime reason extended beyond a clipped ancestor. LC-14's narrow draft case already passed. The snapshot pass separately reproduced the composer clipping in existing chats with two and three panes. LC-14 covers one pane.

The tests use only synthetic checkpoints and scripted engine replies, including the engine's missing-runtime error. Precision assertions allow a shortened visible name or separate suffix badge while retaining the exact accessible name. They check the visible text and clip bounds.

## Mutation and attack results

The focused run before mutations passed all 41 tests, including LC-15 through LC-17 and the added settings-path assertions in LC-7. The raw unknown-method and busy diagnostics remain asserted unchanged. No additional production defect was confirmed by these attack cases.

Three independent changes to `local_picker.zig` were then tested together in one combined build. The result was **37 passed, 4 failed**. Each mutation triggered a separate failure.

| Mutation | Observed failure |
|---|---|
| Accept any string model ID after kind and running-state confirmation | LC-17 selected Inkling instead of retaining the cloud route. |
| Reverse the other-working-model refusal predicate | LC-5 sent an activation request instead of refusing before the RPC. |
| Drop the selected remote device from outgoing requests | LC-9 omitted the selected Mac from status requests. LC-15 opened local settings instead of the chosen Mac's settings. |

All three mutations were removed before running the full desktop suite.

## Live desktop trial

Use two clean clones of a synthetic Python Git repository. Its README defines the light shipping tier as 1 through 500 g, standard as 501 through 2,000 g, and heavy above that. The implementation checks `grams < 500`. Two existing tests cover examples and a zero-weight error, leaving 500 g untested.

In an isolated Mac build with NanoAttention 0.3.96, I used Computer Use to open the composer menu with the server off, select Inkling, and send the message below. I opened a blank chat on the second clone, expanded the current model row, clicked Glimmer INT8, and sent the same message. Each chat received exactly one user message.

> Summarize this repo, fix the 500 g boundary bug to match the README, add a regression test and run the tests. Report the results. Do not commit.

| Model | Time shown in the app | Regression coverage added | Result |
|---|---|---|---|
| Inkling 2 Mini | 2m 39s | 500 g | 3 tests passed |
| Glimmer INT8 | 15m 20s | 500 g and 501 g | 3 tests passed, plus a CLI sample |

Both summaries matched the README. Both models changed the comparison to `grams <= 500` and left the two edited files uncommitted. Each added test failed against the original implementation. Both fixes passed independent checks at −1, 0, 1, 499, 500, 501, 1,999, 2,000, 2,001 and 9,999 g.

Glimmer used one resident process across the file reads, edits, test run and answer. Its prompt processing repeated between steps. These timings are observations from one run per model. The first run exercised the model picker and engine changes. Separate automated checks cover the later error wording, custom providers and large text.

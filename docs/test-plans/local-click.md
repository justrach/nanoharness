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

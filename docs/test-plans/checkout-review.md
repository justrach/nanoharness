# Test plan: reviewing the checkout a chat uses now

All chats, computers, folders, patches and replies are synthetic. The tests use
nanoui's Tester. Names below omit the `ux next: ` prefix. The first two are in
`apps/nano/src/tests_ux_review.zig`, the others in `apps/nano/src/tests_ux_run.zig`.
CR-4 is a guard: a successful merge already retires the separate-copy line.
CR-1 through CR-3 should fail before the change.

| Id | What the person does | Then | Layer | Test |
|---|---|---|---|---|
| CR-1 | Presses Review and leaves Changes open as the chat list moves the same chat from the project to its own copy | Latest turn requests that chat's new folder on its computer. The old patch disappears even while waiting. A project reply arriving before or after the copy's reply never shows. | UI + RPC | `Latest turn follows the open chat into its separate copy` |
| CR-2 | Leaves Latest turn open as the same folder name moves to a different computer in the chat list | Both the request and the live watch move to the new computer. A late notification from the old one does nothing; changes on the new one refresh the panel. | UI + RPC | `Latest turn follows the chat to another computer at the same path` |
| CR-3 | In wide Zen, reads a reply that changed a copy, then asks a question that changes nothing | The last edit's line still says “In a separate copy” alongside the human branch name. Review and one Merge back are its only controls. | UI | `Zen names the branch on the last turn that changed the copy` |
| CR-4 | Presses Merge back in Zen and gets a successful answer before the chat list catches up | The line says “Merged back”, with no separate-copy claim, old branch or Merge back button, both before and after the move back to the project. | UI | `Zen stops naming the copy's branch as soon as it is merged` |

## Mutation results

Ignoring the device when matching a checkout failed CR-2. Omitting the branch from Graff copies failed CR-3. Both mutations were removed. The engine-side baseline is tested in [Latest turn in a separate copy](latest-turn-engine.md).

# Compare models in a new Git chat

Use an isolated Nano UI fixture with two synthetic models, a Git project and a
fake engine. Inspect the outbound requests without launching agents or spending
credits. All four UI test names start with `compare models: `.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CM-1 | Shift-clicks Cedar and Maple, confirms the comparison and sends twice | Before Send, the composer names the count and separate billing. Exactly two new chats receive the same prompt, each with its selected model, distinct message ID and own worktree from the same Git ref. | UI tree and RPC | `two explicit picks cost two runs, each with a fresh worktree` |
| CM-2 | Selects Cedar on Graff and the same model ID on Codex with Ctrl-Tab | The choices stay distinct and each agent receives its own request. | UI tree and RPC | `the same model id from two agents is two independent choices` |
| CM-3 | Removes and restores Maple, sends offline, then retries when connected | The count tracks selection. The failed send shows a notice and preserves the draft. Retrying sends one pair. | Failure and RPC | `toggling a row off and back on preserves a single pair after reconnect` |
| CM-4 | Chooses two models with Shift-Return, presses Escape, picks Maple normally and sends | Cancel leaves the draft unsent. A normal pick runs Maple exactly once. | UI tree and RPC | `Shift Return toggles a choice, Escape cancels, plain selection still runs once` |
| CM-5 | Uses the keyboard to stage both models and confirms in the picker | The count is visible and the composer warns about separate billing in both windowed and fullscreen layouts. Run with both light and dark settings. | Scene | `apps/nano/scenes/compare-models.json` |

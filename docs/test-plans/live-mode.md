# Live ACP model and mode

The active agent can report a model and mode during a turn. The mode is descriptive and cannot grant permissions. The shared chat pair in `protocol/desktop/acp-live-mode.json` pins the exact workspace configuration read by Nano.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| LM-1 | An ACP peer selects a model, reports its current mode, then sends conflicting updates for another session | Only the active chat shows the selected model and mode. High effort, read-only access and unrelated options survive. | ACP subprocess through engine RPC | `live_mode_and_model_follow_the_active_acp_session` |
| LM-2 | A mode-only config option arrives without a thought level or model | The agent's mode appears. Model, effort and access stay unchanged. | ACP subprocess through engine RPC | `live_mode_option_keeps_model_effort_and_other_options` |
| LM-3 | A person views the reporting chat, then switches to another | The active model follows the chat and Plan disappears from the second chat. | NanoUI | `live mode shows Plan for the reporting chat and clears it on switch` |
| LM-4 | A person takes a chat with a reported mode fullscreen | Plan stays visible in both window sizes. | Scene | `apps/nano/scenes/acp-live-mode.json` |

Run `scripts/heavy-build.sh cargo test -p harness-engine --test acp_live_mode` from the repository root. From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -Dtest-filter="live mode"` and `../../scripts/heavy-build.sh zig build snap -- scenes/acp-live-mode.json /tmp/acp-live-mode`.

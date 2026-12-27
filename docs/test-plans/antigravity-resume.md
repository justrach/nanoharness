# Antigravity ACP v1 restore

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AR-1 | Continues a saved chat on a peer offering both restore methods | One resume, one prompt, setup commands retained, no replay. Initialize to prompt takes less than a third of the load-only time. | ACP stdio | `antigravity_restore_skips_replay` |
| AR-2 | Continues when the peer explicitly asks to load the saved chat | Retry load once with the same session, cwd and servers. Submit once and discard old output. | ACP stdio | `antigravity_restore_loads_once_on_hint` |
| AR-3 | Resume fails with a busy session, expired login, missing session, damaged history or a load hint without load support | Surface the error without trying load, starting a new session or submitting the prompt. | ACP stdio | `antigravity_restore_refuses_unsafe_fallbacks` |
| AR-4 | The peer explicitly asks for a load, then repeats the hint when that load fails | Surface the load failure. Do not load twice, start a new chat or submit the prompt. | ACP stdio | `antigravity_restore_stops_after_a_failed_load` |

The synthetic peer sends 8,192 historical text updates on the load path. Its monotonic clock measures initialization through receipt of the next prompt, excluding process startup and teardown. The ratio measures the cost of waiting for history replay. No live model is involved.

## Mutation results

Five tried, five caught, zero surviving. The first pass missed a repeated load after failure. AR-4 now tests that sequence with a mixed-case hint. All mutations were reverted.

| Mutation | Caught by |
|---|---|
| Prefer load when the agent advertises both methods | AR-1, AR-2, AR-3 |
| Ignore a request to load an inactive session | AR-2 |
| Act on a load hint after login failure | AR-3 |
| Try a load the agent does not advertise | AR-3 |
| Repeat a failed load | AR-4 |

Run `scripts/heavy-build.sh cargo test --locked -p harness-adapters --test acp restore_` to check these scenarios alongside the other ACP v1 restore cases.

# Ensuring a local model is ready

Run `scripts/heavy-build.sh cargo test -p harness-engine --lib ensure_native_model`. The RPC tests use an isolated engine with synthetic hardware and a saved path for every model under a temporary directory. The Apple Silicon tests use empty weight shards, a small tokenizer fixture and a lazy loopback server. They neither download models nor run inference against real weights.

| ID | The caller | Expected result | Layer | Test |
|---|---|---|---|---|
| EM-1 | Addresses the request to a device | The engine recognizes the method as forwardable. | Routing | `device_target_is_forwardable` |
| EM-2 | Omits the model kind, uses a positional array, supplies context or path overrides, or sends a null, number, oversized or unknown name | The RPC rejects invalid parameters and leaves the generation and saved model alone. | RPC | `malformed_or_absent_kind_cannot_default_to_flint` |
| EM-3 | Requests Qwen4 on an unsupported host, with too little memory or without weights | The error explains the problem. No server starts and no checkpoint directory or model choice is created. | RPC and state | `unsupported_host_low_memory_and_missing_weights_are_not_starts` |
| EM-4 | Requests a saved checkpoint capped at 24,000 tokens, then switches to an idle model supporting more | Start with the largest fitting preset of 16,384, then keep this saved size on the next model. Each response contains the running model's full status. | RPC and manager | `cold_start_caps_the_saved_context_and_reuses_an_idle_custom_choice` |
| EM-5 | Repeats the same request after a loaded model's folder disappears | Reuse its endpoint, generation, credentials, checkpoint path and custom context. | RPC and registry | `running_same_kind_keeps_endpoint_generation_and_custom_settings` |
| EM-6 | Requests a valid model during startup | Reject the overlap and leave the pending generation intact. | Lifecycle | `starting_generation_is_never_superseded` |
| EM-7 | Tries a missing replacement, then one with an invalid tokenizer | Keep the previous server and its published settings available after both errors. | Lifecycle and registry | `broken_replacement_preserves_the_running_server_and_preferences` |
| EM-8 | Requests a new model while the previous worker is closing | Refuse a conflicting start until shutdown finishes. | Lifecycle | `cannot_start_until_a_stop_finishes_closing_the_worker` |
| EM-9 | Requests a switch while a loopback request is admitted but the backend lock is free | Refuse the replacement, reuse the active model, finish the original reply and then allow the switch. | HTTP and RPC | `admitted_http_sequence_blocks_replacement_even_after_backend_unlocks` |
| EM-10 | Sets a custom NanoAttention URL or key | Report an external provider and refuse a managed switch before touching its route or model settings. | RPC and environment | `external_provider_owns_its_catalog_and_cannot_be_replaced` |
| EM-11 | Points the saved Qwen4 folder at valid Flint weights | Refuse the wrong model. Keep the original Flint endpoint and saved choice. | RPC and registry | `wrong_weights_preserve_the_active_model` |
| EM-12 | Uses a saved context of 131,072 tokens with a checkpoint supporting exactly that many | Keep the full 131,072 tokens in both the response and preferences. | RPC and registry | `exact_context_limit_is_usable` |
| EM-13 | Stops the current model while the next tokenizer is queued | The pending switch fails. No new endpoint appears after Stop, and the old preferences remain. | Lifecycle | `stop_during_preparation_prevents_late_publication` |
| EM-14 | Admits a request to the current model while the next tokenizer is queued | The switch fails, keeps the old endpoint and succeeds on retry once the request finishes. | Lifecycle and admission | `admission_during_preparation_protects_the_old_model` |

EM-8 uses a channel to hold the worker in its close callback. EM-9 runs the loopback server on its own current-thread runtime. The test pauses that runtime, releases the fake worker and observes its lock becoming available before asking another runtime to switch models. This checks the admission boundary without depending on thread timing or a particular socket buffer size.

EM-13 and EM-14 reserve the runtime's only blocking thread. They poll a switch once, then stop the server or acquire its admission permit before allowing tokenizer preparation to proceed.

## Breaker results

EM-2 caught a positional request, `["flint"]`, reaching checkpoint validation. The RPC now requires a JSON object with named parameters. The same test rejects a two-element array, attempts to override the path or context, an Arabic name and an 8 KiB name.

Five independent guard changes shared one test build. Each failed its corresponding test below. The other nine tests passed. **5 tried, 5 killed, 0 surviving.**

| Changed behavior | Failed test | Result |
|---|---|---|
| Accept another start while the current model is starting | EM-6 | Killed |
| Skip the checkpoint kind check during model selection | EM-11 | Killed |
| Require the saved context to be strictly below the checkpoint limit | EM-12 | Killed |
| Ignore a generation change during model selection | EM-13 | Killed |
| Skip the last admission check when the old server's gate is open | EM-14 | Killed |

After restoring the guards and rebuilding on Apple Silicon, all 14 tests passed in each of 20 consecutive runs of the test binary filtered to `ensure_native_model`.

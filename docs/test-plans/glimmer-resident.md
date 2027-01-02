# Resident Glimmer worker and progress RPC

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| GR-1 | Starts Glimmer with a draft, shaders, prefix cache and ANE disabled | The session keeps the requested flags and context. Prompt and output budget stay off the command line. Token and stats parsing still work. | rule | `glimmer_args_and_output_parser_handle_dflash2_shaders_and_prefix_cache` |
| GR-2 | Stages a prompt without generating, generates, continues and resets | One child receives three full prompts with their budgets. The continuation includes prior output. Reset clears the prefix and graceful close sends QUIT and reaps the child. | state, process | `one_process_handles_staged_prompt_continuation_and_reset` |
| GR-3 | Sends a 65,536-token prompt to Glimmer INT8 | Every token arrives on one stdin line. The child returns output without hitting the command-line limit. | boundary | `prompt_of_65536_tokens_fits_one_stdin_command` |
| GR-4 | Receives an ERROR frame while the process is still alive | The refusal reaches the caller, progress clears, the child is reaped and retry starts a fresh session. | failure | `error_frame_clears_progress_and_restarts_worker` |
| GR-5 | Loses the subprocess during prefill | The call fails, clears progress and reaps the child. A new request starts a clean session. | failure | `unexpected_eof_clears_progress_and_restarts_worker` |
| GR-6 | Forces a stop or drops an idle worker | No running or unreaped child remains in either case. | lifecycle | `drop_and_forced_close_reap_the_process` |
| GR-7 | Polls GetNativeGlimmerProgress on both Glimmer variants | The child sees no command before READY. The RPC returns only the active model, phase and counts during loading, prefill and decode, and null before, after generation and after close. | local RPC, process | `progress_rpc_waits_for_ready_and_reports_only_active_model_counts` |
| GR-8 | Sends a wrong or decreasing count, a backwards phase change, an empty list or a result inconsistent with the budget or decode count | The caller gets an error even when a valid result follows. Progress clears, the child exits and the next request starts fresh. | protocol, process | `invalid_counts_or_empty_output_fail_and_clear_the_session` |
| GR-9 | Leaves a token missing between two delimiters | The worker rejects the whole result. A retry uses a fresh session. | protocol, state | `missing_token_in_a_result_never_silently_shortens_the_history` |
| GR-10 | Stops the worker before READY or when the child won't read a 65,536-token prompt | Cancellation ends the request within three seconds, clears progress and reaps the subprocess. | lifecycle, process | `stop_reaps_a_stalled_child_during_loading_or_a_large_prompt_write` |

Run `scripts/heavy-build.sh cargo test -p harness-engine --lib -- flint::glimmer_resident_tests flint::tests::glimmer_args`.
The Unix tests use an isolated Python 3 executable with synthetic responses. A FIFO holds each progress frame until the Rust test observes it. Deadlines prevent hangs. One launch for three generations is the performance check. The desktop tests cover rendering separately.

## Breaker results

Two mutations tried, two killed, zero surviving. Both ran individually and were restored byte for byte.

| Mutation | Caught by |
|---|---|
| Discard the resident process on reset | GR-2 observed two launches instead of one. |
| Publish every prefill and decode event as Glimmer INT4 | GR-7 expected Glimmer INT8 during its second request. |

Eleven invalid frame sequences and both stop cases passed before the parser fix. GR-9 exposed a defect in the original implementation. The worker accepted `GEN_TOKENS 42,,200008` as two valid IDs and silently skipped the missing value.

The parser now rejects the entire malformed result, clears progress and reaps the child. GR-9 verified that a fresh retry works. All ten cases passed in each of twenty consecutive runs.

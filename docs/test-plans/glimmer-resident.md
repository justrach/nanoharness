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

Run `scripts/heavy-build.sh cargo test -p harness-engine --lib -- flint::glimmer_resident_tests flint::tests::glimmer_args`.
The Unix tests use an isolated Python 3 executable with synthetic responses. A FIFO holds each progress frame until the Rust test observes it. Deadlines prevent hangs. One launch for three generations is the performance check. The desktop tests cover rendering separately.

For mutation testing, try launching on every reset, skipping READY, forwarding only the latest suffix, omitting QUIT or wait, retaining a failed process, mislabelling INT8, and leaving the final decode count visible while idle.

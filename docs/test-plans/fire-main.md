# Fire headless engine lifecycle

Preserve the decisions made by `Engine::run` as they move to Fire. The tests call the engine's private decision module with all 40 combinations of synthetic inputs across the four rules. They check which actions the host should take, not IPC, token file I/O, terminal processes or elapsed time. No UI changes.

| Id | Caller | Required result | Layer | Test |
|---|---|---|---|---|
| FM1 | Open a local workspace with or without a profile, regardless of prior sign-in | Assemble only with a profile; never prompt for cloud sign-in | rule / refusal | `local_startup_never_prompts` |
| FM2 | Open a synced workspace with a ready profile | Assemble immediately | rule | `ready_synced_profile_skips_sign_in` |
| FM3 | Open a synced workspace without a profile, then resolve one after onboarding | Request sign-in, then assemble | state | `onboarding_unlocks_synced_startup` |
| FM4 | Open a synced workspace without a profile and still have none after onboarding | Request sign-in once, then reject instead of retrying or assembling | failure | `incomplete_onboarding_stops_after_one_attempt` |
| FM5 | Start a sandbox in either scope, with or without platform terminal support | Never publish IPC tokens or enable agent terminals; watch sign-out only for synced workspaces | refusal | `sandbox_keeps_tokens_private_and_disables_agent_terminals` |
| FM6 | Start outside a sandbox in either scope, with or without terminal support | Publish IPC tokens, enable agent terminals only where supported and watch sign-out only for synced workspaces | rule | `host_services_follow_platform_and_scope` |
| FM7 | Check for an update restart with each subset of sessions, regular terminals, updates and agent terminals busy | Only the all-idle state permits restart; even an update alone blocks it | rule | `any_busy_resource_blocks_restart` |
| FM8 | Stop normally or report revocation, in either scope and sandbox mode | Request edge disconnect with reply grace only for synced revocation; remove token files only outside the sandbox | rule / cleanup | `shutdown_separates_revocation_from_token_cleanup` |
| FM9 | Replay equal, before, and after cursors at opposite ends of the u64 range | Only the latest valid row can trigger reset; no subtraction overflow | rule | `replay_classifies_full_width_sequences_and_counts` |
| FM10 | Replay sequences and counts differing only above bit 31 | Never truncate either to 32 bits | rule | `replay_uses_high_bits_even_when_low_words_match` |
| FM11 | Leave an agent PTY open with no active session, then close it | Block background restart until the PTY is closed | host | `open_agent_pty_blocks_background_restart_even_without_a_running_session` |
| FM12 | Change the compiler action or table generator alone | Trigger the size and Fire verification workflow | CI | `test_engine_size_runs_for_anything_that_changes_the_shipped_engine` |

## Build and verification

The decision sources in `crates/engine/src` are `main.fire` (lifecycle), `replay.fire` (journal cursor), [`turn.fire`](fire-turn.md) (session, queue and IPC decisions) and [`cli.fire`](fire-cli.md) (command parsing). `fire_main.rs` maps engine observations to the scalar ABI and decodes effects. The async Rust host still owns authentication, IPC, PTYs, storage, networking and the 100 ms reply window. These proofs cover decisions, not the implementation of those effects.

The macOS arm64 release and size workflows pin the Fire 0.0.3.10 archive by digest and link native objects. Ordinary builds need no compiler or download: `fire_program.rs` contains 64 lifecycle inputs (40 distinct cases), six replay classes, 512 turn inputs and 256 CLI transitions evaluated by the native compiler. The replay contracts classify every u64 by sequence ordering and whether `seen` is zero. Cargo rejects edits that leave the source and program out of sync. CI also recompiles and compares the output, not just its digest.

On Apple silicon, set `HARNESS_FIREC` to the absolute path to the 0.0.3.10 `firec` release driver. After editing a rule, run `python3 scripts/fire-engine.py` and include its generated file. Verify both modes from the repository root:

```sh
python3 scripts/fire-engine.py --check
"$HARNESS_FIREC" axioms crates/engine/src/main.fire --lib nanoharness_main
"$HARNESS_FIREC" axioms crates/engine/src/replay.fire --lib harness_replay_decision
"$HARNESS_FIREC" axioms crates/engine/src/turn.fire --lib nanoharness_turn
"$HARNESS_FIREC" axioms crates/engine/src/cli.fire --lib nanoharness_cli
scripts/heavy-build.sh cargo test --locked -p harness-engine --lib agent_terminal::tests::
scripts/heavy-build.sh cargo test --locked -p harness-engine --bin harness-engine --test fire_main --test fire_port --test fire_turn --test fire_cli --test journal_window --test local_first --test sandbox_auth
scripts/heavy-build.sh scripts/engine-size.sh build
unset HARNESS_FIREC
scripts/heavy-build.sh cargo test --locked -p harness-engine --bin harness-engine --test fire_main --test fire_port --test fire_turn --test fire_cli --test journal_window --test local_first --test sandbox_auth
```

The standalone rule suite can also run without Cargo or a Fire installation:

```sh
mkdir -p target/fire-lab
scripts/heavy-build.sh rustc --edition 2024 --test crates/engine/tests/fire_main.rs -o target/fire-lab/test-main
for i in $(seq 20); do target/fire-lab/test-main || exit 1; done
```

## Results on macOS arm64

All eight original lifecycle tests failed against the stub. The mutation pass caught 10 of 12 variants initially: four proof failures and six test failures. Truncating sequence or seen count to 32 bits survived until FM10, which caught both. Final: **12 tried, 12 caught, 0 surviving**. The host attack found the background updater was not observing agent PTYs. FM11 failed against that check; both update paths now share the same live check. FM11 and the expanded rule suite passed 20 consecutive runs.

The native and portable builds each passed the 32 selected integration tests. The optimized native build exchanged synthetic transcripts with the pre-port engine using `scripts/bench-engine-size.mjs --port-parity --repeat=10`, with identical entries after restart in both directions. This is a compatibility check, not a full session or transport port.

# Test plan: DO_NOT_TRACK and HARNESS_OFFLINE

`DO_NOT_TRACK` and `HARNESS_OFFLINE` (truthy when trimmed, case-insensitive
`1`, `true` or `yes`) stop product telemetry, crash uploads, telemetry IDs and
background network: update checks, adapter prewarm, and decorative fetches.
Product network a person asked for or signed in to (agent turns, sync,
sign-in, the review pane) is not blocked. With neither variable set, or set to
anything else, nothing changes. See [PRIVACY.md](../../PRIVACY.md).

One decision function per language, each run against
`protocol/privacy-killswitch.json`:

- Rust: `harness_proto::privacy::decide` (re-exported as
  `harness_engine::privacy`), plus `blocked_message` for user-started checks.
- Zig: `apps/nano/src/privacy.zig` `decide`, plus `updateChecksOff`.
- Swift: `PrivacyKillswitch.decide`.

Each language also pins its call sites: a source scan fails when a listed
background entry point stops consulting the decision, and (Rust) when a new
file builds an HTTP or WebSocket client without being gated or classified.
All data is synthetic.

| Id | Behaviour | Test | Status |
|---|---|---|---|
| PF-1 | The decision table (truthy values, `0`/`false` not set, both set, consent off) matches the shared vector | Rust `privacy::tests::killswitch_matches_protocol_vectors` (proto and engine); Zig `privacy killswitch matches protocol vectors`; Swift `ParityTests.testPrivacyKillswitchMatchesTheSharedVector` | pass (Rust, Zig, Swift) |
| PF-2 | No telemetry ID is written under `DO_NOT_TRACK` or opt-out | Rust `privacy::tests::do_not_track_does_not_write_a_telemetry_id_file`, `do_not_track_writes_no_telemetry_id_file`; Zig `DO_NOT_TRACK=1 does not write a telemetry ID file`; Swift `PerfOTLPTests.testDoNotTrackBlocksSharingAndSkipsAnInstallId` | pass (Rust, Zig, Swift) |
| PF-3 | Desktop responsiveness stats stay off under `DO_NOT_TRACK` though the user opted in | Zig `DO_NOT_TRACK=1 blocks desktop performance even when the user opted in` (fails on `main`) | pass |
| PF-4 | Same under `HARNESS_OFFLINE` | Zig `HARNESS_OFFLINE=1 blocks desktop performance even when the user opted in` (fails on `main`) | pass |
| PF-5 | Neither variable set (or set to `0` / `false`): opted-in stats run, opted-out stay off, as on `main` | Zig `neither privacy variable set: opted-in desktop performance runs as on main` | pass |
| PF-6 | Settings → Check for updates under a killswitch shows "Update checks are off because DO_NOT_TRACK is on." (or `HARNESS_OFFLINE`, which wins) instead of doing nothing; with neither set, no failure | Zig `DO_NOT_TRACK / HARNESS_OFFLINE: Check for updates says why instead of doing nothing` (fails on `main`) | pass |
| PF-7 | The engine updater (desktop engine, `update-daemon`, `harness update`) answers `CheckForUpdates` with the reason and never fetches; unset accepts the check | Zig `updates: DO_NOT_TRACK or HARNESS_OFFLINE fail a check with the reason and never fetch` | pass |
| PF-8 | MCP server logos are not fetched under either variable; unset fetches as on `main` | Zig `DO_NOT_TRACK / HARNESS_OFFLINE stop MCP server logo fetches; unset fetches as on main` | pass |
| PF-9 | The message names the variable, `HARNESS_OFFLINE` wins, and there is none by default | Rust `privacy::tests::blocked_message_names_the_variable_and_is_none_by_default`, `blocked_messages_name_the_variable`; Zig `update checks off message names the variable and is null by default` | pass |
| PF-10 | Every background entry point consults the killswitch: engine background services and release checker, agent update `start` and the recheck on watch, commit avatar lookup, `CheckForUpdates` / `CheckHarnessUpdates` messages, adapter prewarm, codedb and graff checks | Rust `privacy::tests::every_background_entry_point_consults_the_killswitch` | pass |
| PF-11 | Same in the desktop app: stats consent (frame and toggle), scheduled and clicked update checks, graff check, engine updater, daemon and CLI, logo fetches | Zig `privacy killswitch: every background network entry point consults it` | pass |
| PF-12 | A new HTTP or WebSocket client in `crates/engine`, `crates/harness` or `crates/sync` must be gated or listed as product network with a reason | Rust `privacy::tests::every_http_client_is_classified` | pass |
| PF-13 | iOS crash uploads stop under either variable even with the toggle on | Swift `CrashReportsTests.testDoNotTrackAndOfflineStopUploadsEvenWhenTheToggleIsOn` | pass |

## Mutation pass

Each mutant removes one flag check, alone; it was reverted before the next.
Desktop mutants ran the whole suite (`zig build test-build`, then
`./zig-out/bin/test`); engine mutants ran `cargo test --locked -p
harness-engine --lib privacy`.

| Mutant | Change | Result |
|---|---|---|
| M1 | `performance.zig` `reconcile` reads the toggle only (main's line) | killed: PF-3, PF-4, PF-11 |
| M2 | `view_updates.checkForUpdates` loses its killswitch block (main's body) | killed: PF-6, PF-11 |
| M3 | `view_settings_mcp.logoNetwork` drops `backgroundNetworkAllowed` | killed: PF-8, PF-11 |
| M4 | `updates_host.handle(.check)` drops the `network_block` refusal | killed: PF-7 |
| M5 | `Repos::history_avatar_urls` drops its gate | killed: PF-10 |
| M6 | `CheckHarnessUpdates` drops its blocked message | killed: PF-10 |

M2 and M4 first killed their tests by a panic (unwrapping a missing message
or reading the wrong union field), which stops the runner. Both tests now
fail with a named error instead, and `handle` was added to PF-11's list.

M1 and M2 are `main`'s code for those functions, so PF-3, PF-4 and PF-6 fail
on `main`.

## iOS

PF-1 (Swift), PF-2 (Swift) and PF-13 ran locally on an iOS 27.2 simulator:
`ParityTests`, `CrashReportsTests` and `PerfOTLPTests`, 51 passed, 0 failed.
No mutants were run on the Swift side.

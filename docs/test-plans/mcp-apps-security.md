# Test plan: MCP Apps host, Rust-side security fixes

Findings from the security review of PR #218 (`a39f9951`) that live in the
Rust crates: H1, M1 (Rust half), M3 (engine half), M4, M5, L1, the
server-identity confused deputy, and the review's missing Rust tests. The
desktop (Zig) half is tracked separately.

Every test below was first written against the PR head. "Failed on head"
says what that run showed; "guard" marks a test that already passed there
and pins behaviour the review found correct.

## Plan

| Id | The caller | Then | Layer | Test | Failed on head |
|---|---|---|---|---|---|
| H1-1 | A project `.mcp.json` sets `useCodegraffAuth` (or `auth:"codegraff"`), even for a CodeGraff URL | `mcp_app_auth_refused`; no key is attached | rule | `mcp_apps::tests::codegraff_key_is_never_attached_from_a_project_config` | yes: the key was attached |
| H1-2 | The user's config sets `useCodegraffAuth` for a lookalike, subdomain, other-port, http or userinfo origin | Refused (`mcp_app_auth_refused` / `mcp_app_url_refused`); only `https://gateway.codegraff.com` and `https://codegraff.com` get the key | rule | `mcp_apps::tests::codegraff_key_is_only_attached_to_allowlisted_codegraff_origins` | yes: `codegraff.com.evil.example` got the key |
| H1-3 | A user or project config with `useCodegraffAuth` points at a non-CodeGraff host, and the app is opened | The fetch fails and the server receives no request at all | end to end (loopback server) | `mcp_apps::tests::the_codegraff_key_never_goes_over_the_wire_to_a_non_allowlisted_host` | yes: the key went over the wire |
| H1-4 | A project redefines a user-level server name with another URL (or without one) | `mcp_app_server_shadowed`; same URL after normalization uses the user's entry | rule | `mcp_apps::tests::a_project_config_cannot_shadow_a_user_server_with_another_url` | yes: the project URL won |
| H1-5 | Signed out (no key, empty key, non-`cg_sk_` key) with an allowlisted URL | `mcp_app_signed_out` | rule | `mcp_apps::tests::codegraff_auth_still_fails_closed_when_signed_out` | guard |
| H1-6 | The config is edited (or shadowed) after the app loaded, then the app calls a tool; or a call names an unknown session or another server | `mcp_app_server_changed` / `mcp_app_server_shadowed` / `mcp_app_unknown_session`; the new URL receives nothing | end to end | `mcp_apps::tests::a_tool_call_after_the_server_url_changes_is_refused` | yes: the call followed the new URL |
| H1-7 | The URL stays but the auth decision flips | `mcp_app_server_changed`; URL compared normalized | rule | `mcp_apps::tests::a_changed_auth_decision_breaks_the_pin` | new API |
| H1-8 | More than 64 apps are opened | The least recently used session is dropped | rule | `mcp_apps::tests::app_sessions_are_bounded` | new API |
| R-1 | The server answers with a redirect | Not followed; the target receives nothing | end to end | `mcp_apps::tests::redirects_are_not_followed` | guard |
| R-2 | A config names non-loopback `http://` or another scheme | `mcp_app_url_refused` before any request | rule | `mcp_apps::tests::non_loopback_http_is_refused_before_any_request` | guard |
| M5-1 | The server streams a 256 MiB chunked body with no `Content-Length` | `mcp_app_response_too_large`, and the client stops reading near 8 MiB | end to end | `mcp_apps::tests::a_chunked_body_is_cut_off_at_the_cap` | yes: all 256 MiB were read |
| M3-1 | An app fires 8 tool calls at once | 4 run, 4 get `mcp_app_busy` and send nothing; slots free up afterwards | end to end | `mcp_apps::tests::app_tool_calls_beyond_the_in_flight_cap_are_refused` | yes: all 8 ran |
| M3-2 | An app calls faster than 8 per burst / 2 per second (synthetic clock) | `mcp_app_rate_limited`; per session; refill capped at the burst; busy refusals cost nothing | rule | `mcp_apps::tests::app_tool_calls_are_rate_limited_per_session` | new API |
| M1-1 | JSON 64 deep / 65 deep, 65,535 / 65,536 values, objects and arrays | Bounds hold exactly; a payload past them is dropped; a synced value past them is rejected whole | rule | `agent::generated_image_tests::mcp_app_json_is_bounded_in_depth_and_node_count` (proto) | new API |
| M1-2 | An app sends 65-deep, 300-deep or 65,536-value `arguments`; a server returns a 100-deep result | `mcp_app_arguments_rejected` with nothing sent; the result isn't passed on | end to end | `mcp_apps::tests::deeply_nested_app_json_is_refused_both_ways` | yes: deep arguments reached the server |
| M1-3 | A peer's doc holds an `mcpApp` 100 deep in `toolInput`, `toolResult` or an unknown field | Dropped on both read paths (`from_doc_part`, `salvage_part`) | rule | `schema::tests::a_deeply_nested_synced_mcp_app_is_dropped` (doc) | yes: it came through |
| CD-1 | A tool titled `mcp__evil__…` carries `_meta` naming `standardharness` | No app; agreeing or absent `_meta` keeps the app on the tool's own server | rule | `acp::normalize::tests::an_mcp_app_whose_meta_names_another_server_is_dropped` (adapters) | yes: the app was attributed to `standardharness` |
| CD-2 | An app event names a server other than its chip's recorded call (or the chip isn't an MCP call) | It doesn't fold onto the chip | rule | `parts::tests::an_mcp_app_folds_only_onto_a_chip_of_its_own_server` (doc) | yes: it folded |
| M4-1 | A finished MCP App tool folds onto its chip | The chip keeps identifiers only | rule | `parts::tests::an_mcp_app_chip_carries_no_tool_payloads` (doc) | yes: both payloads were copied in |
| M4-2 | A part with two maximum payloads is written, synced and read; an older peer's doc still carries payloads | Under 2 KiB and `MSG_INLINE_MAX`, no payload keys; payloads dropped on read | rule | `schema::tests::a_synced_mcp_app_part_carries_identifiers_only_under_the_inline_cap` (doc) | yes: 524,443 bytes |
| M4-3 | Parts are rendered for the doc | `render_parts` strips the app's payloads | rule | `sessions::tests::render_parts_keeps_mcp_app_identifiers_only` (engine) | guard for the policy seam |
| M4-4 | The app opens from a chip (`chatId` + `toolCallId`) | Payload read from this device's journal; another server's or resource's entry is `mcp_app_payload_mismatch`; missing is no payload | rule | `mcp_apps::tests::an_app_payload_is_read_from_the_local_journal_for_its_own_server_only` | new API |
| M4-5 | Fetch / call / list are sent over the agent-scoped or remote-relay surface with payload params | Refused before the inner service | rule | `rpc::context_usage_tests::mcp_app_payload_reads_stay_off_scoped_and_relay_surfaces` | guard |
| L1-1 | A transport error on a URL with a query token; an unreadable config | The app-facing text has no URL, query, host or path; the local detail keeps the path but not the token | rule | `mcp_apps::tests::app_facing_errors_carry_no_url_query_or_local_path` | yes: the URL and token were in the error |

## Mutation pass

Six mutants in `crates/engine/src/mcp_apps.rs`, each applied to the committed
code, run with `cargo test -p harness-engine --lib mcp_apps`, then reverted.
Tried 6, killed 6, surviving 0.

| # | Mutant | Killed by | Status |
|---|---|---|---|
| 1 | `is_codegraff_auth_origin` returns `true` for any `https` origin | `codegraff_key_is_only_attached_to_allowlisted_codegraff_origins` | killed |
| 2 | The project-scope refusal of `useCodegraffAuth` never fires (`&& false`) | `codegraff_key_is_never_attached_from_a_project_config` | killed |
| 3 | Shadowing ignores a differing URL (only a missing one refuses) | `a_project_config_cannot_shadow_a_user_server_with_another_url`, `a_tool_call_after_the_server_url_changes_is_refused` | killed |
| 4 | `check_pin` compares the URL only, not the auth decision | `a_changed_auth_decision_breaks_the_pin` | killed |
| 5 | In-flight cap off by one (`in_flight > MAX` for `>=`) | `app_tool_calls_beyond_the_in_flight_cap_are_refused`, `app_tool_calls_are_rate_limited_per_session` | killed |
| 6 | `find_app_payload` skips the tool call's own identity check | `an_app_payload_is_read_from_the_local_journal_for_its_own_server_only` | killed |

Note on mutant 1: the end-to-end wire test alone would not kill it, because
its loopback server is `http` and fails the scheme check first; the rule test
covers the origin list itself.

The new async tests were run 20 times from the built binary with no failure.

## Not covered here

- Per-tool user consent before an app calls a tool that isn't read-only (M3).
- Caching the MCP session and `tools/list` per open app (M3): each call still
  runs `initialize` and `tools/list`.
- Everything under `apps/nano/**`: M1's Zig parse/stringify guard, M2, M6,
  L2–L7, the shell's method filter, CSP placement, and wiring the new
  `appSessionId` / `chatId` / `toolCallId` contract (see
  [`docs/mcp-apps.md`](../mcp-apps.md#what-the-desktop-must-do)).
- Sending the key to an allowlisted CodeGraff origin end to end: tests can't
  reach those hosts, so the header is checked at resolution
  (`codegraff_key_is_only_attached_to_allowlisted_codegraff_origins`) and the
  wire is checked for non-allowlisted hosts.

## Commands

```bash
scripts/heavy-build.sh cargo test --locked -p harness-engine --lib mcp
scripts/heavy-build.sh cargo test --locked -p harness-proto -p harness-doc -p harness-adapters -p harness-rpc
```

# Shared app rules

Rules and copy the iOS app must keep live here as data. The SwiftUI app is the reference: each file's expected
values are what it does. Where the desktop client (`apps/nano`) or the engine applies the same rule, it runs its
own test against the same file, read from the repository at test time, so no side can drift without a test failing.

| File | What it pins | iOS runs it in | Desktop and engine run it in |
| --- | --- | --- | --- |
| `vectors/art-motion.json` | one-shot illustration frames and Reduce Motion | `ParityTests.swift` | `apps/nano/src/art_motion.zig` |
| `vectors/chat-arrival.json` | minimum opacity as a streamed word brightens, and no second fade when the same text arrives again | `ParityTests.swift` | `apps/nano/src/tests_ui_streaming_visibility.zig` |
| `vectors/image-gallery.json` | neighbours within one image group and the bounds for zoom, actual size and fit | `ParityTests+ImageGallery.swift` | `apps/nano/src/tests_image_zoom.zig` |
| `vectors/message-queue.json` | queue labels, one-line text, moves, host-action results, edit leases | `ParityTests.swift` | |
| `vectors/account-deletion.json` | every answer the edge can give and the exact message shown | `ParityTests.swift` | |
| `vectors/home-grouping.json` | project and device sections, the Pinned section | `ParityTests.swift` | |
| `ux-contract.json` | user-visible strings and the queue panel's layout numbers | `ParityTests.swift` | |
| `vectors/agent-readiness.json` | when an agent counts as brought in (Graff, Claude Code, OpenAI Codex on an online computer), and the download link | `ParityTests.swift` | |
| `vectors/run-errors.json` | provider problems, labels and buttons, the connection closure reports that iOS and desktop recognize, and the typed error classes with each label, summary and retry prompt | `ParityTests.swift` | `crates/proto/src/run_errors.rs` (provider problems and typed errors), `apps/nano/src/run_errors.zig` |
| `vectors/restart-notices.json` | which historical error parts are neutral update/restart recovery notices rather than failures | `TranscriptPresentationTests.swift` | `crates/doc/src/restart_note.rs`, `apps/nano/src/run_errors.zig` |
| `vectors/registry-projection.json` | which registry rows become devices, projects, sessions and pins, with their defaults and order | `ParityTests.swift` (through `WorkspaceStore`) | |
| `vectors/transcript-decode.json` | how a session doc's messages, parts and queue rows decode, and which ones are dropped | `ParityTests.swift` (through `SessionStore`) | |
| `vectors/cloud-sandbox.json` | how a cloud sandbox list reads: row titles, details and buttons, hourly rates, size choices, the running summary, and which size a create names (iOS uses the same rules for computer-relayed Settings and the phone's direct gateway path) | `ParityTests.swift` | `crates/engine/src/codegraff_auth/sandboxes.rs`, `apps/nano/src/parity_sandboxes.zig` |
| `vectors/chat-mode.json` | chat mode's auto tiers (order, names, the older-gateway stand-in), when a chat can start, the model a new chat starts on, and the cost and unavailable notes | `ParityTests.swift` | |
| `vectors/composer-stop.json` | how long the composer ignores Stop after a question panel gives way to it | `ParityTests.swift` | |
| `vectors/question-outcomes.json` | what the phone says about an answer or Cancel question it sent, from the host's status in the command ledger (waiting, answered, given back, closed), how the ledger is read, and what a settled question chip says | `ParityTests+HostOutcomes.swift` | `apps/nano/src/parity_host_outcomes.zig` (the desktop's wait, applied or reopen for each status) |
| `vectors/mcp-proposal-phone.json` | an agent's MCP server proposal on the phone: which questions are the proposal card, that the phone never answers one, the read-only card's words, and the host's outcome from the propose tool's result | `ParityTests+HostOutcomes.swift` | `apps/nano/src/parity_host_outcomes.zig` (which questions are the card) |
| `vectors/localhost-pages.json` | which addresses open on the phone as a page its computer renders, and the address that computer's browser opens | `ParityTests.swift` | `crates/engine/src/localhost_view/url_rule.rs` |
| `vectors/haptic-landings.json` | when a drag has landed on a snap target, a slot or a drop target, so a haptic plays once per landing | `ParityTests.swift` (unit cases the vector can't hold: `HapticLandingTests.swift`) | `apps/nano/src/tests_haptic_drags.zig` (the vendored nanoui rule) |
| `vectors/presence-rule.json` | what the phone may say about another device's presence, and when that can next change | `ParityTests.swift` | |
| `vectors/pairing-links.json` | desktop pairing links, valid host and invitation IDs, and malformed URLs | `ParityTests.swift` | `apps/nano/src/tests_ui_control_pairing.zig` |
| `vectors/remote-control-gate.json` | when a chat's composer closes because its host has Allow remote control off (#379): the `GetRemoteControl` replies the host sends and how the phone reads them, which answers are trusted and for how long, and the notice's copy | `ParityTests.swift` | `crates/rpc/src/remote_control.rs` (the host's replies and the settings words) |
| `vectors/relay-caller.json` | how a relay client names the device that sends a request (`relayDeviceId`), so a computer can approve a gated call instead of refusing it as unidentified (#418, #421, #422) | `ParityTests.swift` | `crates/rpc/src/remote_control.rs` (`stamp_relay_caller`, used by the engine's forward) |
| `vectors/attachment-refs.json` | how a prompt lists its attached images and files (#436): the headers, files-then-images order, which refs read as pictures and which as files, and the legacy forms both apps must still read | `ParityTests.swift` | `apps/nano/src/parity_attachment_refs.zig` |
| `perf-contract.json` | the operations the performance monitor times, their budgets, and the Performance page copy | `ParityTests.swift` | |
| `vectors/perf-stats.json` | the `harness.mobile.stats.v1` upload body (see [PERFORMANCE.md](PERFORMANCE.md)) | `ParityTests.swift` | |
| `vectors/theme-import.json` | what a VS Code theme import produces, byte for byte | | `apps/nano/src/theme_import.zig` |
| `vectors/transcription.json` | Parakeet transcription picker defaults, desktop route & marker rules, iOS host/action selection, catalog pin, and audio limits | `ParityTests.swift` | `crates/engine/src/dictation.rs`, `apps/nano/src/tests_dictation_local.zig` |
| `apps/ios/Harness/Theme/themes.json` | the iOS theme catalog | `ThemeStoreTests.swift` | |

`vectors/annotations.json` has no runner.

## Adding a rule

1. Add cases to a file in `vectors/`, working out the expected value from the iOS behavior.
2. Add the check to `ParityTests.swift` and run it: `xcodebuild test -only-testing:HarnessTests/ParityTests`.
3. If the desktop client or the engine applies the same rule, add a runner there too. Zig tests read the file
   through `@import("parity_options").vectors_dir` (see `apps/nano/src/parity_sandboxes.zig`) and run with
   `cd apps/nano && zig build test`; Rust tests read it by relative path (see
   `crates/engine/src/localhost_view/url_rule.rs`).

`parity.yml` runs `ParityTests` and `Chat2VectorTests` on a macOS runner. The Zig runners are part of
`zig build test`, and the Rust runners are ordinary unit tests in their crates.

A new piece of user-visible copy goes in `ux-contract.json`. The test checks that each string appears as a quoted
literal in the SwiftUI sources, which catches a reworded label.

## What this does not cover

It checks rules, copy and a few layout numbers. It does not compare pixels, animation, or how a screen feels, so
visual parity still needs eyes on each app. It also assumes a rule is reachable as a pure function or a model
call: behavior that only exists inside a view has to be pulled out before it can be pinned here.

### Illustration motion

The original Lottie files in `motion/` are transparent accents for the existing artwork.
`flight` follows the new chat plane, `welcome` complements setup and `recovery` calls
attention to a notice or the key. All three run once for 36 frames at 30 fps.
The last state is always the original picture. Reduce Motion skips playback.

After editing the compositions, run `python3 scripts/compile-art-motion.py`
and `python3 scripts/test-art-motion.py`. The compiler accepts solid polygons and
linear position, uniform scale and opacity keys at matching times. It writes
small constant tables so neither app loads a JSON player or decodes a video at runtime.

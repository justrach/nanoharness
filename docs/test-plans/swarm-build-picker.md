# Swarm setup and proposed changes

Use synthetic NanoUI data and the in-memory RPC sink. No model account is required.

| ID | Action | Expected | Layer | Test |
|---|---|---|---|---|
| BP-1 | Pick a model for two workers with no retries. Leave the default or explicitly select Review. | Only Start dispatches. Build reserves four runs including planning. Review discloses read-only access and reserves three. The lead keeps the selected model. | UI and wire | `completion swarm Build is the default and only Review omits the planning run` |
| BP-2 | Open a finished build and inspect its changes. | The two assignments are visible. Only after seeing the actual patch can the user apply it, sending exactly one action for the displayed swarm. | UI and wire | `completion swarm Build shows assigned tasks and requires preview before applying` |
| BP-3 | Open setup in both themes and choose Review. | All three model selection strategies remain available. The reviewer count and run limit stay visible. | UI | `completion swarm picker offers three modes and an explicit model for repeated reviewers` |
| BP-4 | Open setup from the composer and pick a model. Enter fullscreen and switch to Review. | The initial picker offers Build and Review. Review displays the custom reviewer slots. | Scene | `apps/nano/scenes/swarm.json` |
| BP-5 | Reopen an applied build or a build whose final check failed with a stale preview flag. | Neither state offers approval or sends an action. | UI and wire | `completion swarm a completed patch cannot be re-applied or approved before verification` |
| BP-6 | View an RTL patch with emoji at 370 × 510 and click Apply with the engine disconnected. | The text, offline explanation and button fit. Clicking sends no action. | UI and wire | `completion swarm a narrow patch preview keeps approval visible and refuses offline clicks` |
| BP-7 | Start a Build with two workers while older review chats exist. Open the proposal and toggle fullscreen. | Activity keeps the original chat, the monitor shows both assignments and the approval control appears only in the diff. | Scene | `apps/nano/scenes/swarm-build.json` |

## Mutation pass

The breaker grouped independent edits by test and restored the production source between groups.

| Change | Detection |
|---|---|
| Start in Review | BP-1 saw three runs on the default screen. |
| Replace the model's assignments with generic text | BP-2 missed the first specific assignment. |
| Send a run limit one below the displayed total | BP-1 rejected the launch payload. |
| Apply immediately on clicking Review changes | BP-2 failed to see the diff before approval. |
| Remove the already-applied guard | BP-5 found an active preview in place of the completed state. |
| Enable Apply while disconnected | BP-6 detected an unexpected action on the wire. |

All six mutations failed the intended checks. With the production source restored, all 44 filtered tests passed in each of 20 consecutive runs. This used `../../scripts/heavy-build.sh zig build test-build -Dtest-filter="completion swarm"` in `apps/nano`, followed by `zig-out/bin/test`. The disconnected preview test used a 370 × 510 window and a Hebrew patch containing emoji. These tests use synthetic replies.

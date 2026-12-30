# Swarm setup and proposed changes

Use synthetic NanoUI data and the in-memory RPC sink. No model account is required.

| ID | Action | Expected | Layer | Test |
|---|---|---|---|---|
| BP-1 | Pick a model for two workers with no retries. Leave the default or explicitly select Review. | Only Start dispatches. Build reserves four runs including planning. Review discloses read-only access and reserves three. The lead keeps the selected model. | UI and wire | `completion swarm Build is the default and only Review omits the planning run` |
| BP-2 | Open a finished build and inspect its changes. | The two assignments are visible. Only after seeing the actual patch can the user apply it, sending exactly one action for the displayed swarm. | UI and wire | `completion swarm Build shows assigned tasks and requires preview before applying` |
| BP-3 | Open setup in both themes and choose Review. | All three model selection strategies remain available. The reviewer count and run limit stay visible. | UI | `completion swarm picker offers three modes and an explicit model for repeated reviewers` |
| BP-4 | Open setup from the composer and pick a model. Enter fullscreen and switch to Review. | The initial picker offers Build and Review. Review displays the custom reviewer slots. | Scene | `apps/nano/scenes/swarm.json` |

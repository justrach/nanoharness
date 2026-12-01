# Owned ACP v2 child outcomes

This follow-up is based on the opt-in ACP v2 topic, not the stable adapter. All inputs below are synthetic.

| Boundary | Regression on the Preview topic | Required outcome |
|---|---|---|
| Wire | An initial or replayed idle snapshot emitted a completion with no child activity. | An owned child must be active before it can settle. Only end-turn means success. Failure, refusal, both limits, cancellation and unknown reasons cannot become success, even when the parent finishes. A second terminal report is ignored. |
| Persistence | Both a communication row linked before child failure and a row linked afterwards persisted `Done`. | Reopening the document shows `Failed` on both rows. |
| Read-only pane | A failed child could display `Ended`. | Opening and reopening the same child shows `Failed`; the parent draft is preserved. |

Run `cargo test -p harness-adapters --test acp preview_`, `cargo test -p harness-engine --test preview_child_outcomes`, and the Nano `ACP Preview` test filter. The wire and persistence regressions fail on the unmodified topic tip. Mutation checks caught success substituted for failure, unknown or either limit, and success written only to a late link. Scene `apps/nano/scenes/acp-v2-preview-child-failed.json` exercises the pane without a provider or a native foreground window.

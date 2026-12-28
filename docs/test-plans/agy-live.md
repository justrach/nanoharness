# Antigravity live corrections

Run `scripts/heavy-build.sh cargo test --locked -p harness-adapters --test acp agy_live`.

| ID | Action | Expected | Layer | Test |
| --- | --- | --- | --- | --- |
| AL-1 | Correct an active 1.5.0 turn. The correction RPC resolves first. | Same session receives a second prompt before the first finishes. One boundary before the revised answer, one completion, no cancellation. | ACP stdio | `correction_can_finish_first` |
| AL-2 | Correct a 1.5.32 turn. The original RPC resolves first. | The agent can request a client response between the two replies. No early completion, lost text or duplicate submission. | ACP stdio | `original_can_finish_first` |
| AL-3 | Correct a 1.4.99 turn or a peer with absent or malformed version. | The first turn finishes before a queued second turn starts. | ACP stdio | `older_or_unidentified_agents_still_queue` |
| AL-4 | Correct a 1.5.32 peer offering explicit steering. | One extension call takes precedence. No second prompt and no late boundary after completion. | ACP stdio | `advertised_extension_takes_priority` |

The synthetic peer withholds its original response until it gets a correction on supported versions. The legacy peer uses a form as a barrier so the adapter has consumed the correction before it can complete the original turn. A timeout only bounds a hung test. No account or model is involved.

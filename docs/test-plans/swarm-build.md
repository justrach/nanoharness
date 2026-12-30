# Model-led swarm builds

The synthetic Graff harness writes one tracked color and one new color in a temporary repository. No user workspaces, credentials or network services are involved.

| Id | Caller | Expected result | Layer | Test |
|---|---|---|---|---|
| SB-1 | Select Build for two workers with three runs, then four. Compare Review and restore the build. | Reject the short budget. Review still starts two readers. Build reserves the lead twice, starts only the planner, rejects premature approval and restores paused. | Launch RPC and recovery | `swarm_build_reserves_the_lead_and_preserves_review` |
| SB-2 | The lead requests only one assignment for two workers. | Show a planner error and launch nobody else. | Host and synthetic harness | `swarm_build_rejects_a_partial_plan_before_any_worker_launch` |
| SB-3 | The lead assigns one edit and one read-only audit with global full access enabled. | Only the editor gets workspace writes. The auditor receives the lead's assignment. | Host and synthetic harness | `swarm_build_obeys_the_leads_read_only_assignment` |
| SB-4 | Two workers change different files. Inspect the proposal, try stale approval, then approve the current build. | The lead reads only, each writer gets a separate checkout, both reports reach verification, and only explicit approval changes the original files. | Git, sessions and approval RPC | `swarm_build_combines_isolated_writes_only_on_explicit_apply` |
| SB-5 | A read-only device receives an edit assignment, or the device changes to read-only after a proposal is ready. Allow workspace writes, approve it once and restore its old bytes before a second approval. | No writes before approval or under read-only access. Duplicate approval fails even on a clean base. | Host, settings and Git | `swarm_build_read_only_preference_overrides_plans_and_approval` |
| SB-6 | Finish verification beside an unrelated folder in the checkout directory. | Both detached editors and the verifier are removed. The project and unrelated folder remain intact. | Sessions and Git | `swarm_build_verification_releases_only_owned_checkouts` |

Run with `scripts/heavy-build.sh cargo test -p harness-engine --lib swarm_build_`.

## Mutation and failure checks

Four mutations were tried one at a time in the test binary. Two survived the first pass. After adding SB-5 and SB-6, all four failed the indicated tests.

| Mutation | First pass | Final test |
|---|---|---|
| Accept a partial plan | Caught | SB-2 |
| Bypass the supervisor's read-only preference check | Survived | SB-5 |
| Omit the current swarm ID check on approval | Caught | SB-4 |
| Skip post-verification worktree cleanup | Survived | SB-6 |

The approval tests run the real supervisor against a synthetic harness. They verify the read-only preference at planning time and a permission change between verification and application. No external model runs or live checkout edits are needed.

After restoration, the 26 tests matched by `swarm::` passed 20 consecutive runs on macOS arm64.

# Model-led swarm builds

The synthetic Graff harness writes one tracked color and one new color in a temporary repository. No user workspaces, credentials or network services are involved.

| Id | Caller | Expected result | Layer | Test |
|---|---|---|---|---|
| SB-1 | Select Build for two workers with three runs, then four. Compare Review and restore the build. | Reject the short budget. Review still starts two readers. Build reserves the lead twice, starts only the planner, rejects premature approval and restores paused. | Launch RPC and recovery | `swarm_build_reserves_the_lead_and_preserves_review` |
| SB-2 | The lead requests only one assignment for two workers. | Show a planner error and launch nobody else. | Host and synthetic harness | `swarm_build_rejects_a_partial_plan_before_any_worker_launch` |
| SB-3 | The lead assigns one edit and one read-only audit with global full access enabled. | Only the editor gets workspace writes. The auditor receives the lead's assignment. | Host and synthetic harness | `swarm_build_obeys_the_leads_read_only_assignment` |
| SB-4 | Two workers change different files. Inspect the proposal, try stale approval, then approve the current build. | The lead reads only, each writer gets a separate checkout, both reports reach verification, and only explicit approval changes the original files. | Git, sessions and approval RPC | `swarm_build_combines_isolated_writes_only_on_explicit_apply` |

Run with `scripts/heavy-build.sh cargo test -p harness-engine --lib swarm_build_`.

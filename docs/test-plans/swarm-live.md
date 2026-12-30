# Isolated Build sessions

A real Graff session saved its effort selection into the project during planning. This made the clean checkout fail before the first worker started. The tests use temporary Git repositories and a synthetic harness that writes the same settings file.

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| SL-1 | Each agent saves its effort before reading a prompt. The plan calls for an edit and an audit. | All four runs finish in distinct temporary checkouts. Their settings stay out of the diff and the project. All four checkouts are released. | Host and Git | `swarm_build_effort_settings_stay_in_private_checkouts` |
| SL-2 | Change a file while the lead is planning, with or without committing it. | The host rejects the stale plan before assigning work and preserves the change. | Host and Git | `swarm_build_refuses_project_changes_during_planning` |
| SL-3 | A worker saves a tracked or untracked effort setting alongside two new project files. | Collection skips only the root agent settings path and keeps both new files. | Git | `swarm_checkout_omits_only_agent_effort_settings` |
| SL-4 | Reject a partial plan or complete a plan with two editors. | The planner checkout is released in either case. Unrelated directories remain. | Host and Git | `swarm_build_rejects_a_partial_plan_before_any_worker_launch`, `swarm_build_verification_releases_only_owned_checkouts` |

## Mutation checks

Five changes were enabled one at a time in a test build. All five failed their target tests on the first pass.

| Change | Test | Observed failure |
|---|---|---|
| Plan in the original project | SL-1 | Saving effort made the project dirty before assignment. |
| Send a read-only worker to the project | SL-1 | Its working directory matched the original project. |
| Accept a new clean HEAD after planning | SL-2 | A stale plan completed. |
| Collect the agent settings file | SL-3 | The patch included an untracked settings file. |
| Skip cleanup after rejecting a plan | SL-4 | The planner checkout remained on disk. |

An additional Git check confirmed that the settings exclusion preserved six other paths, including a nested settings file, a similarly named backup and names containing right-to-left text, Unicode or a newline.

With the mutations disabled, all 29 swarm tests passed and the five cases in this plan passed 20 consecutive runs. The temporary changes were removed.

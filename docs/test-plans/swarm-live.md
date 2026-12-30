# Isolated Build sessions

A real Graff session saved its effort selection into the project during planning. This made the clean checkout fail before the first worker started. The tests use temporary Git repositories and a synthetic harness that writes the same settings file.

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| SL-1 | Each agent saves its effort before reading a prompt. The plan calls for an edit and an audit. | All four runs finish in distinct temporary checkouts. Their settings stay out of the diff and the project. All four checkouts are released. | Host and Git | `swarm_build_effort_settings_stay_in_private_checkouts` |
| SL-2 | Change a file while the lead is planning, with or without committing it. | The host rejects the stale plan before assigning work and preserves the change. | Host and Git | `swarm_build_refuses_project_changes_during_planning` |
| SL-3 | A worker saves a tracked or untracked effort setting alongside two new project files. | Collection skips only the root agent settings path and keeps both new files. | Git | `swarm_checkout_omits_only_agent_effort_settings` |
| SL-4 | Reject a partial plan or complete a plan with two editors. | The planner checkout is released in either case. Unrelated directories remain. | Host and Git | `swarm_build_rejects_a_partial_plan_before_any_worker_launch`, `swarm_build_verification_releases_only_owned_checkouts` |

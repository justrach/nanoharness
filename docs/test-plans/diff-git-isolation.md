# Test plan: Git diff subprocess isolation

| Id | The caller | Then | Layer | Test |
|---|---|---|---|---|
| DGI-1 | Constructs a Git diff command | The command explicitly removes the inherited repository, index, object store, config, namespace, and pathspec overrides guarded by `git_actions.rs`; it sets `GIT_TERMINAL_PROMPT=0` and `GCM_INTERACTIVE=never` | engine command configuration | `diff_git_isolation` |

The test inspects the command builder without running Git or changing the
parent environment. It does not verify production call-site wiring (capture,
discard, reverse apply, and turn snapshots) or child cleanup on drop.

```bash
scripts/heavy-build.sh cargo test -q -p harness-engine --lib diff_git_isolation
```

## Breaker mutation review

Baseline: the command above passed its one test.

| Mutation | Result | Evidence |
|---|---|---|
| Remove `GIT_DIR` from the environment-removal list | Killed | `diff_sync::diff_git_isolation` failed: `GIT_DIR must be explicitly removed`. |

One mutant tried, one killed, none surviving. The temporary mutation was undone.
This command-builder check does not establish subprocess call-site coverage.

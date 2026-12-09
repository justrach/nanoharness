# GitHub credential diagnostics (NanoHarness #377)

## Diagnosis at `72c4ea04`

The [current issue](https://github.com/justrach/nanoharness/issues/377) is about
GitHub credentials. The older commit with `(#377)` in its subject concerns a
different feature. The current issue has no comments or linked work in its
public timeline; searches for the error and credential/`gh api` reports did
not find a matching fix PR.

- `Repos::history_avatar_urls` selects nonempty `GITHUB_TOKEN` before
  `GH_TOKEN` for the commit-avatar REST request to `api.github.com`. With
  neither, it makes the request anonymously. It folds failed status codes
  into missing metadata and keeps existing cached avatars, if any. This is a
  background decoration, not a permission check or the GitHub pane's API.
- `GitHubCli` in `source_control.rs` sets `GH_PROMPT_DISABLED=1` but does not
  clear the ambient env. `SystemProcessRunner` and `login_shell_command`
  overlay variables and PATH; they do not isolate `gh` from the engine's
  `GH_TOKEN` and `GITHUB_TOKEN`. For `github.com`, the
  [GitHub CLI docs](https://cli.github.com/manual/gh_help_environment) say
  `GH_TOKEN` comes first and the ambient selection overrides stored auth.
  The default-branch lookup can quietly leave the branch unknown; the PR
  lookup classifies a provider error but does not name the credential source.
- The read-only GitHub pane uses `BROWSE_CHECKOUT_GITHUB`, not the avatar
  request. Its bridge (`github_repository.rs`) invokes a fixed `gh api`
  GET against `github.com`, including for a validated linked target. A failed
  process is classified from stderr; `Resource not accessible by integration`
  currently becomes `GitHub request failed` through the RPC error boundary,
  not an empty page. The checkout identity is rechecked before returning even
  a provider error.

Those facts explain how one host process with both variables can use two
different ambient credentials. They do **not** reproduce the reporter's
headless CLI results (a Git helper working while `gh auth status` reports
signed out; `.permissions` disagreeing with outcomes of writes; a
cross-repo token being denied), or show that any particular user saw those
results in the app. Git transport credentials and the CLI's auth store are
separate paths. No personal history, live GitHub auth, or remote write is
needed for the tests below.

## Expected policy

For a `github.com` operation, pick the same nonempty ambient override as
`gh`: `GH_TOKEN` before `GITHUB_TOKEN`. Label the selected source, not the
secret. With neither override, the CLI may use its own configured login;
keep direct avatar HTTP anonymous rather than extracting that login's token
for background work. Do not reuse the public-host token policy for an
Enterprise host. Do not try the other env token, a stored login, or a Git
helper when a request is denied. A more privileged credential succeeding
would not make such an automatic switch safe.

Diagnose from the real target operation or a narrowly scoped read, never a
write probe or `.permissions` inference. A read's success says nothing about
write permission. A recognizable access denial with a selected token means
only that the requested GitHub operation was denied for that target; it does
not by itself say that the token belongs to another repo, that an installation
lacks a particular permission, or that the CLI is signed out. Do not assume an
ambiguous `404` proves a repo exists or that an arbitrary `403` is a permission
error. Preserve explicit authentication failures and rate limits as distinct
classes. Use safe source labels and validated repo identities, never raw
headers, token strings, CLI stderr, or provider bodies. Keep best-effort
avatars/default-branch enrichment nonblocking; a bounded, redacted diagnostic
can describe their failures without turning them into hard UI errors.

## Regressions

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| GHCD-1 | Enriches a history page with both ambient token variables set (also tests absent, empty and single values) | The direct commit-avatar request uses `gh`'s precedence, sends exactly one selected bearer, or is anonymous when neither nonempty override exists | Engine / synthetic HTTP request (built only, never sent) | `github_credential_diagnostics_avatar_bearer_matches_gh_precedence` |
| GHCD-2 | Browses a linked repo with both overrides set and fake `gh api --include` returns a recognizable HTTP 403 integration denial | Return a safe access diagnostic with the linked `owner/repo` and `GH_TOKEN` source; no secrets, provider text, guessed scope, false signed-out message, write, or credential fallback | Engine / fake CLI + HTTP response to RPC | `github_credential_diagnostics_bridge_names_selected_source_on_access_denial` |
| GHCD-3 | Receives a failed `gh api --include` response with a known denial, bare 403, 404, truncated body, 401, or 429 | Classify explicit 403 denials only; preserve distinct authentication and rate-limit failures, and keep ambiguous failures generic | Engine / synthetic HTTP response | `github_credential_diagnostics_distinguishes_denial_from_other_failures` |
| GHCD-4 | Receives an explicit denial whose first stderr line contains a private non-ASCII marker | The RPC diagnostic omits that first-line detail, not just the later lines and the HTTP body | Engine / fake CLI + HTTP response to RPC | `github_credential_diagnostics_bridge_names_selected_source_on_access_denial` |
| GHCD-5 | Is denied a read on a linked repository | The diagnostic does not infer that write permission is required or make a claim about write access | Engine / fake CLI + HTTP response to RPC | `github_credential_diagnostics_bridge_names_selected_source_on_access_denial` |

```sh
scripts/heavy-build.sh cargo test --offline --locked -p harness-engine --lib github_credential_diagnostics
```

Baseline plus the behavior-preserving request-builder seam: both tests run
and fail. GHCD-1 fails only in the last case, with both variables present.
GHCD-2 reaches the RPC boundary but finds `GitHub request failed` instead of
a credential-source diagnostic. The baseline sends no real requests.

The implementation still needs to preserve the existing checkout identity
fences, privacy gates and no-prompt behavior. This plan doesn't prescribe new
UI, a new login flow, background diagnostic delivery, or a change to Git
transport; those were not reproduced or tested here.

## Breaker results at `a4bd59cd`

The original focused suite passed (3/3). Seven mutations were run separately
and reversed after each run. Five failed the original suite; two survived and
were killed after strengthening the bridge regression (GHCD-4 and GHCD-5).

| Temporary mutation | Original tests | Evidence |
|---|---|---|
| Prefer `GITHUB_TOKEN` to `GH_TOKEN` | Killed | GHCD-1 rejected the bearer; GHCD-2 rejected the source label. |
| Retry the denied GET with the shadowed token | Killed | GHCD-2's fake runner rejected an unexpected subprocess after the extra GET shifted its response queue. |
| Append all of `gh` stderr to the access diagnostic | Killed | GHCD-2 caught disclosure of fixture data. |
| Append just the first line of stderr | Survived | GHCD-4 marked that line as private; rerunning the mutant failed the redaction assertion. |
| Treat a generic HTTP 403 as access denied | Killed | GHCD-3 expected a generic command failure. |
| Treat HTTP 404 as access denied | Killed | GHCD-3 expected a generic command failure. |
| Claim write permission is required after a denied GET | Survived | GHCD-5 rejected the unsupported write-permission explanation on the rerun. |

After reversing the mutants, the focused suite passed 3/3, the strengthened
bridge test passed 20/20 isolated runs, and the following adjacent suite passed
26/26 (repository browser, provider classification, default-branch failure and
loopback avatar cache):

```sh
scripts/heavy-build.sh cargo test --offline --locked -p harness-engine --lib -- \
  github_repository::tests:: \
  source_control::tests::github_cli_uses_exact_arguments_and_checkout_cwd \
  source_control::tests::authentication_failure_is_classified_without_exposing_stderr \
  source_control::tests::rate_limit_failure_is_classified \
  source_control::tests::generic_github_failure_is_classified_without_exposing_stderr \
  source_control::tests::provider_default_branch_failure_keeps_the_terminal_pull_request \
  repos::tests::github_avatar_downloads_once_into_the_local_cache
```

No real credentials or live GitHub requests were used. This pass did not
exercise real `gh` logins, Git credential helpers, remote writes or app UI.

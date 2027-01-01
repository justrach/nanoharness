# Coding Plan UI

Desktop Coding Plan surfaces behind `HARNESS_CODING_PLAN` / `view.coding_plan.ui`
(off by default). Live remaining comes from `GET /v1/coding-plan` (zigrepper
PR 645). Waitlist is `POST /v1/coding-plan/waitlist`, which is not on the
gateway yet: a 404 is not treated as a join.

These tests use synthetic gateway JSON, made-up chat titles, and the desktop
Tester. They never read a person's CodeGraff data.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CP-1 | Env is empty, `0`, `false`, or `off` | The flag is off | rule | `coding plan flag is off unless env or view pin says so` |
| CP-2 | Catalog ids and context | 0.1× / 0.08× / 1× / 6.7×, 1M / 512k / 1M / 1M. No $400 or list price | rule | `coding plan catalog context and rates match the gateway, never a wholesale cost` |
| CP-3 | Parses an active `CodingPlanResponse` at 2027-01-01 | 73% remaining, 24 days to 2027-01-25, per-model remaining | rule | `coding plan parse gateway remaining_percent and period_end` |
| CP-4 | Parses `{active:false, plan:null}` | No remaining percent | rule | `coding plan inactive gateway is not a fake remaining percent` |
| CP-5 | Optional `waitlist: true` on an inactive reply | Waitlist is set, plan is not active | rule | `coding plan waitlist field on the gateway is optional` |
| CP-6 | Flag off, picker and Settings › Usage | No Coding Plan section, waitlist, or 73% left | UI tree | `coding plan flag off leaves picker and usage unchanged` |
| CP-7 | Flag on, active plan, Settings › Accounts | Remaining %, 24 days, four rates, In use. No wholesale, no credits line | UI tree | `coding plan active shows remaining and four rates, never wholesale` |
| CP-8 | Flag on, active plan, catalog 128k on purpose | Picker overlays 1M / 512k. No 128k | UI tree | `coding plan models show catalog context, not a 128k default` |
| CP-9 | Flag on, active plan, Settings › Usage | One remaining number, days, no wholesale | UI tree | `coding plan usage page is one shared pool from gateway remaining` |
| CP-10 | Signed-in, flag on, inactive plan | Picker and Usage say **Coding Plan · Join waitlist**. No subscribe upsell | UI tree | `coding plan signed-in user without the plan sees join waitlist, not a subscribe upsell` |
| CP-11 | Clicks Join waitlist; engine returns `{ok:true}` | Copy becomes **You're on the waitlist** | UI tree | `coding plan waitlist join from a successful reply shows you're on the waitlist` |
| CP-12 | Clicks Join waitlist; engine returns `$err` 404 | Join waitlist stays. Not treated as joined | failure | `coding plan waitlist 404 is not treated as a join` |
| CP-13 | Flag on, signed out | No waitlist copy | refusal | `coding plan signed out never shows the waitlist even with the flag on` |
| CP-14 | Engine `GET /v1/coding-plan` while signed in | Remaining percent from the gateway, no key in the reply | Rust wire | `coding_plan_reads_the_signed_in_accounts_summary` |
| CP-15 | Engine `POST /v1/coding-plan/waitlist` with `{join:true}` | Bearer and join body recorded | Rust wire | `coding_plan_waitlist_posts_join` |
| CP-16 | Offscreen picker (active / waitlist), popover, Usage, Accounts | Scene `expect` and full-window snaps | End to end | `apps/nano/scenes/coding-plan-*.json` |

Run CP-1–CP-13 from `apps/nano`, CP-14–CP-15 at the repository root:

```sh
cd apps/nano
../../scripts/heavy-build.sh zig build test -Dtest-filter='coding plan'
../../scripts/heavy-build.sh zig build snap -- scenes/coding-plan-picker-dark.json /tmp/coding-plan
scripts/heavy-build.sh cargo test --locked -p harness-engine --lib coding_plan
```

## Mutation results

This change was built in one worktree (test plan, tests, and implementation
together). A later breaker pass should try: dropping the flag so waitlist
shows by default; treating waitlist 404 as joined; showing 128k instead of
catalog overlay; inventing 73% when the gateway is inactive.

## TODOs

- `POST /v1/coding-plan/waitlist` is not in zigrepper PR 645. The client
  calls it; a 404 is an error, not a join.
- Used-share bar: the gateway sends `estimated_tokens_remaining.by_model`,
  not used-by-model. The UI lists rates and remaining estimates.
- Waitlist membership is kept in session state after a successful POST.
  Persist it on the gateway once the waitlist route exists.

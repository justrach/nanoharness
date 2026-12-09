# Test plan: Settings › Accounts by agent

Settings › Accounts is regrouped so each sign-in sits under the agent that
uses it, and every row says what is true. The owner approved the design
below; this plan pins it. It is built by three agents (test author,
implementer, breaker) as `docs/agent-driven-tests.md` describes; this is the
test author's commit: the plan, failing tests and stubs, no behaviour.

## What the code does today (verified on `ab3df263`)

- **ChatGPT sits apart from graff.** `view_settings_accounts.zig` `page`
  draws `graff.chatgpt` (its own "ChatGPT" group) and then
  `graff.providers` ("graff providers"), which skips `chatgpt-new` and its
  `codex` alias (`view_settings_accounts_graff.zig`). The sign-in is graff's
  own record, `<home>/.graff/credentials/chatgpt-new.json`
  (`graff_logins::credential_path`), not the Codex CLI's login
  (`accounts::graffActiveAccount` never reads Codex's for that route).
- **A ready ChatGPT row offers a primary "Continue with ChatGPT"** that only
  signs in again: `graffRow` picks that label for `chatgpt-new` in every
  state and always draws `rows.primary`.
- **Every signed-in graff row shows a solid "Sign in again"** and a trash
  icon (`graffRow`: `label` is "Sign in again" whenever `signed_in`), with a
  "Signed in" chip beside the plan chip.
- **Claude Agent is a marker, not a sign-in.** Its "credential" is
  `<home>/.graff/credentials/claude-agent.json`, graff's note of the choice
  (`credential_path`); its account comes from that note or Claude Code's
  `~/.claude.json` `oauthAccount` (`claude_agent_meta`). The row says
  "Signed in as …" with a trash icon, and the trash calls
  `SignOutGraffLogin claude-agent`, which deletes the note
  (`graff_logins::sign_out`), not any sign-in. The account it names is the
  note's first, so after switching Claude Code accounts it can name the old
  one.
- **The Anthropic Console's trash signs the Anthropic CLI out.** Its
  credential path is the Anthropic CLI's own profile file
  (`anthropic_credentials_path`: `ANTHROPIC_CONFIG_DIR`, else
  `$XDG_CONFIG_HOME/anthropic` or `~/.config/anthropic`, then
  `credentials/<profile>.json`), and sign out removes that file. Nothing
  says so.
- **Nothing can tell an expired sign-in.** Signed in is the credential
  file's presence (`list_with_claude_config`); the usage probes in
  `graff_usage.rs` turn every failure into `None` (`.ok()?`,
  `.error_for_status().ok()?`, `_ => UsageSnapshot::default()`), so a 401
  and a timeout look the same: no meters.
- **Found while checking (AB-E7):** the listing also counts graff's older
  Console file, `<home>/.anthropic/credentials/graff-oauth.json`
  (`existing_credential_path`), but `sign_out` removes only the CLI profile
  file and reports success when it is missing. With only the older file
  present, Sign out says it worked and the row stays signed in.
- **Found while checking:** a second click on a graff row's trash while its
  sign out is in flight sends a second `SignOutGraffLogin` (`graffRow` has
  no busy guard; `accountRow` has one).
- **Today's other words.** The Codex and Cursor empty lines use em dashes
  (`accounts.emptyCopy`); a failed sign out is a page-wide "Sign out failed:
  <why>" that doesn't name the provider (`onSignOutGraff`).

The copy here is the desktop client's alone. The iOS app has a Usage page,
not this list (no `ListGraffLogins` call in `apps/ios`), and
`apps/parity/` and `protocol/desktop/` carry none of these words, so no
shared vector is needed. The engine adds two fields to the listing
(`needsSignIn`, `checkError`), which only this page reads.

## The design pinned

- Subtitle: "Each sign-in is listed under the agent that uses it."
- Groups in order: **CodeGraff** (unchanged); **graff**, caption "graff
  runs models on these. No other agent uses them.", holding ChatGPT, Claude
  Agent, Anthropic Console, xAI, Kimi, Z.AI and then any other provider in
  the listing's order; **Claude Code**, caption "Used by Claude Code, and by
  graff's Claude Agent." (the second clause only while Claude Agent is on,
  else "Used by Claude Code."); **Codex**, "Used by Codex. Separate from
  graff's ChatGPT sign-in."; **Cursor**, "Used by Cursor.". A later agent
  adds a `Group` member; none is added. A group shows when its agent is
  enabled on the selected device or has a login there; CodeGraff always.
- Row states and controls (graff rows):

  | State | Status line | Primary | Quiet, in words |
  |---|---|---|---|
  | Not signed in | Not signed in | Sign in (ChatGPT: Continue with ChatGPT) | |
  | Signed in | Signed in as \<who\> (· org · $ prepaid), or Signed in on this device / on \<device\> | none | Sign out (ChatGPT: Manage usage, Sign out) |
  | Sign-in expired | Sign-in expired | Sign in again (ChatGPT: Continue with ChatGPT) | Sign out |
  | Plan off (ChatGPT) | Signed in as \<who\> · plan usage is off | Continue with ChatGPT | Use an API key, Sign out |
  | Couldn't check | Couldn't check: \<why\> | none | Sign out |

  Claude Agent: on, "Uses your Claude Code sign-in (\<who\>)", quiet Turn
  off; off, "Off · lets graff run Claude on your Claude Code plan", primary
  Turn on; on with Claude Code signed out, "Claude Code isn't signed in",
  primary "Sign in to Claude Code" (the existing `StartAgentLogin graff
  claude-agent` flow, which signs Claude Code in and then turns it on) and
  quiet Turn off. The Anthropic Console's Sign out asks first with "Also
  signs the Anthropic CLI out on this device.". The only chip on a graff row
  is the plan; the tool rows' "Active" chip reads "In use". The trash icon
  goes everywhere; the tool rows' Forget becomes a quiet "Forget".
- Engine: `GraffLoginProvider.needs_sign_in` (`needsSignIn`), set when a
  usage or status probe is refused with 401, cleared by a successful probe
  or a new sign-in (the credential's stamp changes), never set by a timeout
  or network failure, which set `check_error` (`checkError`) instead.
  Classified by HTTP status alone.

## Stubs committed with the tests

Each compiles and returns a wrong answer; the implementer replaces it.

| Stub | Where | Returns now |
|---|---|---|
| `groupOf`, `signInState`, `controls`, `accountControls`, `controlName`, `statusLine`, `claudeCodeSignedIn`, `claudeAgentWho`, `caption`, `hasLogin`, `groupShown`, `signOutWarning`; types `Group`, `Origin`, `SignInState`, `Controls`, `StatusContext` | `apps/nano/src/accounts.zig` | `.codegraff`, `.not_signed_in`, no controls, the bare label, `""`, `true`, `null`, `null`, `false`, `true`, `null` |
| `GraffLogin.needs_sign_in`, `.check_error` (fields only; `parseGraffLogins` doesn't read them yet) | `accounts.zig` | defaults |
| `setAgents(a, ListHarnesses reply)`: the selected device's agents, for which groups show | `view_settings_accounts.zig` | keeps nothing |
| `ProbeOutcome`, `SignInCheck`, `sign_in_check`, `SignInChecks::{record, shown}` | `crates/engine/src/graff_usage.rs` | `NotChecked`; records nothing; `(false, None)` |
| `GraffLoginProvider.needs_sign_in`, `.check_error` (fields, serde names `needsSignIn`, `checkError`, skipped when false or none) | `crates/proto/src/entities.rs` | never set |

`setAgents` is how tests feed the agent list; the page itself should ask
`ListHarnesses` with `targetDeviceId` (the scenes answer it), since
`a.harnesses` is this device's only.

## Plan

Layers: **rule** (pure function tables, `accounts.zig`), **engine** (Rust,
fakes and temporary directories), **UI tree** (`tests_ui_accounts_by_agent.zig`
and `tests_ui.zig`, nanoui's Tester), **scene** (`zig build snap`).

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AB-R1 | A row comes from graff's listing (any id, `codex` and unknown ones included) or an agent's accounts | graff's are all under graff; `claude`/`claude-code` under Claude Code; `codex`, `cursor` under theirs; an agent without a group, none; groups in the order CodeGraff, graff, Claude Code, Codex, Cursor | rule | `accounts by agent: groupOf puts every graff sign-in under graff and each tool's under its agent` |
| AB-R2 | The page decides which groups show | CodeGraff always; another when enabled, or with a login there; unknown agent list shows it | rule | `accounts by agent: a group shows when its agent is enabled or has a login there`, `accounts by agent: what counts as a login for a group` |
| AB-R3 | A graff row is in each state | the table above: no primary while signed in or couldn't check; Sign in again only when expired | rule | `accounts by agent: controls for every provider and state` |
| AB-R4 | A graff row's line is drawn | the status lines above, org and prepaid kept, "on Build box" for another device | rule | `accounts by agent: every row's status line says what is true` |
| AB-R5 | Claude Agent is on, off, or on with Claude Code signed out | Turn off / Turn on / Sign in to Claude Code with Turn off; it names the Claude Code account in use | rule | `accounts by agent: signInState over every listing state`, `accounts by agent: Claude Agent names the Claude Code account in use` |
| AB-R6 | The Console's Sign out | asks first; "Also signs the Anthropic CLI out on this device." (another device by name); no other provider warns | rule | `accounts by agent: the Console's sign out says it also signs the Anthropic CLI out` |
| AB-R7 | A row whose check said nothing | `couldnt_check`, only a quiet Sign out (Turn off) | rule | `accounts by agent: signInState over every listing state`, `accounts by agent: controls for every provider and state` |
| AB-R8 | Each group's caption | the four captions; Claude Code's second clause only while Claude Agent is on; CodeGraff none; no em dash | rule | `accounts by agent: each group's caption` |
| AB-R9 | A tool account in use, switchable, or saved only | nothing / Switch and Forget / Forget, in words | rule | `accounts by agent: a tool account offers Switch and Forget in words, nothing while in use` |
| AB-R10 | Assistive technology reads a control | "Sign out of xAI", "Sign in to Kimi", "Turn off Claude Agent", "Forget bea@example.test", "Manage ChatGPT usage", … | rule | `accounts by agent: each control's accessible name says what it acts on` |
| AB-R11 | The listing carries `needsSignIn` and `checkError` | `parseGraffLogins` reads both | rule | `accounts by agent: the listing reads needsSignIn and checkError` |
| AB-E1 | A probe is refused with 401 | `needs_sign_in` set, on the wire as `needsSignIn`, kept by a cached listing | engine | `a_sign_in_is_judged_by_status_alone`, `an_unauthorised_probe_sets_needs_sign_in_and_a_good_one_clears_it` |
| AB-E2 | A later probe succeeds | cleared; `needsSignIn` no longer serialized | engine | `an_unauthorised_probe_sets_needs_sign_in_and_a_good_one_clears_it`, `a_refusal_is_remembered_until_a_success_or_a_new_sign_in` |
| AB-E3 | A probe times out, can't connect, or gets 403/404/429/5xx | never expired; `check_error` "no answer in time" / "couldn't reach the provider" / "the provider answered 503" | engine | `a_sign_in_is_judged_by_status_alone`, `an_unreachable_provider_is_couldnt_check_never_expired`, `a_forbidden_answer_is_couldnt_check_not_expired` |
| AB-E4 | The person signs in again (credential rewritten) | cleared without a probe | engine | `a_new_sign_in_clears_needs_sign_in`, `a_refusal_is_remembered_until_a_success_or_a_new_sign_in` |
| AB-E5 | An expired provider is signed out, then in | no flag after either | engine | `signing_out_leaves_no_needs_sign_in_behind` |
| AB-E6 | ChatGPT (two endpoints), the Console (usage and profile) and xAI all get 401 | all three marked; Kimi, Z.AI and Claude Agent (no probe) never | engine | `every_probed_provider_is_judged_the_same_way` |
| AB-E7 | Sign out of the Console when only graff's older file holds it | the row is signed out, or the sign out fails saying why; never success with the row still signed in | engine | `signing_out_of_the_console_leaves_it_signed_out_or_says_why` |
| AB-U1 | Opens Accounts with every agent enabled | new subtitle; groups in order with captions; graff's six rows under graff in the pinned order; no "graff providers" | UI tree | `accounts by agent ui: groups in order, each with its caption, under the new subtitle` |
| AB-U2 | ChatGPT is ready | no "Continue with ChatGPT", no "Sign in again", no "Signed in" chip; plan chip, Manage usage, Sign out | UI tree | `accounts by agent ui: a ready ChatGPT row has no primary button, only Manage usage and Sign out in words` |
| AB-U3 | Claude Agent on, Claude Code has two accounts, the second in use | "Uses your Claude Code sign-in (bea@example.test)", Turn off, never graff's older name | UI tree | `accounts by agent ui: Claude Agent says Turn off and names the Claude Code account in use` |
| AB-U4 | Claude Agent off | "Off · lets graff run Claude on your Claude Code plan", Turn on; Claude Code's caption without the second clause | UI tree | `accounts by agent ui: Claude Agent off says what it would do, with Turn on` |
| AB-U5 | Claude Agent on, no Claude Code account in use; presses Sign in to Claude Code | "Claude Code isn't signed in"; Turn off kept; `StartAgentLogin` with `harness graff`, `provider claude-agent` | UI tree | `accounts by agent ui: Claude Agent on while Claude Code is signed out offers Sign in to Claude Code` |
| AB-U6 | Presses the Console's Sign out, then again | first: the warning under the row, nothing sent; second: one `SignOutGraffLogin anthropic` | UI tree | `accounts by agent ui: the Anthropic Console's sign out says it also signs the Anthropic CLI out, before it acts` |
| AB-U7 | Claude Code, Codex, Cursor disabled; a Codex login exists | graff and Codex show; Claude Code and Cursor don't | UI tree | `accounts by agent ui: groups follow the agents enabled on the selected device` |
| AB-U8 | xAI is expired, then a new listing has it signed in | "Sign-in expired", Sign in again, Sign out; then "Signed in as …" and neither | UI tree | `accounts by agent ui: an expired row says so and offers Sign in again, until a new sign-in lands` |
| AB-U9 | xAI's check said "no answer in time" | "Couldn't check: no answer in time"; no Sign in / Sign in again; Sign out; never "Sign-in expired" | UI tree | `accounts by agent ui: couldn't check names why and offers only what can work` |
| AB-U10 | Opens Accounts with no engine | graff's group says "Couldn't check: Engine not connected", no "Continue with ChatGPT", no "graff login chatgpt-new", no "graff providers"; no sign-in starts | UI tree | `Settings › Accounts: without an engine, …` (updated, see below) |
| AB-U11 | The existing ready page | ChatGPT "Signed in as g@example.com"; "In use"; no "Sign in again" for a healthy xAI; plain empty lines | UI tree | `Settings › Accounts: accounts with plans, Active, meters; …` (updated) |
| AB-X1 | The listing returns a provider the table doesn't know | under graff after the known ones, generic Sign in / Sign out | rule, UI tree | `groupOf …`, `controls …`, `accounts by agent ui: a provider the table doesn't know sits under graff with generic controls` |
| AB-X2 | No agent enabled, but a Codex login and an xAI sign-in | CodeGraff, graff and Codex show; Claude Code, Cursor don't; graff goes once signed out too | UI tree | `accounts by agent ui: with no agent enabled, only the groups with logins show` |
| AB-X3 | Claude Agent on while Claude Code has two accounts | names the one in use, not the first, not graff's older note | rule, UI tree | `accounts by agent: Claude Agent names the Claude Code account in use`, AB-U3 |
| AB-X4 | Clicks Sign out twice while the first is in flight | one `SignOutGraffLogin` | UI tree | `accounts by agent ui: Sign out clicked twice sends one request` |
| AB-X5 | Sign out fails ("permission denied") | "Couldn't sign out of xAI: permission denied" on the row, under xAI and above the next row; still "Signed in as …" with its Sign out | UI tree | `accounts by agent ui: a failed sign out says why on its row, which stays signed in` |
| AB-X6 | An expired row is signed in again | the flag clears (engine) and the row reads signed in (UI) | engine, UI tree | `a_new_sign_in_clears_needs_sign_in`, AB-U8 |
| AB-X7 | "Build box" (another device) is selected | today's behaviour kept: the same controls, every call carries `targetDeviceId`; lines name the device ("Signed in on Build box", the Console warning "on Build box") | rule, UI tree | `accounts by agent ui: another device's rows keep their controls, and act on that device` |
| AB-X8 | A 115-character email | cut in the middle, both ends showing, in a graff status line and a tool row's title | UI tree | `accounts by agent ui: long emails are cut in the middle, both ends showing` |
| AB-X9 | The one-time "You're using your ChatGPT plan" note | under ChatGPT inside graff's group, above Claude Agent; Got it clears it | UI tree | `accounts by agent ui: the ChatGPT plan note shows once, under ChatGPT in graff's group` |
| AB-X10 | Every state that had a trash icon | a control in words does the same: Sign out, Turn off, Forget; no trash glyph drawn | rule, UI tree | `controls …` (its last loop), `accounts by agent ui: every former trash action is in words, named, 32 px and on the Tab path` |
| AB-A1 | Keyboard and assistive technology | each control has a name, a 32 × 32 px target, a Tab stop; Tab reaches "Sign out of xAI" | UI tree | `accounts by agent ui: every former trash action is in words, named, 32 px and on the Tab path` |
| AB-C1 | Reads the page | subtitle and captions as pinned | UI tree | AB-U1 |
| AB-C2 | Reads any text on the page, Light and Dark | no em dash; the Codex and Cursor empty lines plain | rule, UI tree | `CodeGraff usage, money, the key budget, avatars and empty copy` (updated), `accounts by agent ui: no em dashes anywhere on the page` |
| AB-C3 | Looks at the chips | graff rows: the plan chip only; tool rows: "In use" | UI tree | AB-U2, AB-X10's test |
| AB-R12 | graff's listing arrives in any order, with the `codex` alias and unknown ids | ChatGPT, Claude Agent, Console, xAI, Kimi, Z.AI, then the rest in listing order; no `codex` row | rule | `accounts by agent: graff's rows in the pinned order, the codex alias left out` (implementer) |
| AB-R13 | A sign out fails with the engine's "Could not sign out of xai: …" | "Couldn't sign out of xAI: …", the provider named once | rule | `accounts by agent: a failed sign out names the provider once, and why` (implementer) |
| AB-R14 | `ListHarnesses` answers, with or without `enabled` | each group's agent on or off as Settings › Agents reads it; unknown is null (shown) | rule | `accounts by agent: the agent list says which groups' agents are on` (implementer) |
| AB-S1 | Scene, Codegraff Light, a window | ChatGPT ready, Claude Agent on, Kimi signed out, xAI expired, two Claude Code accounts, one Codex; expectations fail until implemented | scene | `apps/nano/scenes/settings-accounts-by-agent.json` |
| AB-S2 | The same in fullscreen (`ctrl+cmd+f`) | the same rows and controls | scene | `settings-accounts-by-agent-fullscreen.json` |
| AB-S3 | The same in Codegraff Dark | the same | scene | `settings-accounts-by-agent-dark.json` |

**Before** is the existing scene `apps/nano/scenes/settings-accounts-graff-providers.json`
(its `expect "graff providers"` will fail once this lands; the implementer
retires or updates it and says so).

### DESIGN.md's "What every control and surface owes the user"

1. *It works*: every control in the table acts (AB-U5, AB-U6, AB-X4, AB-X7);
   none is drawn where it can't (AB-U9, AB-U10).
2. *It says what is true*: Claude Agent no longer claims a sign-in
   (AB-U3), Sign in again only when expired (AB-U2, AB-U8), the Console says
   what its sign out does (AB-U6), another device is named (AB-X7).
3. *One action, one control*: one credential under one name (AB-U3); the
   ChatGPT row no longer pairs a primary sign-in with a sign-out icon.
4. *Errors help*: a failed sign out names the provider and why, on its row
   (AB-X5); couldn't check names why and offers no Retry that can't work
   (AB-U9).
5. *State stays put*: the one-time note survives the regroup (AB-X9).
6, 7. Not touched (no text selection or Markdown here).
8. *Status is honest*: a timeout is never "expired" (AB-E3, AB-U9); a sign
   out that left the Console signed in is no longer reported as done
   (AB-E7).
9. *A window and fullscreen are one design*: AB-S1 and AB-S2.
10. *Evidence is synthetic*: every fixture uses `@example.test`, "Studio",
    "Build box", "Synthetic Cloud".

## Existing assertions changed

`apps/nano/src/tests_ui.zig`, `Settings › Accounts: without an engine, …`:
- removed from the must-show list: "ChatGPT", "Continue with ChatGPT",
  "graff login chatgpt-new", "graff providers"; added "graff" and
  "Couldn't check: Engine not connected"; added that "Continue with
  ChatGPT", "graff login chatgpt-new" and "graff providers" are not drawn;
- removed the click on "Continue with ChatGPT" and its expected notice
  "Engine not connected" (no sign-in is offered without an engine); kept
  that no sign-in flow started.

`apps/nano/src/tests_ui.zig`, `Settings › Accounts: accounts with plans,
Active, meters; …`:
- "Signed in as g@example.com · using your ChatGPT plan" → "Signed in as
  g@example.com";
- "Sign in again" removed from the must-show list, and asserted absent
  (xAI's sign-in is healthy);
- "Active" → "In use" (Claude Code's account in use);
- the Codex and Cursor empty lines → "No Codex login on this device. Sign
  in with “codex” or add an account." and "Cursor isn't connected on this
  device. Connect it to run Cursor sessions.".

`apps/nano/src/accounts.zig`, `CodeGraff usage, money, the key budget,
avatars and empty copy`: the same two empty lines.

Nothing else existing was changed. `Chatgpt.status` and its test stay; the
new rows read `statusLine`.

## Open questions, and the conservative answer pinned

| # | Question | Pinned | Test |
|---|---|---|---|
| Q1 | Which account Claude Agent names | The Claude Code account in use (`active`), its email else its name; else graff's listing; else none ("Uses your Claude Code sign-in"). Not graff's older note, which can be stale. | `Claude Agent names the Claude Code account in use` |
| Q2 | Which answers mean expired | Only 401. 403 (a plan or scope refusal), 404, 429 and 5xx are "couldn't check", so a provider's bad day never tells someone their sign-in expired. Any success outweighs a 401 from a second endpoint; a 401 outweighs a timeout. | `a_sign_in_is_judged_by_status_alone`, `a_forbidden_answer_is_couldnt_check_not_expired` |
| Q3 | Controls when the check said nothing | No primary (signing in again may not be needed or possible); the quiet Sign out (Turn off) stays, since it works locally. | `controls for every provider and state` |
| Q4 | Groups before the agent list answers, or if it fails | Shown. Hiding a sign-in because a list hasn't loaded would hide what is true. | `a group shows when …` (null cases) |
| Q5 | The Console warning: a confirm or the control's text | Ask first, like Cloud sandboxes' Delete: the first Sign out shows the line under the row and sends nothing; the second signs out. | AB-U6 |
| Q6 | "on this device" when another device is selected | Name it: "Signed in on Build box", "… out on Build box." | AB-R4, AB-R6, AB-X7 |
| Q7 | What the tool rows' trash becomes | A quiet "Forget": it removes CodeGraff's saved copy, it doesn't sign the CLI out, so "Sign out" would be untrue. Switch stays the primary. | AB-R9 |
| Q8 | ChatGPT ready's line | "Signed in as \<who\>"; the plan chip says the plan. | AB-R4, AB-U11 |
| Q9 | Order inside graff | ChatGPT, Claude Agent, Anthropic Console, xAI, Kimi, Z.AI, then others in the listing's order. | AB-U1, AB-X1 |
| Q10 | graff's group when the listing fails | One line, "Couldn't check: \<why\>", no rows and no controls. | AB-U10 |
| Q11 | Where a failed sign out says so | On its row: "Couldn't sign out of \<name\>: \<why\>". | AB-X5 |
| Q12 | Accessible names of words like "Sign out" repeated per row | The words plus their subject ("Sign out of xAI"). | AB-R10, AB-A1 |
| Q13 | Turn off while Claude Code is signed out | Kept as a quiet control: the trash could always remove the choice. | AB-R3 |
| Q14 | "Claude Code signed in" | An active Claude Code account in the snapshot; no snapshot yet counts as signed in, so the row never claims a sign-out it hasn't seen. | `Claude Agent names …` |
| Q15 | Manage usage | Stays where plan usage shows today: the ready ChatGPT row (and the one-time note). Not added to other rows. | AB-R3, AB-U2 |

## Not verified here

- Pixels: the scenes' expectations fail until the implementation lands; the
  implementer captures the After pictures (window, fullscreen, Light,
  Dark) and the breaker checks them.
- A real provider's 401 for an expired token: the probes are tested against
  a loopback stand-in. Which status each real provider sends for an expired
  token is not checked here.
- A real timeout: the engine's client waits 8 s (`HTTP_TIMEOUT`); the
  timeout rule is tested on `ProbeOutcome::TimedOut`, the integration test
  uses a refused connection instead, so no test sleeps.
- AB-E7's test skips itself when `ANTHROPIC_CONFIG_DIR`, `ANTHROPIC_PROFILE`,
  `XDG_CONFIG_HOME` or `APPDATA` is set, because `sign_out` resolves the
  Console path from the process environment and could otherwise reach a
  real file. The implementer may pass the environment in instead.

## Commands and results (test author)

Disk and memory were checked before each build; build output was deleted
afterwards.

```bash
# from apps/nano: every nano test, built once, then the binary run
../../scripts/heavy-build.sh zig build test-build
zig-out/bin/test 2>&1 | cat
# from the repository root
CARGO_TARGET_DIR=$PWD/target CARGO_PROFILE_DEV_DEBUG=0 CARGO_INCREMENTAL=0 \
  scripts/heavy-build.sh cargo test -p harness-engine --lib graff_
# format, touched files only
zig fmt --check <touched .zig files>
rustfmt --edition 2024 --config skip_children=true --check \
  crates/engine/src/graff_usage.rs crates/engine/src/graff_logins.rs
```

- **nano:** 2654 tests: 2602 passed, 19 skipped, **33 failed**, and the 33
  are exactly this plan's: the 12 new rule tests (`accounts by agent: …`),
  the 18 new UI-tree tests (`accounts by agent ui: …`), and the 3 updated
  ones (`Settings › Accounts: without an engine, …`, `Settings › Accounts:
  accounts with plans, …`, `CodeGraff usage, money, …`). Each fails on the
  missing behaviour: the stubs' wrong answers, "missing: Each sign-in is
  listed under the agent that uses it.", "drawn but shouldn't be: Continue
  with ChatGPT", "no control named: Sign out of xAI", "em dash in: No
  Claude Code login detected on this device — …", the trash glyph still
  drawn, a long email cut at its end. No other test fails.
- **engine:** `graff_` filter: 87 passed, **9 failed**, all new: the 8
  `graff_usage` tests (the stubs never classify or remember a check, so
  `needs_sign_in` stays false and `check_error` none) and
  `signing_out_of_the_console_leaves_it_signed_out_or_says_why` ("sign out
  reported success but the Console row is still signed in", the AB-E7
  defect). The warnings in that build are in files this change doesn't
  touch.
- **scenes:** not run here (one build at a time on a nearly full disk);
  their `expect` steps name text no build draws yet, so they fail until the
  implementation lands. The implementer runs them for the After pictures.
- `entities.rs` has an older formatting difference near its
  `SidebarPreferencesState` test, left as it is.

## Implementer's notes

- **Tab on every Settings page stopped at the first nav row.** `navRow` in
  `view_settings.zig` put each row on the Tab path twice (`activate` and
  `kit.focusRing`), so `focusCycle` moved from a row to itself. AB-A1's Tab
  walk found it; the row now registers once and paints its 2-point ring
  itself.
- **Engine.** `graff_usage::list_with_usage` records each probe's
  `sign_in_check` in `AgentAccounts`' `SignInChecks` against the stamp of
  the credential the listing counts (`existing_credential_path`, so the
  Console's older file too), and every listing (cached, forced, the plain
  one and a sign out's reply) shows it for signed-in rows. A sign out
  forgets the provider's check and answers with the cached listing, so the
  other rows keep their meters and states.
- **AB-E7.** `graff_logins::sign_out` for the Console also removes graff's
  older file and fails ("its credential is still there") if the listing
  would still count one. The test keeps its environment guard.
- **`Chatgpt.status`** was used only by the old row; it is removed with its
  four assertions in `the ChatGPT row is ready only with plan usage` (the
  `fromListing` assertions stay).
- **Copy on the page without em dashes** also covers the Cloud Computer
  card and the sign-in dialog's lines; the Claude Code dialog line said
  "OpenAI" and now says "Claude".
- **Before** for the PR is the old page rendered from these scenes' data
  before the implementation; `settings-accounts-graff-providers.json` now
  expects graff's caption and not "graff providers".
- **For the test author: the three scenes' `{"expectNot": "Signed in"}`
  can't pass.** A scene's `expectNot` matches any drawn text containing the
  words (`containsText`), and the pinned design draws "Signed in as
  ops@example.test" for the Console. The UI tests check the chip with an
  exact match (`hasText`), which passes. The scenes are left as written;
  the After pictures come from copies without that one step.

## Breaker's rows

Each row is a defect found by the attack pass (a test that failed before
its fix; the mutant that undoes the fix shows it failing again), or a case
pinned to keep a rule from regressing.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AB-B1 | A refresh is in flight (probing usage, slow); Sign out of xAI answers first, the refresh after | xAI stays signed out: the older listing is dropped | UI tree | `accounts by agent ui: a listing asked for before a sign out never shows the row signed in again` |
| AB-B2 | Sign out on this device, then "Build box" is shown before it answers | the first device's answer never replaces Build box's rows; Build box's own Sign out isn't blocked | UI tree | `accounts by agent ui: a sign out's answer for the device shown before never lands on the one shown now` |
| AB-B3 | Presses the Console's Sign out, leaves the page (another Settings page, or Settings closed by any route), comes back | the question is gone; one press asks again, nothing sent | UI tree | `accounts by agent ui: leaving the page puts the Console's sign out question away` |
| AB-B4 | Double-clicks the Console's Sign out; Cancel; then Return twice from the keyboard | the double click only asks; Cancel sends nothing; two separate presses sign out once | UI tree | `accounts by agent ui: double-clicking the Console's Sign out asks, and sends nothing` |
| AB-B5 | Presses the Console's Sign out, then a tool row's Switch; or switches device | the question is put away; Build box's warning names Build box | UI tree | `accounts by agent ui: a press elsewhere, or another device, puts the Console's question away` |
| AB-B6 | Signs out of xAI; presses Z.AI's Sign out while it's in flight | every Sign out is dimmed and unavailable to assistive technology (still on the Tab path); one request | UI tree | `accounts by agent ui: while one sign out is in flight every other Sign out says it is unavailable` |
| AB-B7 | A sign out failed; the listing reloads reordered, without the row, then with it signed out | the line stays under its row; still said without the row; gone once the row is signed out | UI tree | `accounts by agent ui: a failed sign out's line stays with its row, and goes once it is signed out` |
| AB-B8 | The one-time plan note shows under a ready ChatGPT row | Manage usage is drawn once (DESIGN.md rule 3); the note keeps it when the row has none | UI tree | `accounts by agent ui: Manage usage is drawn once while the ChatGPT plan note shows` |
| AB-B9 | ChatGPT signed in with plan usage off (what `Chatgpt.status` pinned) | "Signed in as … · plan usage is off", Continue with ChatGPT, Use an OpenAI API key, Sign out | UI tree | `accounts by agent ui: ChatGPT with plan usage off says so and offers the plan, a key, or Sign out` |
| AB-B10 | graff is off (or missing from the agent list) and its listing failed | graff's group still shows "Couldn't check: …"; Claude Agent on stays reachable | UI tree | `accounts by agent ui: graff off with a listing that failed still shows why` |
| AB-B11 | Names, addresses and reasons from the engine carry controls, line breaks, bidi overrides, zero-width characters, bad UTF-8, or run to thousands of characters | drawn and named plain, capped with "…"; every control still names its subject | rule, UI tree | `accounts by agent: engine text is made plain to draw and read aloud`, `accounts by agent ui: control, bidi and invisible characters and endless text from the engine are made plain` |
| AB-B12 | Tab and Shift+Tab on every Settings page | no control is a Tab stop twice; Tab always moves, Shift+Tab comes back | UI tree | `accounts by agent ui: Tab and Shift+Tab visit every Settings page's controls once each` |
| AB-B13 | A probe is redirected to another origin, which answers 401 | "Couldn't check: the provider sent the check elsewhere", never expired | engine | `a_refusal_from_where_a_redirect_lands_is_not_the_providers` |
| AB-B14 | A probe gets 200 with a page (a portal, a sign-in form), an error object or a non-object | never a good sign-in, never clears an expired one; "the provider's answer couldn't be read" | engine | `a_page_answering_200_is_not_a_good_sign_in` |
| AB-B15 | Any status but 401 and 2xx, alone or beside others; 401 only from the provider itself | never expired; success still wins | engine | `only_the_providers_own_refusal_means_expired` |
| AB-B16 | Every reason a row can show, whatever the client's error held (an address with a token in its query) | short, fixed words: no address, query, token or control character | engine | `a_couldnt_check_reason_never_carries_an_address_or_a_token` |
| AB-B17 | Signs in again within the clock's granularity (same modified time), or with the clock set back; a forced listing inside the cache's minute | the old "expired" never shows | engine | `a_new_sign_in_clears_expired_even_at_the_same_time_or_an_earlier_one` |
| AB-B18 | Signs out of one provider while two others are expired | the reply keeps the others expired; signing out of one expired leaves the other | engine | `a_sign_out_reply_keeps_every_other_rows_state` |
| AB-B19 | Sign out (Turn off) of every provider, with each file the listing counts alone and together | the row is signed out, and only that row (AB-E7 for all) | engine | `signing_out_of_any_provider_leaves_its_row_signed_out` |
| AB-B20 | Turn off Claude Agent | only graff's note goes; Claude Code's account file and login stay | engine | `turning_claude_agent_off_leaves_claude_code_signed_in` |
| AB-B21 | The Console's sign out can't remove graff's older file | fails, the row stays signed in, the Anthropic CLI's sign-in is untouched | engine | `a_console_sign_out_that_fails_half_way_says_so_and_stays_signed_in` |
| AB-B22 | Two providers | never count the same file | engine | `no_two_providers_share_a_credential_file` |
| AB-B23 | A scene rules out a chip ("Signed in") while a line starting with those words is drawn | `expectNotExact` passes; `expectNot` (contains) can't | scene runner | `a scene's expectNotExact rules out a chip, not a line that starts with its words` |
| AB-B24 | Claude Agent on, Claude Code signed out, a check said nothing; Claude Agent refused; a listing with ChatGPT signed in and plan usage off | Claude Code isn't signed in (its remedy) before couldn't check; Sign in to Claude Code and Turn off; the listing's signedIn wins | rule | `accounts by agent: Claude Agent's own states come before a check's` |
| AB-B25 | Two sign outs asked for at once, past the view | one request | UI tree | `accounts by agent ui: a second sign out asked for while one is in flight is not sent` |
| AB-B26 | Two inconclusive answers (ChatGPT's two endpoints) | the first is the reason | engine | `the_first_inconclusive_answer_is_the_reason` |
| AB-B27 | A provider whose check said "expired" is signed out | nothing remembered for it, even for a credential restored exactly as it was | engine | `a_sign_out_forgets_what_was_recorded_for_that_provider` |

### Mutation result (breaker)

Each mutant sat behind a switch read at run time (`NANO_MUTANT`,
`ENGINE_MUTANT`), so one build ran each mutant alone; the switches were
never committed. Nano: the 62 (then 64) tests matching "accounts by
agent"; engine: `--lib graff_`.

Tried 43 (29 nano, 14 engine): killed 36 at once; 7 survived; 6 of those
are killed by tests added for them (AB-B24 to AB-B27); 1 is equivalent.

| # | Mutant | Result |
|---|---|---|
| Z1 | `signInState`: couldn't check before Claude Code signed out | survived → AB-B24 |
| Z2 | `signInState`: Claude Agent's Claude Code check before signed in | killed: `signInState over every listing state` |
| Z3 | `signInState`: expired only while signed in | killed: `signInState over every listing state` |
| Z4 | `controls`: couldn't check offers Sign in again | killed: `controls for every provider and state`, AB-U9 |
| Z5 | `controls`: every Sign out asks first | killed: 7, among them `controls …`, AB-X5, AB-X7 |
| Z6 | `controls`: Claude Agent refused offers Sign in again | survived → AB-B24 |
| Z7 | Console: a double click's second click answers | killed: AB-B4 |
| Z8 | Console: a tool row's press leaves the question | killed: AB-B5 |
| Z9 | A sign out's reply leaves an older listing in flight | killed: AB-B1 |
| Z10 | Any sign out reply taken, whatever device | killed: AB-B2 |
| Z11 | The question outlives the page | killed: AB-B3 |
| Z12 | Other rows' Sign out not dimmed while one is in flight | killed: AB-B6 |
| Z13 | A failure's line under a row signed out since | killed: AB-B7 |
| Z14 | The plan note keeps Manage usage beside the row's | killed: AB-B8 |
| Z15 | A failed listing hides graff's group | killed: AB-B10 |
| Z16 | `plainText` keeps bidi and invisible characters | killed: AB-B11 (rule and UI) |
| Z17 | `plainText` without its cap | killed: AB-B11 (rule and UI) |
| Z18 | `hasLogin`: an expired sign-in isn't a login | killed: `what counts as a login for a group` |
| Z19 | `groupShown`: an unknown agent list hides | killed: `a group shows when …` |
| Z20 | `agentEnabled`: an agent left out is unknown | killed: AB-R14, AB-B10 |
| Z21 | `claudeCodeSignedIn`: no snapshot is signed out | killed: `Claude Agent names …` |
| Z22 | `signOutFailure` keeps the engine's lead-in | killed: AB-R13, AB-B7 |
| Z23 | `signOutGraff` without its one-at-a-time guard | survived (every caller sits behind a dimmed control) → AB-B25 |
| Z24 | A failure for a row no longer listed is silent | killed: AB-B7 |
| Z25 | The Console's warning ignores the device | killed: AB-R6, AB-X7, AB-B5 |
| Z26 | A dimmed control still takes presses and reads as available | killed: AB-B6 |
| Z27 | A signed-in ChatGPT row with plan usage false reads plan off | survived → AB-B24 |
| Z28 | A device switch keeps the Console's question | killed: AB-B5 |
| Z29 | Settings nav rows on the Tab path twice (the implementer's fix undone) | killed: AB-A1, AB-B4, AB-B12 |
| R1 | An answer from another origin counts | killed: AB-B13 |
| R2 | Any 2xx body is a success | killed: AB-B14 |
| R3 | The stamp is the modified time alone | killed: AB-B17 |
| R4 | 403 means expired | killed: AB-E3's tests, AB-B15, AB-B16 |
| R5 | A 401 beside a success means expired | killed: `a_sign_in_is_judged_by_status_alone`, AB-B15 |
| R6 | "Couldn't check" replaces expired for the same credential | killed: AB-E2's test, AB-B14 |
| R7 | The remembered result ignores the stamp | killed: AB-E4's tests, AB-B17 |
| R8 | A sign out doesn't forget the provider's result | survived → AB-B27 |
| R9 | The Console's sign out leaves graff's older file | killed: AB-B19, AB-B21 |
| R10 | The final "still counted?" check in `sign_out` removed | **equivalent**: every file the listing counts is removed first, so no input reaches the check; it guards a provider added to the listing without its file added to `sign_out` |
| R11 | The Anthropic CLI's file removed before graff's | killed: AB-B21 |
| R12 | Listings skip the remembered results | killed: 10 engine tests |
| R13 | The last inconclusive answer is the reason | survived → AB-B26 |
| R14 | A timeout means expired | killed: `a_sign_in_is_judged_by_status_alone`, AB-B16 |

### Test corrections (breaker)

- **The three scenes' `{"expectNot": "Signed in"}`** (the disputed step):
  the intent was "no 'Signed in' chip", but `expectNot` matches any drawn
  text containing the words and the pinned design draws "Signed in as
  ops@example.test". `snap.zig` gains `expectExact` and `expectNotExact`
  (a drawn text equal to the words), with a test (AB-B23); the scenes now
  say `{"expectNotExact": "Signed in"}`, which asserts exactly the chip's
  absence, and pass as committed.
- **`Chatgpt.status` and its four assertions** (removed by the
  implementer): only the old row called it; nothing else did. What its
  assertions pinned is covered: the ready and plan-off lines by
  `every row's status line says what is true`; the plan-off row's controls
  (Continue with ChatGPT, Use an OpenAI API key, Sign out) had no UI test,
  now AB-B9; the signed-out line by the same rule test and AB-B9; the
  no-engine "graff login chatgpt-new" line by AB-U10's "Couldn't check:
  Engine not connected".
- **`every_probed_provider_is_judged_the_same_way`** reads the Console's
  credential through the process environment and sends it to the loopback
  stand-in; it now skips, as AB-E7 does, when that environment could name
  a real file. It runs unchanged where none is set (CI).
- **Q15 changed**: Manage usage shows in the plan note only when the
  ChatGPT row above has none (AB-B8).

# Desktop Overnight: start now

| Id | User action | Expected result | Layer | Test |
|---|---|---|---|---|
| ON-1 | List `/` commands, type `/over`, press Tab | Native `/overnight` row inserts `/overnight ` without sending | Catalog + UI | `completion overnight is a native slash shortcut that prepares a draft` |
| ON-2 | Type `/overnight Review the release checklist`, press Return, then Send | Draft stays intact, confirmation stays available, no run or follow-up | UI + wire | `overnight typing Return and ordinary Send cannot confirm a task` |
| ON-3 | Review the strip, visit another chat, return, click Cancel | Host and terms appear in the right chat only; Cancel removes the prefix, not the task; no send | UI + state | `overnight confirmation follows its chat and Cancel keeps only the task` |
| ON-4 | Click Start overnight, then ordinary Send | Exactly one `QueueCommand` run in the existing chat, original agent, cwd and read-only sandbox, auto-approval off. Prompt includes the task and asks for a morning summary in this chat, no command prefix. Draft and confirmation clear | UI + wire | `overnight Start sends one ordinary restricted run with a morning summary` |
| ON-5 | Try a local chat despite a live remote | Explain need for a `remote computer` | Refusal | `overnight refuses a local chat even with a live remote available` |
| ON-6 | Select a remote in a blank tab | Explain need for an `existing chat` | Refusal | `overnight refuses a new draft without an existing chat` |
| ON-7 | Host heartbeat expires after drafting | Show `offline`, withdraw Start | Refusal | `overnight refuses a remote that goes offline during review` |
| ON-8 | Open a chat whose host is absent | Show `not connected`; no fallback to another machine | Refusal | `overnight refuses an unknown host rather than falling back` |
| ON-9 | Try a working chat with queuing enabled | Show `busy`, no queued follow-up | Refusal | `overnight refuses a busy chat instead of queuing a follow-up` |
| ON-10 | Enter only whitespace after `/overnight`; then send `/overnighter …` | Ask for a `task`; a longer command name sends literally | Rule + wire | `overnight requires a task and leaves longer command names literal` |
| ON-11 | Review and cancel in an opaque desktop window | Review and cancelled frames show the actual host, terms and retained task | Snap | `apps/nano/scenes/overnight.json` |
| ON-12 | Separate `/overnight` from the task with a nonbreaking space (U+00A0), then press Return in a remote chat | Preserve the draft and offer Start overnight; no run or follow-up | UI + wire | `overnight nonbreaking space after the command still requires confirmation` |

All refusals keep the draft, omit Start and send neither a run nor a follow-up. The review strip contains `Start now on Build Studio`, `Normal permissions`, `Costs may apply`, `no spending cap`, `Morning summary in this chat`; button labels are `Start overnight` and `Cancel`. No scheduling, new service, or guaranteed budget.

`openOvernight` uses the existing offscreen composer harness and its synthetic engine. The chat belongs to **Build Studio**, not **Desk Laptop** (local) or **Test Bench** (also online). The scene's first device is local; its synthetic remote uses a far-future heartbeat for the desktop's last-seen check. No provider runs. From `apps/nano`:

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter='overnight'
../../scripts/heavy-build.sh zig build snap -- scenes/overnight.json /tmp/overnight-snap
```

## Breaker evidence

**2 tried / 2 killed / 0 surviving.** With `-Dtest-filter='overnight'`, deleting the confirmation requirement in `sendDraft` failed ON-2 (`UnconfirmedOvernightCommand` on Return). Removing the local-host refusal in `review` failed ON-5 (Start became visible). Both edits were reversed individually.

**Attack before fix:** ON-12 failed in 20/20 runs of the filtered test binary with no mutation. `task` treated U+00A0 as part of a longer command name, so Return sent an ordinary `QueueCommand` to the synthetic remote chat without confirmation. No live provider ran.

# Graff swarm permissions

The Graff adapter launches a synthetic ACP process over stdio in a temporary directory. The fixture records arguments, prompts and decisions. No network or model account is involved.

| ID | Caller | Expected result | Layer | Test |
|---|---|---|---|---|
| GP-1 | Start a read-only swarm task. | A separate /plan command gets a positive same-session acknowledgement before the task. Only the task answer reaches chat. The process has no --yolo. | ACP integration | `graff_swarm_reader_confirms_plan_before_prompt` |
| GP-2 | Omit the plan reply, report that plan mode is off or send the reply to another session. | Fail without submitting the task in each case. | ACP integration | `graff_swarm_reader_rejects_unconfirmed_plan` |
| GP-3 | Launch a workspace editor and explicitly allow or reject one edit. Compare an ordinary unrestricted chat. | The editor runs without --yolo or /plan. Its one-shot decision follows the user. Ordinary unrestricted chats retain their existing launch arguments. | ACP integration | `graff_swarm_writer_requires_the_users_decision` |

Run `scripts/heavy-build.sh cargo test -p harness-adapters --test graff_effort graff_swarm_`.

# Desktop background processes and reset reminders

Use the terminal sessions the app already tracks. An agent handoff keeps its chat and terminal IDs after the reply. A PID printed in output, a disconnected stream, or an unowned project tab cannot authorize a stop. A provider supplies the reset timestamp through its usage window. A reminder only notifies the user.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| WJ-1 | Inspects a watched local terminal and then changes its owner, connection or lifecycle | Only a live local terminal in the selected chat can be stopped | rule, refusal | `workflow jobs stop requires a live local terminal in this chat` |
| WJ-2 | Streams colored, multiline output and a long line containing Unicode | The preview ends with the newest output, skips trailing blank lines and respects its UTF-8 byte budget | rule | `workflow jobs preview follows the terminal tail` |
| WJ-3 | Leaves an approved agent terminal running after a reply, switches chats and returns, opens the dock and presses Stop process | The owner sees the latest output. Only the selected terminal receives one chat-scoped close request | UI tree, RPC | `workflow jobs idle chat shows output and stops only its agent terminal` |
| WJ-4 | Chooses a known future reset, then checks just before, at and after reset | No default alarm. The chosen alarm fires once, including on late wake | rule | `workflow jobs reminder fires once at reset or after sleep` |
| WJ-5 | Tries unknown or elapsed times, cancels a future reminder twice | Invalid times are rejected and the cancelled reminder never fires | rule, failure | `workflow jobs reminder rejects stale times and respects cancellation` |
| WJ-6 | Opens a signed-in provider with two exhausted windows, only one with a reset, chooses Remind me and cancels | Only the timed window offers a reminder and cancelling restores that choice | snap | `scenes/workflow-jobs.json` |
| WJ-7 | Stops a fenced command twice, receives a failure, retries, then closes the tab | Only one stop can be pending. Failure keeps the watch and confirmed stop keeps the log without a second close | RPC | `workflow jobs failed stop preserves the watch and successful retry keeps the log` |
| WJ-8 | Arms two different windows and checks each reset separately | The earliest reset sets the wake time. Each window produces one notice and no request | app clock | `workflow jobs clock wakes for the earliest reminder and never retries a request` |
| WJ-9 | Wakes the foreground app after sleeping through both resets | The visible notice identifies both windows. Neither fires again or retries a request | app clock | `workflow jobs waking after two resets reports both to the foreground user` |

From `apps/nano` run `../../scripts/heavy-build.sh zig build test -Dtest-filter="workflow jobs"` and `../../scripts/heavy-build.sh zig build snap -- scenes/workflow-jobs.json /tmp/workflow-jobs`. The terminal, provider responses and reminder clocks are synthetic. The scene uses a far-future provider timestamp so rendering does not depend on a particular day.

## Breaker results

Two mutations tried, two killed, none survived. WJ-1 caught removal of the local-host check. WJ-4 caught deferring a reminder past the exact reset time. Each test passed in the unmodified run and failed in the shared mutation run.

The unmodified run also reproduced WJ-9. The second reminder replaced the first in the foreground notice after sleep.

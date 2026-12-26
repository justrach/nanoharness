# Work timings in the desktop transcript

Elapsed times measure the engine's observations of a turn. A tool's interval
includes any wait between its first call and its result. The engine receives
normalized events from ACP and native agents. Only the existing output size
and status accompany durations. Raw tool output remains outside the document.

| Id | Action | Expected | Layer | Test |
|---|---|---|---|---|
| WT-1 | Stream reasoning and whitespace, overlap two tools, update a call, fail one, then steer. | First nonblank text at 320 ms, call-to-result durations of 620 and 125 ms, no raw output. The next segment starts fresh at 11 ms. | Engine, paused clock, document readback | `work_timings_follow_visible_text_and_overlapping_calls_across_a_steer` |
| WT-2 | Load the resulting completed transcript, open then close the work line. | First text, tool durations, byte counts and failure status appear inside the expanded details. The answer stays visible. | UI tree | `work timings stay inside expanded work and retain the right tool result` |
| WT-3 | Supply invalid times and a missing tool ID, then reset to a legacy transcript with reused IDs. | Only valid data for the matching tool is shown. No stale timings survive. | UI tree, failure and state | `work timings skip invalid values and never leak to an older entry on reset` |
| WT-4 | Expand, enter fullscreen, and collapse a synthetic reply. | Details fit alongside both tool rows and stay hidden when collapsed. | Desktop scene | `apps/nano/scenes/work-timings.json` |
| WT-5 | Merge a timing update with a final text append without changing status. | Applying the serialized delta preserves both fields. | Document | `work_timings_survive_a_concurrent_text_append` |
| WT-6 | Reopen a failed command twice, resize to 530 points, then reset to an incomplete stream with reused right-to-left IDs. | Zero latency remains valid. A large output size gives way to the failure label. The live row ignores old timings. | UI tree | `work timings survive repeat opens and keep failure visible in a narrow chat` |

WT-1 and WT-2 share `protocol/desktop/work-timings.json`. Use
`scripts/heavy-build.sh cargo test -p harness-engine --lib work_timings`.
From `apps/nano`, use `../../scripts/heavy-build.sh zig build test -Dtest-filter="work timings"`
and `../../scripts/heavy-build.sh zig build snap -- scenes/work-timings.json /tmp/work-timings`.
For a dark capture run the same scene with `dark` set to true.

## Mutation and failure checks

Five mutations tried, five killed, zero survivors. Each ran separately against
the focused tests, then the original implementation was restored.

| Mutation | Test that failed | Observed change |
|---|---|---|
| Count whitespace as visible text. | WT-1 | First text recorded at 10 ms instead of 320 ms. |
| Restart a tool clock on every argument update. | WT-1 | Duration fell from 620 ms to 570 ms. |
| Drop the timing comparison when selecting an append delta. | WT-5 | The reader lost the 220 ms timing on a concurrent text append. |
| Attach durations only to unresolved tools. | WT-2, WT-3, WT-6 | Resolved commands lost their durations. |
| Group timed failures behind a second disclosure. | WT-2, WT-6 | Opening the work line no longer revealed the failed command's timing. |

The three desktop timing tests passed in 20 consecutive runs. WT-6 exercises
the real view with synthetic frames offline, including an empty live reply,
a large byte count, and an Arabic tool identifier with an emoji. WT-1 covers
overlapping tools and a delayed failure. The tests use a failed tool result
and a transcript reset to exercise display state. They do not issue permission
requests or restart a live agent.

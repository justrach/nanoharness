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

WT-1 and WT-2 share `protocol/desktop/work-timings.json`. Use
`scripts/heavy-build.sh cargo test -p harness-engine --lib work_timings`.
From `apps/nano`, use `../../scripts/heavy-build.sh zig build test -Dtest-filter="work timings"`
and `../../scripts/heavy-build.sh zig build snap -- scenes/work-timings.json /tmp/work-timings`.
For a dark capture run the same scene with `dark` set to true.

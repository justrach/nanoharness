# Files in the pinned Context card

The agent reports total usage. The card already estimates the Files share from tool output in this chat. Opening Files should explain that same estimate with the evidence the transcript holds. Keep the overview on hover. Use the same card for browsing, with one row per path ordered by contribution. Give each row a full path in its accessible name. Do not open the file, fetch a sidecar, or switch panels.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CF-1 | Reads and changes two files named month.ts, with finished and pending compactions | Only output since the last finished compaction counts. Repeat paths combine, different paths stay distinct, and a patch without a path stays unattributed. Empty output and commands contribute nothing. | Rule | `context preview files groups current evidence by full path and retains unattributed bytes` |
| CF-2 | Reports a smaller total than the transcript suggests | Estimates divide the scaled Files budget by bytes and sum exactly to it, including tiny budgets. Zero budget or no evidence yields no rows. | Rule | `context preview files apportions the scaled Files total without rounding it up per file` |
| CF-3 | Pins Context beside a phone preview, clicks Files, a path, then Back twice | The card shows estimates, then just the chosen path's tool output sizes. Accessible buttons have at least 32 px targets. Preview, load count, pending draft and sent request count stay unchanged. | macOS UI tree | `context preview files opens local evidence and backs out without disturbing preview or draft` |
| CF-4 | Pins Context with a draft, uses Enter, Down, Enter, then Escape three times | The second file's evidence opens. Each Escape returns one level through the list and overview before dismissal. No send. | UI tree | `context preview files keyboard selects a row and Escape returns one level at a time` |
| CF-5 | Receives a zero usage report while inspecting a file | Stale details and the Files button disappear. A later report returns to the overview. | UI tree, unavailable evidence | `context preview files drops stale details when usage disappears` |
| CF-6 | Opens Files and inspects the largest estimate in a window and fullscreen | The full path, both output sizes and the unsent draft are visible. Returning through the list restores the original usage. | Scene | `apps/nano/scenes/context-files.json` |

## Reproduction

Run from `apps/nano` with synthetic data. To capture the dark variant, set the scene's `dark` field to true in a temporary copy and run the scene again in its own output directory.

```sh
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="context preview files"
zig-out/bin/test
../../scripts/heavy-build.sh zig build snap -- scenes/context-files.json /tmp/context-files
```

On `8e379beb` the Files category displayed an aggregate. Clicking it in the scene left the path hidden, failing the first path check. The rule stub returns an empty slice so the missing estimates are observable as assertion failures.

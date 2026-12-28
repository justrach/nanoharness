# Wake a chat for a pull request

Watching is opt-in for one chat and one pull request. Opening the GitHub pane, seeing a failing check or cancelling the confirmation must never spend credits. The fixture in `protocol/desktop/pr-wake.json` pairs synthetic GitHub data with the compact event fields sent to the desktop. All tests run offline.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| PW-1 | Resolves the checkout PR | Its existing query includes checks, merge status and latest reviews | Engine | `pr_wake_observes_signals_in_the_existing_github_query` |
| PW-2 | Sees pending, failing or successful checks, concurrent reviews, a conflict or several events | Only the two flags and most recent review identity cross the wire as signals | Engine and shared vector | `pr_wake_projects_github_events_without_review_bodies_or_check_titles` |
| PW-3 | Uses a legacy host, then sees a newer host, cancels, and later opts in while a PR is failing | Legacy PR stays usable. The new control warns about credits. Neither cancellation nor replay triggers a run | UI and RPC | `PR wake requires consent and an old host still shows its PR` |
| PW-4 | Starts watching and switches chats while one or more new events arrive twice | One fixed message for the original chat names the PR without copying external text | UI and RPC | `PR wake sends once per new signal to the opted-in chat even after switching chats` |
| PW-5 | Sees a recovery and a new failure twice | Each new failure produces one message and each recovery produces none | UI and RPC | `PR wake ignores recovery and wakes again on a fresh failure` |
| PW-6 | Stops watching, closes, merges, changes PR or switches repositories under the same number | The original authorization expires, including when the old PR returns | UI and RPC | `PR wake stops on unwatch, terminal state, or replacement even if the original PR returns` |
| PW-7 | Opens the GitHub pane, confirms and stops the watch | Controls and cost notice render in normal and fullscreen views | Scene | `apps/nano/scenes/pr-wake.json` |

Run the engine library tests filtered by `pr_wake`, the desktop suite filtered by `PR wake` and the scene in both themes. For before captures, use the same scene through the first two snapshots. The scene uses made-up PR and checkout data.

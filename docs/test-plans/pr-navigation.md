# Pull request navigation

All chats, links and host replies are synthetic. The tests intercept the browser
at the existing `open_external_url` boundary. Held replies model a slow checkout
without a live service or a sleep.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| PR-1 | Clicks a composer badge with either preference, with and without modifiers | Shift inverts that click, Cmd or Ctrl opens externally, the setting stays unchanged and an offline review offers Refresh | UI, failure | `pr navigation composer badge follows the preference and one-click overrides` |
| PR-2 | Clicks Open on GitHub, then a session PR title | The explicit action stays external and the title opens the review in the same pane without arming Merge | UI | `pr navigation session title opens a review while explicit GitHub and Merge stay separate` |
| PR-3 | Clicks the badge on a different chat in search | The result opens once with its own review and the palette closes | UI, ownership | `pr navigation palette badge opens the result's review once without routing through the current chat` |
| PR-4 | Clicks a Markdown PR link with Shift, Cmd, Ctrl or a combination, then an issue link | Shift inverts only the PR destination, Cmd and Ctrl force external, issues keep their normal route | rule table, UI | `pr navigation transcript modifiers override the preference only for pulls` |
| PR-5 | Reopens a PR while reading an expanded diff, then follows its commits link | The diff stays open without a second detail load and the explicit link loads Activity | UI, state | `pr navigation a repeat click keeps the expanded diff and an explicit section still wins` |
| PR-6 | Clicks the same PR while a files link is loading, then goes Back | One detail request is cancelled and only the linked repository list opens | UI, state | `pr navigation a repeated pending link shares its request and Back cancels a direct deep link` |
| PR-7 | Chooses a PR from the repository list on a slow connection | Title and number appear before the description arrives | UI | `pr navigation a slow review identifies the chosen pull before its details arrive` |
| PR-8 | Goes Back before the host answers | The cancelled response cannot replace the cached list and no second list load occurs | UI, state | `pr navigation Back cancels an outstanding review and ignores its late reply` |
| PR-9 | Scrolls a filtered list, reads a PR, then goes Back | The same row is at the same height with the filter still selected | UI, state | `pr navigation Back restores the filtered list at the row being read` |
| PR-10 | Follows a PR link, expands a changed file and follows the same link again | The changed line is still visible in the window and in fullscreen | snap | `scenes/pr-navigation.json` |

From `apps/nano`, run the filtered suite and capture the offscreen scene.
Set the scene's `dark` flag to `true` for the dark theme.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter='pr navigation'
../../scripts/heavy-build.sh zig build snap -- scenes/pr-navigation.json /tmp/pr-navigation-snap
```

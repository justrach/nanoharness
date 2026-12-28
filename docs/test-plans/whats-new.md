# What's New in CodeGraff 0.2.308

These checks exercise the local desktop guide for the workflows introduced in
0.2.307. They use the synthetic Alpha and Beta chats and the offscreen Studio
project. Reading the guide must work offline, without starting an agent.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| WN-1 | Has no release marker, one from an earlier guide, this release's marker or an active setup | Offer the sidebar entry only for an unseen guide outside setup | Rule | `whats new offers only an unseen guide outside setup` |
| WN-2 | Opens setup, then returns to the workspace in Zen and Developer | The guide stays out of setup. A single sidebar entry waits for an explicit click | UI tree | `whats new waits for setup and an explicit click in both sidebars` |
| WN-3 | Opens the guide offline | It identifies 0.2.308 and explains how to compare models in a Git worktree, including the selection gesture, confirmation, Send, adjacent results and separate cost. It names the Continue with and Watch PR controls | UI tree | `whats new teaches the comparison steps and other workflows offline` |
| WN-4 | Dismisses the invitation without opening it, then restarts with the same settings | The guide stays closed and the invitation stays dismissed. Existing settings survive | UI and disk | `whats new dismiss survives a restart without opening the guide` |
| WN-5 | Opens the guide from the account menu after dismissal, then clicks Close | The menu yields to the guide, and closing it leaves the sidebar quiet | UI tree | `whats new remains available from the account menu` |
| WN-6 | Starts with an unsent draft, opens the guide, types, presses Escape, then switches tabs and back | Text stays out of the draft while reading. The chat, tab and prompt survive. Reading retires the invitation | UI and state | `whats new owns input and leaves the current draft intact` |
| WN-7 | Scrolls the guide in a short window | The instructions move, later steps become reachable and Close remains usable | UI tree | `whats new scrolls in a short window` |
| WN-8 | Opens the guide over a synthetic draft in a window and fullscreen, then closes it | Both layouts show the comparison instructions. Escape returns to the same draft | Scene | `apps/nano/scenes/whats-new.json` |
| WN-9 | Uses Tab and Shift-Tab while reading, then Return | Focus stays on Close and Return closes only the guide | UI tree | `whats new keeps keyboard focus on Close` |
| WN-10 | Presses Command-Return while reading over a draft with a connected synthetic engine | The engine receives no request and the draft stays intact | UI and engine | `whats new blocks modified Return from sending a draft` |
| WN-11 | Presses Escape as a raw key event instead of a shortcut | The guide closes and the composer regains focus | UI tree | `whats new closes on a raw Escape key event` |
| WN-12 | Restarts in Zen after opening the guide | The invitation stays dismissed. Right-clicking the account row opens a menu that can reopen the guide | UI and disk | `whats new reopens from the Zen account row after a restart` |

From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -j3 -Dtest-filter="whats new"`
and `../../scripts/heavy-build.sh zig build snap -j3 -- scenes/whats-new.json /tmp/whats-new`.
Repeat the scene with `dark` set to true for Codegraff Dark. For before
screenshots use the same scene up to the first snapshot in each layout.

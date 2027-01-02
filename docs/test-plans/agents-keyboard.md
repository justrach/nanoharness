# Keyboard access in Settings › Agents

Run `../../scripts/heavy-build.sh zig build test -Dtest-filter='Agents keyboard:'` from `apps/nano`. All cases use nanoui's headless tester with synthetic devices and an engine that records requests and holds its replies. Each test name starts with `Agents keyboard: `.

| Id | The user | Then | Layer | Test |
|---|---|---|---|---|
| AK-1 | Opens the device menu, presses Escape and reopens it with Space | Settings stays open. Down moves to Bench and Return switches to it. | UI tree | `device opens, cancels, then switches with Down and Return` |
| AK-2 | Starts with automatic titles, opens the harness list, cancels, then picks Graff | The model trigger is disabled. Escape keeps Settings open. Return sends one save and disables the trigger while saving. | UI tree and RPC | `title harness picker handles Escape before Settings and saves once` |
| AK-3 | Opens the model list for Graff and chooses Demo Small | A single save names Graff and the chosen model. | UI tree and RPC | `title model picker chooses the model for its harness` |
| AK-4 | Moves left from Workspace, then presses Space | Only Space sends a change to Read only. The group is unavailable during the save. | UI tree and RPC | `autonomy moves focus before committing once with Space` |
| AK-5 | Starts at a custom 65% and browses with End, Home and Right | The group has one Tab stop with no false selection. Enter sends 50% once. | UI tree and RPC | `compact context preserves custom choice until Enter` |
| AK-6 | Presses End on a Mac capped at 16K, confirms, then starts the server | Focus skips the unavailable sizes. Enter commits 16K. No size remains interactive while running. | macOS UI tree | `NanoAttention context skips unavailable RAM and locks when running` |
| AK-7 | Focuses Title harness below a 540-point window, then presses Enter | The page reveals the trigger, then both Automatic and Graff, without a manual scroll. | UI tree | `a short window reveals the title trigger and its open choices` |
| AK-8 | Tabs to the device, opens it with Enter, presses Down and Return | The device changes from Studio Mac to Build machine. | macOS offscreen | `scenes/settings-agents-keyboard.json` |
| AK-9 | Highlights another device and presses Tab | Focus advances, the menu closes and the current device stays selected. | UI tree | `Tab leaves the device menu without redirecting the next action` |
| AK-10 | Highlights another title harness and presses Tab | Focus advances without a save. | UI tree and RPC | `Tab dismisses the title menu without saving the highlighted choice` |
| AK-11 | Sends an unmodified Escape key event in each chooser | Focus stays on its trigger. Neither a device switch nor a save is sent. | UI tree and RPC | `raw Escape backs out of each chooser without leaving Settings` |
| AK-12 | Presses Down as a shortcut and Return as a key event | The device changes to Bench. | UI tree | `raw Return chooses a device after a Down shortcut` |
| AK-13 | Types a space to open the title list, then presses Down and types a space | One save selects Graff. | UI tree and RPC | `typed Space chooses the highlighted title harness` |
| AK-14 | Scrolls past Access in a 540-point window, then moves focus from Workspace to Read only | The current setting’s explanation and the focused option both fit in the viewport. No change is sent. | UI tree and RPC | `a short window reveals the explanation below Access` |

Access already uses the shared keyboard group. AK-4 checks that it keeps working, and AK-14 starts below it because Access now appears near the top of the page.

Run AK-8 from `apps/nano` on macOS with `../../scripts/heavy-build.sh zig build snap -- scenes/settings-agents-keyboard.json /tmp/agents-keys`. The scene tabs through the navigation column and switches devices entirely from the keyboard. The scene includes the About tab in its navigation count.

## Breaker results from the original implementation

Five mutations tried, five killed, zero surviving. Each change was applied alone, then restored byte for byte.

| Mutation | Caught by |
|---|---|
| Stop before the last enabled choice in a group | AK-5, AK-6 |
| Treat Left as Right | AK-4 |
| Disable the context size exactly equal to available capacity | AK-6 |
| Suppress opening the device menu | AK-1 |
| Suppress scrolling to new keyboard focus | AK-7 |

AK-9 through AK-14 exercise leaving open lists, different native key-event paths and a short viewport. AK-9 showed that a device menu could stay open after Tab moved focus. Windows and GTK deliver unmodified Return and Space differently from shortcut events. AK-12 and AK-13 reproduced a menu closing with no selection in those cases. AK-14 exposed the explanation below the bottom of the viewport. AK-10 and AK-11 already passed. All four defects were reproduced against the initial keyboard implementation before the follow-up fixes.

All 13 UI tests passed 20 consecutive runs after the fixes. The macOS tester supplied both shortcut events and the plain key and text events used on Windows and Linux.

## Control review

| DESIGN.md requirement | Check |
|---|---|
| It works | Enter and Space open the device and title pickers. The three groups use arrows, Home and End to browse before committing. AK-1 through AK-6 check the resulting target, requests or next local context. |
| It says what is true | A custom compaction percentage leaves every preset unselected. RAM limits and a running server disable the unavailable context sizes. |
| One action, one control | The existing triggers and pills handle pointer, keyboard and accessibility activation. Each choice group has one Tab stop. |
| Errors help | The Agents RPC tests force offline, failed send and allocation failures. The settings error strip keeps the cause and the controls permit another attempt. |
| State stays put | Browsing does not save a selection. Escape dismisses the picker without leaving Settings. No draft, pane or attachment handling changed. |
| Text behaves natively | No text input, selection, clipboard or system text service changed. |
| Markdown and math render | None of these selectors displays formatted transcript content. |
| Status is honest | The confirmed value stays selected during keyboard browsing. An unconfirmed save never reports success. |
| Window and fullscreen | Compare the controls at 1280 × 915 in a window and fullscreen in Codegraff Light, Codegraff Dark and Catppuccin Mocha. AK-7 also checks the viewport at 540 points high. |
| Evidence is synthetic | The tests use fictional devices, fixed agent lists and recorded requests. The scene uses Studio Mac and Build machine. |

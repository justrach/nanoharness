# Keep awake while agents work

Settings → Agents uses the selected computer's existing engine preference.
The Mac can sleep normally when all agents stop working or wait for input.
Its display can sleep during work. The setting does not override lid sleep,
manual sleep, shutdown or an empty battery.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| KA-1 | Opens Agents and clicks the switch twice before the engine answers, then switches it off | The caption explains battery and lid behaviour. Only one write goes out while waiting. The switch follows each confirmed answer. Local calls omit the target. | UI and RPC | `keep awake uses only confirmed state and sends one request per change` |
| KA-2 | Launches against unsupported, malformed and supported engine replies | Only a supported, well-formed reply offers a switch. A saved on setting appears selected without any write. | Rule and state | `keep awake hides unsupported and malformed replies and reads the saved preference on launch` |
| KA-3 | Tries to turn the setting off while the computer is offline, then tries again | The failure is visible, the confirmed setting remains on and a successful retry clears the error. | Failure | `keep awake reports a refused save and lets the user retry` |
| KA-4 | Chooses another computer and switches back before that computer's save completes | Both read and write target the selected computer. The old reply cannot put a switch on an unsupported computer. | Routing and state | `keep awake targets the selected device and ignores a late save after switching` |
| KA-5 | Views the enabled setting on a synthetic Mac, enters fullscreen and tries turning it off twice | Both layouts explain battery use. The first save reports an offline error. The second clears the error and switches the setting off. | Scene | `apps/nano/scenes/keep-awake.json` |
| KA-6 | Searches settings for “keep awake”, “sleep” or “battery” | The keep-awake row in Agents is the first result for each query. | Rule | `keep awake and sleep searches find Agents` |
| KA-7 | Reopens Settings, tries the switch while disconnected and reconnects | Each new visit or connection reads the current preference. An offline click sends no write. | State and RPC | `keep awake reloads on reopening and reconnecting and cannot save while disconnected` |
| KA-8 | Encounters a permission error with Arabic text and presses Enter on the named retry button | The error names the failed read and shows the reason. Retry reads the setting once, restores the switch and clears the error. | Failure and keyboard | `keep awake names the failed read and retries from the keyboard` |
| KA-9 | Presses Enter on the switch, receives a malformed reply and clicks to retry | The switch retains its confirmed state. The error clears when the retry succeeds. | Failure and RPC | `keep awake preserves the confirmed switch after a malformed save reply` |
| KA-10 | Views Agents in a 760-point window with a 400-point sidebar and a 500-point window with a 224-point sidebar | The title wraps and leaves space for the switch within the row. | UI layout | `keep awake wraps the title beside the switch in a narrow settings pane` |
| KA-11 | On macOS, work continues in one chat while another waits, then all work pauses and resumes | `pmset` reports this process's idle system sleep assertion only during active work with the setting on. Shutdown releases it. | Native macOS | `the_assertion_follows_the_setting_and_working_chats` |
| KA-12 | Searches for “battery” and presses Return on an unsupported computer | The page explains why the setting is unavailable and sends no write. | UI and keyboard | `keep awake search explains why the selected computer has no switch` |
| KA-13 | Returns to Agents directly from an update after another client changed the setting | The switch reflects the new value. | State and RPC | `keep awake refreshes after returning directly from agent updates` |

The engine already tests the default and persistence in
`keep_awake_is_off_by_default_and_persists_to_its_watchers`, concurrent
work and waiting for input in `keep_awake_follows_work_setting_and_owner_lifetime`,
and the macOS assertion in `the_assertion_follows_the_setting_and_working_chats`.

## Mutation and attack results

On the initial desktop implementation, 4 mutations tried, 4 killed after
strengthening KA-4, 0 surviving. Each run changed one condition and restored
the original source afterward.

| Mutation | Result |
|---|---|
| Invert the engine support flag | KA-1 through KA-4 failed. |
| Reverse both comparisons in the reply ID check | Initially survived. KA-4 now catches the stale switch. |
| Remove the reply ID check entirely | Initially survived. KA-4 now catches the stale switch. |
| Allow a switch with no pending call while disconnected | KA-7 failed on the enabled state. |

KA-4 could deliver the old save while the new read was still queued. The
new read then overwrote the bad value before the assertion. KA-4 now
advances the test clock and confirms the read completed first.

With the original implementation restored, the filtered run passed 26 of
28 tests. KA-8 found no named retry button after a failed read.
KA-10 found a single-line title in the narrow pane. KA-7 and KA-9 passed.
Reproduce from `apps/nano` with
`../../scripts/heavy-build.sh zig build test -Dtest-filter='keep awake'`.
These UI tests use a synthetic engine and do not exercise physical sleep
or the battery.

The follow-up fix gives Retry loading a keyboard action and an accessible
name. The title and caption wrap beside the switch. All 28 filtered tests
passed in 20 consecutive runs. The engine's macOS test separately checks
that the working chat's assertion appears in `pmset -g assertions` and
disappears when the setting is disabled or the engine shuts down.

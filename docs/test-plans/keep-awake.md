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
| KA-5 | Views the enabled setting on a synthetic Mac, then enters fullscreen | Agents shows the same setting and battery guidance in both layouts. | Scene | `apps/nano/scenes/keep-awake.json` |
| KA-6 | Searches settings for “keep awake” or “sleep” | Both queries find Agents and neither jumps to Computer Use. | Rule | `keep awake and sleep searches find Agents` |

The engine already tests the default and persistence in
`keep_awake_is_off_by_default_and_persists_to_its_watchers`, concurrent
work and waiting for input in `keep_awake_follows_work_setting_and_owner_lifetime`,
and the macOS assertion in `the_assertion_follows_the_setting_and_working_chats`.

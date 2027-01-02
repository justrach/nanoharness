# Desktop settings discovery

Run `../../scripts/heavy-build.sh zig build test -Dtest-filter="settings discovery:"` from `apps/nano`. The UI fixture opens Files in a synthetic 900 × 540 workspace. Each jump verifies the actual page heading inside its scroll viewport after the result has disappeared. The Mac-specific case opens the Computer Use card without requesting permissions or enabling input.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| SD-1 | Opens existing profile or provider settings | The two destinations have distinct names under the correct groups. Existing section keys and other saved preferences still work. | UI and preferences | `settings discovery: profile and provider labels keep saved sections and preferences` |
| SD-2 | Searches for account and presses Down then Return, searches again with Command F and presses Down, Up, Return | The provider accounts page opens first, then the profile. Arrows alone leave the search focused. | UI | `settings discovery: Down opens provider accounts and Command F then Down Up opens the profile` |
| SD-3 | Moves down and finishes typing account | Return opens the first matching destination. | UI | `settings discovery: editing the query resets selection even when both results still match` |
| SD-4 | Presses Return on an empty result list, then Escape | Return preserves the page and query. Escape clears and refocuses. Escape from an empty search exits. | UI | `settings discovery: Return on no matches stays put and Escape clears before closing` |
| SD-5 | Searches for autonomy and clicks Access | Its heading is visible. The chosen permission and model remain unchanged. | UI and state | `settings discovery: searching autonomy and clicking Access reveals its card in a short window without changing access` |
| SD-6 | Searches for session titles and presses Return | The matching card comes into view with the confirmed model intact. | UI and state | `settings discovery: Return on session titles reveals the title card without changing the model` |
| SD-7 | Searches for theme and presses Return | Theme comes into view in Appearance with both palettes unchanged. | UI and state | `settings discovery: Return on theme reveals the Theme heading and keeps the current palette` |
| SD-8 | Searches for screen recording on Mac and presses Return | Computer Use appears first, with input and whole-screen access still off. | UI and state | `settings discovery: Return on screen recording keeps the direct Computer Use route` |
| SD-9 | Searches for Conversation with mixed case and surrounding spaces, then conversation width | The exact title leads to Conversation. The longer phrase reveals the Conversation width row. | UI | `settings discovery: exact Conversation heading and Conversation width row open separately` |
| SD-10 | Enters an unmatched Arabic phrase and presses raw Return, Escape, then searches account with raw Down and Return | The first Return preserves the query. Escape clears it, then the next search opens Provider accounts. | UI | `settings discovery: raw arrows and Return select a second result after an empty search` |
| SD-11 | Selects the second result, clicks Clear, then retypes account and presses Return | Search regains focus. The first result opens. | UI | `settings discovery: clearing by pointer resets the cursor and hands typing back to search` |
| SD-12 | Searches for USAGE and presses Return | Usage opens ahead of a mention in the Provider accounts description. | UI | `settings discovery: the Usage page outranks usage inside a section description` |
| SD-13 | Searches for archived and presses Return | The selected Archived sessions row is visible in a short navigation rail. | UI | `settings discovery: returning from search reveals the selected section in a short rail` |
| SD-14 | Opens Provider accounts at 640 × 600 in a window and fullscreen | The device switcher fits inside the page in both layouts. | UI | `settings discovery: the provider device switcher stays inside the page at 640 points` |
| SD-15 | Searches by task or alias with local and remote devices | Hourly updates leads to About and remote control leads to Devices. Dictation appears only on a supported local device. | Rule | `settings discovery: task words resolve to available controls only` |
| SD-16 | Searches from Files, jumps twice and chooses the second account result | Return dismisses results, reveals the requested cards and opens Provider accounts. | macOS offscreen | `scenes/settings-discovery.json` |
| SD-17 | Resizes Appearance in Light and Dark, windowed and fullscreen | Controls stay in their cards and wide rows keep their horizontal layout. | UI | `appearance: narrow controls stay inside each card in light and dark` |
| SD-18 | Opens the theme menu, presses Command F, searches account and chooses the second result | Search takes the arrows and Return. Provider accounts opens. The theme stays the same. | UI and macOS offscreen | `settings discovery: Command F takes the keys from the theme menu without changing the palette` and `scenes/settings-search-overlays.json` |

## Reproducing the scenes

From `apps/nano`, run each scene separately.

```sh
../../scripts/heavy-build.sh zig build snap -- scenes/settings-discovery.json /tmp/settings-discovery
../../scripts/heavy-build.sh zig build snap -- scenes/settings-search-overlays.json /tmp/settings-search-overlays
```

SD-18 covers a conflict found in the initial implementation. The search field accepted typing while the theme menu kept handling arrows and Return. At step 15 the query was still visible because Return had changed the palette. The scene checks both the destination and the palette on returning to Theme.

## Control review

| DESIGN.md check | Evidence |
|---|---|
| It works | SD-2, SD-5 and SD-16 exercise keyboard and pointer routes through the real navigation. |
| It says what is true | Profile & sync and Provider accounts distinguish CodeGraff identity from agent credentials. SD-15 checks availability. |
| One action, one control | The same sidebar shows sections or filtered results. Each row has one keyboard and accessibility target. |
| Errors help | SD-4 and SD-10 keep the query editable on no match, with suggested terms and Clear. |
| State stays put | SD-1 verifies saved section keys. SD-5 through SD-8 verify the model, palette and access settings after jumps. Only the section is saved. |
| Text behaves natively | The search field keeps its native editing and composition handling. Navigation keys act only on a focused query. |
| Markdown and math render | This change uses plain UI labels and leaves the message renderer unchanged. |
| Status is honest | Selection indicates a destination. It neither enables a permission nor applies a model change. |
| Window and fullscreen agree | SD-14 and SD-17 check controls inside their bounds. SD-17 exercises Light and Dark in each layout. |
| Synthetic and reproducible | The fixtures and both scenes use made-up settings and replies. No live device, agent or account is needed. |

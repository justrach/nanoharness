# Desktop About & Updates

Run `../../scripts/heavy-build.sh zig build test -Dtest-filter='settings about:'` from `apps/nano`. These offscreen UI tests use only synthetic devices, local preferences and injected update state. They never check the live feed, install software or restart the app.

| ID | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| SA-1 | Scrolls the sidebar in a 900 × 520 window and clicks its bottom shortcut | One accessible About & Updates control stays anchored at the bottom and opens the updater. | UI and scroll | `settings about: the bottom shortcut stays visible while the short sidebar scrolls` |
| SA-2 | Searches for updates, presses Return and disables automatic updates | About shows the build version, update action, automatic check information, preference and release notes. Opening it leaves the saved choice alone. The switch changes that preference. | UI and state | `settings about: searching for updates opens app version, preferences and release notes` |
| SA-3 | Opens Devices | Remote control and connected computers remain, with no duplicate app updater. | UI | `settings about: Devices retains remote controls and no longer offers app updates` |
| SA-4 | Restores the saved About section, receives a newer release and finishes staging it | Existing section keys and unrelated preferences survive. Restart appears only when the newer version is ready. | UI and state | `settings about: saved section key opens About and restart appears only after staging` |
| SA-5 | Tabs from Check for updates to the automatic setting and presses Space, then Return | Space disables it and Return re-enables it. Focus remains on the same named control and its accessible state follows the preference. | UI and state | `settings about: Space and Return toggle the automatic setting once each` |
| SA-6 | Uses the installed build’s release notes | The link names the installed version’s release tag. The test inspects the URL without opening a browser. | Rule | `settings about: release notes target the installed version tag` |

## Before implementation

All four tests compiled and failed on the original desktop page. SA-1 found no pinned row, SA-2 opened Devices, SA-3 found Check for updates on Devices, and SA-4 found no saved About section. The other 19 tests in the filtered run passed.

## Breaker results

Five mutations tried, five killed, zero surviving. Each ran alone and the file was restored byte for byte after the run. Redirecting release notes survived the first four tests. SA-6 caught it on the repeat run.

| Mutation | Caught by |
|---|---|
| Show a second About shortcut inside the scrolling list | SA-1 |
| Send About search results to Devices | SA-2 |
| Add the local app updater to Devices alongside remote control | SA-3 |
| Show Check for updates in place of Restart after staging | SA-4 |
| Link to the latest release instead of the installed tag | SA-6 |

SA-5 exercised the keyboard path through the automatic update row. The initial implementation handled pointer clicks but consumed Space while drawing the focus ring, leaving automatic updates enabled. The release notes URL was correct in the unmodified implementation.

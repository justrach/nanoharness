# Sidebar navigation, activity and search

Use synthetic rows and the real sidebar in `tests_ui_desktop_sidebar_composer.zig`. The project selector, grouping, session ordering and stored activity keys should stay intact.

| ID | User task | Expected result | Test |
|---|---|---|---|
| SB-1 | Start with a blank local draft in grouped or single-list mode | “No sessions yet” includes a next step. No fake session or disclosure appears. | sidebar refinement: first message guidance |
| SB-2 | Narrow “Last active” from All to 7 days, then 24h | The controls fit the minimum width. Older rows disappear and an empty result explains how to return. All restores the list. | sidebar refinement: activity filters and recovery |
| SB-3 | Keep a chat open while filtering a compact list | Selection stays put and switching to Zen hides the developer filters. | sidebar refinement: compact list keeps selection |
| SB-4 | Compare normal and fullscreen chrome in Codegraff Light and Dark | Inspect empty, populated and filtered states at 960 × 780 and 1440 × 960, with the fullscreen sidebar docked. | sidebar refinement: synthetic screenshots |
| SB-5 | With 24h selected, switch to an empty project while another project has older chats | The empty project shows “No sessions yet”. All keeps it empty until the project filter is cleared. | sidebar refinement: another project's older chats cannot cause a recovery hint |
| SB-6 | Restore 3 days or 30 days from the full activity menu | The active range replaces 7 days and reflects the visible chats. Clicking it keeps the range, and All restores the default shortcut. | sidebar refinement: menu activity ranges remain visible and selectable |
| SB-7 | Find session search at 224 and 300 points in Developer and Design | A single accessible 32 × 32 Search sessions button sits beside All projects. Clicking opens search, Escape closes it and the project menu still works. | sidebar refinement: search sits beside the project selector |
| SB-8 | Hover a long project name and start a session in that group | A folder precedes the name. Its text stays clear of the 32 × 32 accessible plus button. Clicking the button targets the correct project and keeps the group open. | sidebar refinement: project action reserves space and starts in its project |
| SB-9 | Switch between compact rows, then let the selected session start working | The selected title alone uses medium weight at rest. Its starting position stays fixed as work begins. | sidebar refinement: compact emphasis follows the selected session |
| SB-10 | Search for an older session while 24h is selected | “Searching all dates” replaces the date controls while filtering. Clearing the query restores 24h and hides the older row again. | sidebar refinement: search covers all dates and restores the activity window |
| SB-11 | Inspect a busy sidebar and hover a project in both themes and window sizes | Verify the pinned, working, waiting, failed and archived rows, multiple groups and long names. The hover action must leave the layout steady. | sidebar refinement: synthetic screenshots |
| SB-12 | At minimum width, click the edge of the Chat history button and press Escape | History opens from outside the icon, the account menu stays closed, and the draft survives dismissal. | sidebar refinement: footer history accepts an edge click and Escape preserves the draft |
| SB-13 | Find “reading” at the end of a long title with an emoji before the match | Both compact and expanded results show “Reading list”. Return opens the original session. | sidebar refinement: a search result shows the matched word beyond the title prefix |
| SB-14 | Filter older chats, click the magnifier, type “Walking”, and press Escape twice | The results cover all dates. The first Escape restores 7 days and the second closes search. All restores the original rows. | `scenes/sidebar-activity.json` |
| SB-15 | Capture a native first frame on macOS using a disposable Developer profile | Each process writes a PNG and exits successfully. The updates timer and explicit startup check stay idle in snapshot mode. | `scripts/test-nano-snapshot.py` |

### Sidebar simplicity

| ID | User task | Expected result | Layer | Test |
|---|---|---|---|---|
| SB-16 | Open Zen at 224 and 300 points and click the far edge of All projects | New chat, Search, Pull requests and All projects share an aligned, flat, accessible 32-point row. The project menu opens. | UI tree | `sidebar simplicity: Zen navigation has four aligned full-width buttons` |
| SB-17 | Hover a two-day-old Zen chat | At rest a single Graff mark identifies the chat. The tooltip shows the age and the title stays put. | UI tree | `sidebar simplicity: Zen keeps one harness mark and reveals time on hover` |
| SB-18 | Start a Codex run beside an idle Graff chat in Zen and compact Developer | The working indicator appears alongside the correct mark. Both titles stay aligned. | UI tree | `sidebar simplicity: working chats keep their own harness and title position` |
| SB-19 | Select a compact Developer chat and switch from harness marks to project icons | Idle chats have no dots or selection bars. The visible icons follow both settings. | UI tree | `sidebar simplicity: compact Developer leaves idle rows clear and honors identity settings` |
| SB-20 | Open three workspaces while a chat needs input | Each workspace shows its own harness and a status dot appears to the right of the waiting chat title in the list. | UI tree | `retention 194 open workspace rows use each chat harness mark` |
| SB-21 | Resize the Zen sidebar to 256 points and use chat history | The project button spans the card with eight points of padding on each side. Back and Forward still work. | UI tree | `zeron sidebar layout, titlebar back/forward navigation, and smooth disclosure collapse` |
| SB-22 | Turn off Compact in Zen and change Agent icon, Project icon and Last updated | Each option updates the matching part of a chat row. | UI tree | `sidebar simplicity: Zen honors the displayed row options with Compact off` |
| SB-23 | Search for “guide” in Zen and hover the matching title | The hint separates Field guide from the harness, identifies Graff, synthetic-notes and the two-day age, and leaves the title clear. | UI tree | `sidebar simplicity: hovering a Zen search result reveals its full context` |
| SB-24 | Pause over the harness mark beside Walking route and click the mark | The hint identifies Graff. The click opens Walking route. | UI tree | `sidebar simplicity: clicking the harness mark opens its chat` |
| SB-25 | Shorten a Zen window until the chat list overflows above Archived | The list has a short fade at its hidden edge. | UI tree | `sidebar simplicity: the scrolling chat list fades above Archived` |

Before implementation, SB-16 through SB-19 all failed in the desktop test runner. The navigation buttons lacked accessible names, a project letter was always visible in Zen, the working indicator replaced the harness mark and a compact idle row still drew a dot. The other 16 tests in the filtered run passed.

Run from `apps/nano` with a new output directory for each revision.

```sh
mkdir -p /tmp/sidebar-review
NANO_SNAP_DIR=/tmp/sidebar-review ../../scripts/heavy-build.sh zig build test -Dtest-filter="sidebar refinement"
../../scripts/heavy-build.sh zig build test -Dtest-filter="sidebar simplicity:"
../../scripts/heavy-build.sh zig build snap -- scenes/sidebar-activity.json /tmp/sidebar-review/scene
../../scripts/heavy-build.sh zig build snap -- scenes/sidebar-simplicity.json /tmp/sidebar-review/zen
```

The Zen scene pins Launch checklist, pauses over the title and the Codex
mark for Field notes, clicks the mark and searches across both projects.
On the first implementation the click at (30, 384) left Reading lists open.
Changing only the horizontal coordinate to 85, inside the title, showed
the Field notes prompt and returned both search results.

## Mutation and interaction checks

### Sidebar simplicity

| Check | Result before correction |
|---|---|
| Skip the harness mark only while a chat is working | SB-18 caught the mutation. The Codex mark count fell from one to zero. |
| Change the icon preferences with Compact off | SB-22 found a harness mark after Agent icon was turned off. |
| Pause over a search result | SB-23 found no details tooltip. |
| Click the mark after reading its tooltip | SB-24 found that the click left the chat unselected. |
| Shrink the chat list above Archived | SB-25 measured positive scroll overflow with no edge fade. |

The mutation affected working chats only. SB-22 through SB-25 used idle chats
and reproduced independently of that change. The run passed 19 of 24 checks.
The production file was restored and verified against its original SHA-256.

After the corrections, all 24 focused checks passed. The native scene
opened Field notes by clicking its harness mark at (30, 384). Its title
hint now identifies the harness and project beside the sidebar, leaving
the row actions visible. Search returned the two matching chats. Both
Codegraff appearances were checked in windowed and fullscreen layouts
for the list, grouped projects, hover actions, search and empty state.

### Activity and filters

| Temporary change | Original suite | Final coverage |
|---|---|---|
| Route 7 days to All | Caught | SB-2 and SB-3 |
| Treat a chat from another project as hidden by recency | Survived | Caught by SB-5 |
| Display 7 days for a saved 3-day or 30-day range | Survived | Caught by SB-6 |

All three mutations were reverted and the production source checksum verified.
The two added cases also exercise switching projects without losing the time
filter, selecting the same range twice and restoring All at 224 points.
The first filtered suite passed all 21 tests.

### Search, selection and footer

| Temporary change | Original suite | Final coverage |
|---|---|---|
| Show the all-dates scope as soon as search opens, even for an empty query | Caught | SB-10 |
| Render the selected compact session title in regular weight | Caught | SB-9 |
| Keep the Chat history button but remove its action | Survived | Caught by SB-12 |

The second pass caught all three mutations. Each failed only its intended
case. The production checksum matched after restoration and the filtered
suite passed with the new footer test in place.

## Control and surface review

The checks below follow [the desktop interface standards](../../DESIGN.md#what-every-control-and-surface-owes-the-user).

| Standard | Evidence |
|---|---|
| 1. It works | SB-2, SB-7, SB-8, SB-12 and SB-16 exercise the date control, project menu, search, project action and history. The footer mode and account tests cover the remaining navigation. |
| 2. Labels describe the current state | SB-6 and SB-10 distinguish the saved range from the all-dates search. SB-13 shows why a long title matched. SB-17 checks the age on hover. SB-18 and SB-20 track the harness that owns each chat. |
| 3. Each action has one home | Developer and Design have one session-search button beside the selector. Zen has one set of four aligned actions. Its project button opens the same menu as the grouped view. The title bar creates a workspace and the project action targets one project. |
| 4. Errors help | SB-2 and SB-5 distinguish hidden history from an empty project. The existing error detail remains in the transcript. |
| 5. State stays put | SB-3, SB-9, SB-10 and SB-12 check selection, activity range, draft retention and Escape. The offscreen group test jumps 1,000 projects while preserving the row position. |
| 6. Text behaves natively | The existing search field handles typing and Escape in SB-14. SB-13 preserves the original UTF-8 title when shortening the displayed match. Transcript and composer selection handling are unchanged. |
| 7. Markdown and math render | Only navigation labels use the match excerpt. No changes to message rendering. |
| 8. Status is honest | SB-11 shows pending input, errors and activity. SB-18 to SB-20 keep the harness visible when work starts, put activity at the far end and leave idle rows clear. Selected rows use a neutral fill and medium title weight. |
| 9. Window and fullscreen agree | SB-4 and SB-11 cover windowed and docked fullscreen views with both Codegraff themes. SB-16 checks the button geometry at the minimum width and at 300 points. |
| 10. Reproducible evidence | The desktop sidebar fixture and native scene use synthetic projects, titles and dates. The scene has 14 assertions and saves the list, filtered list, search and restored list. |

## Native capture check

Run `python3 scripts/test-nano-snapshot.py <path-to-debug-harness-nano>` from
the repository root on macOS. The command uses five new temporary profiles.
It needs neither a running engine nor an account.

Before the fix, a one-shot process could finish writing a PNG and exit with
signal 11. The same failure occurred on the earlier build. LLDB showed
`view_updates.tick` starting a release request during the first window
layout. The URL session was still collecting response headers while the
main thread tore down the allocator. Native snapshots now skip that
background work from the first layout onward. A regular launch keeps both
startup and periodic checks.

The regression reproduced before the fix. Five captures passed against
the rebuilt executable and five against the installed, signed preview.
The native sidebar scene passed all 14 assertions, and the focused Zig run
passed all 27 tests. The desktop project creation test locates the project
button by its accessibility label, role and parent and checks the full
32 × 32 target before verifying both sessions.
After the sidebar changes, the complete desktop suite passed 1,842 tests
and skipped seven. The proof check verified 20 Lean modules and 1,042 UX
witness rows.

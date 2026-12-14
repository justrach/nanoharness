# Docked sidebar and chat

The docked sidebar fills the window from the toolbar through the footer. The chat reaches the right and bottom edges. A thin divider follows the two left corners of the chat, with sidebar color visible around each curve.

| ID | User action | Expected result | Layer | Test |
|---|---|---|---|---|
| JS-1 | Hide a 256pt sidebar | The chat starts at 256pt when docked, 131pt halfway through and 6pt when hidden. Outer margins grow from 0pt to 6pt. | Rule | `zen frame geometry: joined sidebar fills the window below the 42pt header` |
| JS-2 | Open a chat in Light and Dark, enter fullscreen and press ⌘B | The toolbar and sidebar share a fill from the top-left corner to the bottom. Both fills meet at one 1pt rule. No border remains along the bottom or right outside the curve. | Pixels | `joined sidebar meets both rounded chat corners without a gap in a window and fullscreen` |
| JS-3 | Change the width to 224, 300 and 400pt across Zen, Design and Developer, resize the window and split horizontally | The first chat follows the sidebar edge even when the other chat is active. A 6pt gap separates the chat panes. The last pane ends at the window edge. | UI tree | `joined sidebar follows width changes but leaves a gutter between split chats` |
| JS-4 | Open Settings and return to two tabs | The first tab and the Settings page line up with the shared edge. A single chat has no stray tab above Settings or beside the device picker. | UI tree | `single Zen chat and settings stay flush with the joined sidebar without a stray tab` |
| JS-5 | In fullscreen, hover at the left edge and then dock the sidebar | A temporary sidebar floats above the chat. Docking reflows the workspace. | UI tree | Existing `fullscreen left-edge hover dwell` test |
| JS-6 | Open the synthetic Bookends project, pin a chat, switch chats and search | Both surfaces extend to the outer edges. Sidebar controls remain usable. Compare Light and Dark in a window and fullscreen. | Scene | `scenes/sidebar-simplicity.json` and fullscreen captures |
| JS-7 | Toggle the sidebar repeatedly using ⌘B | The exposed corners and the inset move together. The composer stays centered in its pane. | UI tree | Existing `Cmd+B` motion tests |
| JS-8 | Switch to Developer mode | The docked sidebar and chat fill the window while Developer controls remain visible. | UI tree | `developer mode uses the same joined sidebar as zen while keeping developer hierarchy` |
| JS-9 | Look above the chat header before and after entering fullscreen | Windowed chat and title bar have the same fill with a 1pt rule below the title. Fullscreen retains its black reveal handle. | Pixels | `joined sidebar meets both rounded chat corners without a gap in a window and fullscreen` |
| JS-10 | Hover a project, collapse it and reopen the sidebar | Pinned, project and Archived arrows stay aligned 16pt from the divider. | UI tree | `sidebar disclosure arrows stay aligned through hover collapse and Cmd+B` |
| JS-11 | With a 400pt sidebar, narrow a 774pt window by 6pt | The 340pt composer starts compact with aligned controls, then expands at the same text capacity threshold. | UI tree | `desktop parity composer alignment matches the reference and compact width budget` |
| JS-12 | Collapse and reopen the sidebar in a Zen chat, resize and enter fullscreen | The workspace shows one chat title. The device, history, mode and sidebar controls remain positioned and clear. | UI tree | `single Zen chat shows its title once and keeps device and sidebar controls aligned` |
| JS-13 | Open Settings with a draft, return with Escape, open another chat and switch back | Settings shows Back to chats with no lone chat label or active-tab target. Real tabs still switch and preserve drafts. | UI and state | `single Zen chat leaves no orphan tab in settings and restores its draft` |
| JS-14 | Open Computer Use from the Bookends chat | The name Reading lists disappears in Settings and returns on Escape. | Scene | `scenes/computer-use-discovery.json` |
| JS-15 | Open a single Zen chat, toggle the sidebar at 1200pt, then resize to 490pt with two devices | At full width the project and title sit between the controls in the 42pt bar and the transcript starts immediately below. At narrow width the 32pt in-pane header takes over. | UI tree and layout | `single Zen chat places project and title in the top bar when they fit` |
| JS-16 | Follow the left edge of the chat from the top of its title bar to the bottom, in both themes | The 12pt top and bottom corners reveal sidebar fill. A continuous 1pt stroke joins the two curves with no gap. In fullscreen the top curve begins below the black 38pt toolbar. | Pixels | `joined sidebar meets both rounded chat corners without a gap in a window and fullscreen` |

Run from `apps/nano` with synthetic data only.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="joined sidebar"
../../scripts/heavy-build.sh zig build test -Dtest-filter="single Zen chat"
../../scripts/heavy-build.sh zig build test -Dtest-filter="fullscreen left-edge hover dwell"
../../scripts/heavy-build.sh zig build test -Dtest-filter="Cmd+B"
../../scripts/heavy-build.sh zig build test -Dtest-filter="desktop parity composer alignment"
../../scripts/heavy-build.sh zig build snap -- scenes/sidebar-simplicity.json /tmp/joined-sidebar
../../scripts/heavy-build.sh zig build snap -- scenes/computer-use-discovery.json /tmp/joined-settings
```

## Control review

| DESIGN.md rule | How it applies |
|---|---|
| 1. Function | JS-5, JS-7 and JS-10 cover docking, toggling and collapsing. JS-13 switches tabs and opens Settings. |
| 2. Truthful wording | JS-12 through JS-15 show the selected chat title in the workspace and Back to chats in Settings. |
| 3. One action | A single Zen chat has one title. JS-4 and JS-13 keep the tab strip available when there are multiple tabs. |
| 4. Helpful failures | The frame changes only layout and paint. Computer Use keeps its connection test and permission guidance. |
| 5. State | JS-13 checks the draft across Settings and tab switches. Restart recovery for a new, unsent chat is outside this test. |
| 6. Native text | The title moves between two header positions. Transcript selection and composer editing use the existing controls. |
| 7. Markdown and math | The header displays a plain title. The transcript renderer is unchanged. |
| 8. Honest status | Open tabs describe navigation. The activity indicators still come from each chat's state. |
| 9. Window and fullscreen | JS-2, JS-9 and JS-16 compare the shared edge and both curves in Codegraff Light and Dark. JS-15 checks narrow windows. |
| 10. Evidence | Use the synthetic Bookends and Computer Use scenes in the commands above to reproduce the captures. |

## Mutation and layout checks

| Temporary change | Result |
|---|---|
| Widen the divider from 1pt to 2pt | JS-2 caught the extra stroke at the sidebar edge. |
| Restore the old window background above the chat | JS-9 caught the different color at the top edge. |

Both changes were reverted and the original source checksum was verified
after each run. All 21 focused checks then passed on 20 consecutive runs
of the restored binary.

The synthetic Bookends scene was also resized to 673 × 546 after closing
and reopening the sidebar. Its titles included Arabic, CJK, emoji, an
empty string and an 8,192-character string. All 16 captures across 1×
and 2× scale, windowed and fullscreen, Light and Dark, opaque and frosted
kept the same divider color along the straight edge and separate
sidebar and page colors along the bottom.

### Single chat title and Settings

The single-chat filter passed all 20 checks. Temporarily drawing the
Zen tab strip unconditionally in Settings restored the stray tab. JS-4
detected its clickable shape and JS-13 detected the chat title above
Settings. The other 18 checks passed. The original source was restored
and its SHA-256 checksum verified before releasing the build queue.
The clean binary passed all 20 checks in 20 runs with distinct seeds.

For JS-14 and JS-15, a synthetic chat used a long title mixing Arabic,
Chinese and emoji, two devices and an unsent draft. The window resized
through 760, 1000, 1200, 490 and 768pt in both themes. At each width
Computer Use opened without the stray tab and Escape restored the draft.
The project and title cleared the device control, moving below the
title bar at 490pt. Closing and reopening the sidebar preserved the title.

### Rounded chat corners

JS-16 sampled both chat corners in the synthetic Bookends scene at 2×.
The previous renderer showed the page color at all eight probes across
Light and Dark, windowed and fullscreen. The rounded renderer showed the
sidebar color at all eight. The 1pt divider remained between the two
fills at mid-height. Hiding the sidebar in a 1200 × 780 fullscreen
window restored the 1188 × 736 page at (6, 38) with a 12pt radius
and the original 9.5% white edge.

An independent JS-16 pass used the Computer Use scene at 811 × 613 and
1043 × 701, in Light and Dark at 1× and 2×. It followed the stroke one
pixel row at a time through both corners and along the straight edge.
All 28 docked captures had connected strokes and exposed the sidebar
color at both corners. The square-corner renderer failed both corner
checks on all 28 matching captures. At 1× a single pixel at the lower
join differed from the straight stroke by up to four RGB levels. The
stroke stayed visible there. At 2× the straight stroke was uniform.

The sidebar entry opened Computer Use, the one-turn switch and Test
connection were visible, and Escape restored the chat and unsent draft.
Both corners matched pixel for pixel after hiding and reopening the
sidebar in a window and fullscreen, and after returning to the initial
size. The renderer settles animations before saving a frame, so these
comparisons cover the endpoints only.

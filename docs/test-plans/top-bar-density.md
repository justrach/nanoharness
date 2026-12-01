# Test plan: top-bar density

A split tab keeps its focused pane's name; only the focused pane shows full
controls; a pane header sheds controls in a fixed order instead of shrinking
them; one "+N" overflow rule for the top row and every pane; a computer chip
only where it differs; a minimum pane width for new splits; tooltips on every
icon-only state; a state is never hidden by collapsing.

Rules in `apps/nano/src/top_bar_rules.zig` (`paneShed`, `rollUp`,
`splitFits`, `workspacePill`, `stateTip`), the motion vocabulary in
`apps/nano/src/motion_rules.zig` (`MotionToken`, `TopBarMotion`, `Tween`,
`split_reveal_s`), the view's tween store in `apps/nano/src/top_bar_motion.zig`,
the view in `apps/nano/src/view_tab_strip_render.zig` and
`view_tab_strip_menus.zig`. Proofs and witness rows in
`apps/nano/lean-proofs/Nano/TopBarDensity.lean` (`density_*` rows of
`ux_proof_vectors.csv`, replayed by `tests_ux_proofs.zig` and TBD-21). Tests
in `apps/nano/src/tests_ui_top_bar_density.zig`. All data is synthetic.

## The numbers

| Name | Value | Why |
|---|---|---|
| `min_pane_w` | 200 | A pane header needs `header_core` (77: inset, state mark, reserved chevron and close) + a 64 title + a readable computer chip (56) = 197. At 200 the composer keeps its send button and model chip on one line. 8 panes fit a 1920 window with the sidebar open (201.6 each) and a 16-inch MacBook Pro (1728) in fullscreen with it closed; a 1200 window holds 4 with the sidebar open, 5 with it closed. |
| `controls_reserve` | 46 | 6 gap + chevron 18 + 4 gap + close 18, always kept, so focus and hover never move a title. |
| `chip_min_w` | 56 | Icon and gap 13 + chevron and padding 18 + 25 of label. Narrower, a chip is dropped, never drawn as a bare glyph or a clipped label. |
| `tab_min_w` | 112 | Top-row tabs and pane tabs: state mark, about 12 characters, close. |
| `hysteresis` | 6 | A shed control comes back only with 6 more points than it needs. |
| Shed thresholds, focused pane, no inner tabs | project ≥ 195, computer ≥ 133 | `header_core` + 118 (both chips and their gap), + 56. With inner tabs the "+N" chip's 37 comes first: 232 and 170. |
| Inner tabs | each +115 once both chips fit | One inner tab beside both chips from 310; under that it goes to "+1". |

## Motion tokens

| Token | Curve | Time | Used by |
|---|---|---|---|
| `move` | ease-out quint, `1 − (1 − t)^5` (nanoui `Easing.quint_out`) | 240 ms (`split_reveal_s`, the ⌘D reveal's) | `tab_slide`, `more_chip_scale`, `more_list_grow`, `shed_control_scale` |
| `fade` | ease-out quint | 160 ms | `pane_controls_fade`, `shed_control_fade`, `more_chip_fade`, `more_list_fade`, `computer_chip_fade` |
| `swap` | ease-out quint (`view_kit.rollTextWhen`: its CSS Bézier `ease_out_quint`) | 250 ms (`roll_total_s`) | `split_title_swap`, `pane_count_tick`, `more_count_tick`, `state_mark_swap` |

The ⌘D / ⇧⌘D reveal itself is unchanged: `view.zig` reads its 0.24 s and
its curve from `motion_rules.split_reveal_s` / `splitRevealT`, the same
expression it had inline.

## Scenarios

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| TBD-1 | Rolls up every triple of session states | The result is at least each, is one of them, equals the strip's pairwise `louder`; Needs you wins over all | rule | `top bar density TBD-1: a roll-up is as loud as every member and is one of them, over all states` |
| TBD-2 | Nests pane → split tab → "+N" chip for every state | The chip is at least as loud as the deepest state | rule | `top bar density TBD-2: pane, split tab and +N chip each keep the loudest state below them` |
| TBD-3 | Narrows a pane from 900 to 0 with 0–4 inner tabs, with and without project and computer | Inner tabs go first, then the project chip, then the computer chip; named thresholds hold | rule | `top bar density TBD-3: a pane header sheds inner tabs, then the project chip, then the computer chip` |
| TBD-4 | Same sweep | A shown chip has its readable width; chevron and close keep 18; tabs + chip + slot add up to the pane | rule | `top bar density TBD-4: nothing is drawn below its normal size and the header adds up to its width` |
| TBD-5 | Same sweep, every focus and hover | The layout is identical; the title starts at the same x | rule | `top bar density TBD-5: focus and hover never move a pane's title` |
| TBD-6 | Wobbles the width a few points around every threshold | At most one change; nothing kept that doesn't fit; back clear of the margin it returns | rule | `top bar density TBD-6: a window dragged across a threshold changes the header once, never back and forth` |
| TBD-7 | Asks how many panes fit 1655, 935 and 1188 | 8, 4, 5; the refusal text | rule | `top bar density TBD-7: a split is refused when a pane would fall under the minimum width` |
| TBD-8 | Lists every top-bar motion | Each names `move`, `fade` or `swap`, none over 250 ms; `move` is the ⌘D time, `swap` the roll's | rule | `top bar density TBD-8: every top-bar motion names one of three tokens, none longer than 250 ms` |
| TBD-9 | Samples each token's tween | 0 at start, past 0.9 at half time (not linear), monotone, no overshoot, exactly 1 and settled at the end; an interrupt turns back from where it is; reduced motion and first paint jump | rule | `top bar density TBD-9: each token eases out, never overshoots, and rests exactly at its target` |
| TBD-10 | Samples the ⌘D reveal | 0.24 s, `1 − (1 − t)^5`, 1 under reduced motion; nanoui's `quint_out` is the same curve | rule | `top bar density TBD-10: the Cmd+D pane reveal keeps its 240 ms ease-out quint` |
| TBD-21 | Replays the Lean `density_tween` rows | The Zig tween matches every row to a thousandth and stops asking for frames when the row says so | rule / proof | `top bar density TBD-21: the tokens' tween matches the Lean witness rows` |
| TBD-11 | Splits "Alpha" with "Beta", then focuses Alpha's pane | The active tab reads "Beta" then "Alpha", with a "2" badge; no "Split · 2 panes" | UI tree | `top bar density TBD-11: a split tab reads as its focused pane's chat, with a pane count` |
| TBD-12 | Opens a new tab beside the split | The split tab reads "Beta" with a "2" badge; no "2 split panes" | UI tree | `top bar density TBD-12: an inactive split tab keeps its focused pane's title and count` |
| TBD-13 | Beta waits on the person; focus is on Alpha | The split tab's mark tooltip reads "Alpha · Needs you (⇧⌘J)" | UI tree | `top bar density TBD-13: a split tab's state is its loudest pane's, and its mark's tooltip says so` |
| TBD-14 | Hovers the unfocused pane, leaves, moves focus | Controls only on the focused pane, faded in on hover; no title moves or resizes; frames stop at rest | UI pointer | `top bar density TBD-14: only the focused pane shows its chevron and close; hover brings them in place` |
| TBD-15 | Splits a local and a remote chat, then both local | Each pane names its computer while they differ; then only the focused one; only it shows its project | UI tree | `top bar density TBD-15: a pane shows its computer only where it differs from the focused pane's` |
| TBD-16 | Presses ⌘D, then drops a chat on a split target, at 700 wide | No split, the same chat selected, the toast says why and times out; at 1200 ⌘D splits | UI keyboard / failure | `top bar density TBD-16: a split that would leave a pane too narrow is refused and says why` |
| TBD-17 | Narrows a 3-pane window to 420 and back | Still 3 panes throughout | UI state | `top bar density TBD-17: narrowing the window never closes a pane` |
| TBD-18 | Opens 3 more tabs in a pane, hovers and clicks its "+N", types "gam", presses Return | The chip holds the hidden tabs and their Needs you; tooltip names the count; the list is the pane's tabs, filtered as typed; Return opens Gamma | UI pointer / keyboard | `top bar density TBD-18: a pane's extra tabs go in its +N chip, which carries their loudest state and opens a filterable list` |
| TBD-19 | Opens 10 tabs, the second waiting on the person | The top row's "+N" tooltip names the count and Needs you | UI tree | `top bar density TBD-19: the top row's +N chip carries the loudest hidden state` |
| TBD-20 | First paint; hover under reduced motion; leave without it | Full strength on first paint; at once under reduced motion; mid-fade a frame later otherwise; still at rest | UI motion | `top bar density TBD-20: under reduced motion controls appear at once; on first paint nothing animates` |
| TBD-22 | Runs `zig build snap` on `scenes/top-bar-density*.json` | 2, 4 and 8 panes and 12 tabs, window and fullscreen, Codegraff Light and Dark | end to end | `scenes/top-bar-density.json`, `-light`, `-tabs`, `-tabs-light` |
| P-1 | Lean: roll-up monotone and a member; nested roll-up | `rollUp_ge`, `rollUp_mem`, `rollUp_nested` | proof | `Nano/TopBarDensity.lean` |
| P-2 | Lean: shed order, readable chips, conservation over 301 widths × 20 configurations; focus and hover don't reach the layout | `shed_cube_holds`, `title_ignores_focus_and_hover`, `title_x_fixed`, `controls_keep_hit_size` | proof | `Nano/TopBarDensity.lean` |
| P-3 | Lean: every threshold wobbled | `wobble_cube_holds` | proof | `Nano/TopBarDensity.lean` |
| P-4 | Lean: each token monotone, ≤ 1000‰, 0 at start, ≥ 900‰ at half time, exactly 1000‰ and no frame from its end | `tween_cube_holds` | proof | `Nano/TopBarDensity.lean` |

## Second pass: interaction

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| TBD-23 | Names a split tab whose focused pane is a new chat; sits a title over an empty chip row | The last titled pane's name, else any pane's, "New tab" only with none; the title 7 below the first line, 0 above chips | rule | `top bar density TBD-23: a split tab keeps a titled pane's name while its focused pane is a new chat` |
| TBD-24 | Presses ⌘D twice on "Alpha", then splits a tab of new chats | The tab reads "Alpha" with "2" then "3"; the new chats' tab reads "New tab" | UI keyboard | `top bar density TBD-24: Cmd+D never renames the split tab; its count ticks; New tab only when no pane has a title` |
| TBD-25 | Moves focus to the other pane, and back two frames later | One highlight is between the two headers, then turns from where it is; at rest none, and no frames asked | UI motion | `top bar density TBD-25: focus slides one highlight from pane to pane and retargets mid-way` |
| TBD-26 | Focuses an unfocused pane whose chip row is empty | Its title rises from 7 to 0 as its chips come; the other's sinks to 7; x unchanged | UI motion | `top bar density TBD-26: an unfocused title sits centred on its mark and rises as focus brings its chips` |
| TBD-27 | Makes a pane's computer the focused pane's | Its computer chip fades in place (between 0 and 1 two frames later), then is gone | UI motion | `top bar density TBD-27: a chip that goes fades in place before its room collapses` |
| TBD-28 | Presses ⌘D on a lone tab, then ⌘W | The tab's width is between the two-line tab's and the split pill's two frames in, both ways | UI motion | `top bar density TBD-28: the first Cmd+D morphs the tab into the split pill, and back when the split closes` |
| TBD-29 | Splits in fullscreen, then moves focus | Every caption names its chat; only the focused pane names its project, and it follows focus | UI tree | `split panes display each pane's own title, and the focused pane its project, in minimal full screen` (tests_ui_chat_context.zig) |
| TBD-30 | Runs the walkthrough's scene steps (`newTabChat`, `paneTab`, `sessionsNow`, `clickPrefix`) | A new tab with the chat; a new pane tab; the session's state changes; a missing text fails | snap | `walkthrough steps open tabs, pane tabs and change a session's state` (snap.zig) |
| TBD-31 | With 1, 3, 6 and 12 tabs, sidebar open and closed, Developer and Zen (2+ tabs), presses ⌘D then ⌘W | The active tab's x and the "+N" count are the same before and after each (one lane rule, `topRowLane`). Failed before the fix: 6 tabs, sidebar open, x 847 → 947 | UI | `top bar density TBD-31: opening or closing a split moves no top-row tab and changes no +N` |
| TBD-31w | TBD-31 laid out with Windows' caption room (`window_chrome.useMetricsOf(.windows)`) | The same: no tab moves, no "+N" changes | UI | `top bar density TBD-31w: with Windows caption buttons too, a split moves no top-row tab and changes no +N` |
| TBD-21b | Reads the witness rows with CRLF line ends, as a Windows checkout has them | Each row reads as with LF; a frame flag other than 0 or 1 is an error. Failed before the fix: `"1\r"` read as false | rule | `top bar density TBD-21b: a witness row reads the same with CRLF line ends` |
| TBD-33 | Runs the browse-style tab bar test with Windows' caption room | Order and highlight hold; tabs are found by their first word | UI | `browse-style top tab bar keeps its order and highlight with Windows caption buttons` (tests_ui_tab_strip.zig) |
| TBD-32 | Hovers an idle tab's mark | "Beta · Idle", with its chord | UI tree | `top bar density TBD-32: an idle mark's tooltip names the chat and Idle` |
| P-5 | Lean: a title's y offset depends only on whether its chip row is empty, and stays in the header | `title_y_only_by_chip_row`, `title_stays_in_header` | proof | `Nano/TopBarDensity.lean` |

Motion added in this pass, each by its token: `focus_glide` (move: the
header box and the pane border), `title_emphasis` (fade: weight and colour
cross-fade), `title_lift` (move), `pill_resize` and `subline_size` (move:
the first ⌘D's morph, a split tab's title change, new tabs taking room),
`subline_fade` (fade), `chip_slot` and `more_chip_slot` (move: a chip's
room growing in and collapsing, the chip clipped to it while `chip_fade`
or `more_chip_fade` fades it).

## Mutation pass

Rule mutants ran with `zig test apps/nano/src/tests_ux_proofs.zig` (the
Lean witness rows plus the tests in `top_bar_rules.zig`, no app build). View
and app mutants ran with
`zig build test-build -Dtest-filter="top bar density"` (37 tests), one at a
time, each reverted before the next: five app builds, the cap for this
change.

| Mutant | Change | Result |
|---|---|---|
| M-a | Hysteresis margin 0 in `fits` | killed (`density_hyst` witness rows) |
| M-b | The project chip no longer waits for the computer chip (`(!has_computer or computer)` dropped) | **survived** the witness rows and TBD-1…6: only reachable when a pane gains a computer to name while its project chip shows. Added TBD-6b; killed |
| M1 | Focused pane shows its controls only on hover | killed (TBD-14, TBD-20) |
| M2 | A pane never shows a computer that differs from the focused pane's | killed (TBD-15). A first attempt left `differs` unused and did not compile; it is not counted as a result |
| M3 | `splitHasRoom` always true | killed (TBD-16: 3 panes at 700 wide) |
| M4 | A pane's "+N" chip drops its hidden tabs' state | killed (TBD-18) |

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| TBD-6b | Last frame showed the project chip with no computer to name; now there is one, with too little room (added by the breaker: mutant M-b) | The project chip goes too: never a project chip without the computer chip | rule | `top bar density TBD-6b: a computer chip that returns never lets the project chip stay without it` |

## Third pass: one header per pane (the rest of #249)

Rule `cardHeader` in `top_bar_rules.zig`; view tests
in `apps/nano/src/tests_ui_windowed_chrome.zig`. No Lean model: the rule
is not part of `TopBarDensity.lean`'s shed, roll-up or tween proofs, and is
one boolean expression checked over every input by WC-1.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| WC-1 | Asks whether a chat card draws its own header, for every mode, fullscreen and pane row | Only a windowed Zen card with no pane row above it | rule | `windowed chrome WC-1: a chat card carries its own header only where nothing above it names the pane` |
| WC-2 | Splits Alpha and Beta side by side in a Zen window, then goes fullscreen | Each title once over the panes, the unfocused pane's project nowhere, and the same counts in fullscreen. Failed before the fix: each title twice | UI tree | `windowed chrome WC-2: a Zen split names each pane once, in its pane header, as fullscreen does` |
| WC-2w | WC-2 laid out with Windows' caption room (`window_chrome.useMetricsOf(.windows)`) | The same | UI tree | `windowed chrome WC-2w: with Windows caption buttons too, a Zen split names each pane once` |
| WC-3 | Stacks the two (no pane row) | Each card keeps its own header, each title once | UI tree | `windowed chrome WC-3: a stacked split, with no pane row, keeps each card's own header` |
| WC-5 | Opens the fullscreen top peek over one chat, then closes it | One Exit full screen while it is open (the peek's), the header's icon again once it closes. Failed before the fix: two | UI tree | `windowed chrome WC-5: the fullscreen top peek offers Exit full screen once` |

## What this change does not cover

- The "+N" list closes at once: closing removes its rows and their
  actions in the same frame, and a fading copy would have to be drawn
  inert beside the real menu.
- ⇧⌘D (stacking) is checked against the width rule only, which a vertical
  split never changes; there is no minimum pane height.
- Pane tabs can't be opened from a scene's keys, so the "+N" chip inside a
  pane is shown by TBD-18, not by a still.

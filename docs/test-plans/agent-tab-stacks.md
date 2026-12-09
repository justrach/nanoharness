# Agent logo stacks in desktop workspace tabs

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AS-1 | Focuses a Claude Code pane while a Codegraff pane waits for input | The titled Claude Code logo leads; the Codegraff logo sits one fixed step (13 px) behind it, the same 11 px size and on the same line; the logos never overlap. Each logo is a bare glyph (its disc is a sibling, not a backing). The visible attention dot comes from the waiting chat and has its own box after both logos, clear of the title. | UI tree | `workspace agent logo stack overlaps two bare marks on one line and keeps its attention dot` |
| AS-2 | Opens four different agents in one workspace, focuses a different pane, zooms it, then switches workspaces | At most two distinct marks appear, with the titled chat in front. Zooming and switching away preserve the split workspace's marks. | UI tree | `workspace agent logo stack follows the focused title and caps the marks at two` |
| AS-3 | Opens Codex beside Graff on an explicit ChatGPT route, parks an agent in an inactive pane tab, and focuses an empty pane | Both OpenAI routes contribute one logo. The empty pane adds no logo, and the remembered title keeps its logo in front. Switching pane tabs changes the front logo to the newly displayed chat. | UI tree | `workspace agent logo stack ignores blank panes, duplicate brands, and parked pane tabs` |
| AS-4 | Splits a synthetic workspace into three conversations with a different agent in each, reveals the fullscreen tab row, then switches workspaces | The split tab keeps its stack, its focused title and the waiting sibling's attention dot beside the single-agent tab. | End to end and visual | `apps/nano/scenes/agent-tab-stacks.json` |
| AS-5 | Opens a three-agent split in a narrow fullscreen peek with another workspace sent into overflow and a sibling waiting for input | The front and rear logos show the workspace title with its aggregate state. The attention dot names the sibling supplying the state. | UI tree | `workspace agent logo stack shows the aggregate tooltip over the rear logo in fullscreen` |
| AS-6 | Restores a split with Codegraff, Kimi, and Qwen before the model catalog loads, then changes the focused pane | The saved model IDs restore distinct bare marks, two of them. The focused Kimi or Qwen mark leads the group. The active tab is a capsule, and Kimi in front is painted over the logo behind it, so its blue dot stays whole. | UI tree | `workspace agent logo stack uses Kimi and Qwen for saved Graff models` |
| AS-7 | Changes a Graff chat's model to an opaque catalog alias attributed to Alibaba, then changes back to a recognizable Kimi ID | The existing tab switches to the Qwen mark and back to Kimi without changing the title position. | UI tree | `workspace agent logo stack uses the catalog maker after a Graff model switch` |
| AS-8 | Opens saved Graff colon routes by model name and by maker, a slash route with a colon variant, and a native Cursor chat using Kimi | The Graff tabs show Qwen or Kimi. The native tab keeps its Cursor mark. | UI tree | `workspace agent logo stack resolves Graff route separators and keeps native harness marks` |
| AS-9 | Parks a working two-agent split beside a working Codex tab | The two marks overlap only with a ring in the tab's ground between them, and neither working indicator covers a mark. Fails on `c33dfac0`: no ring, and both indicators sit on their marks' corners. | UI tree | `tab strip agent marks: a two-agent stack is two cut-out discs and the working indicator never covers a mark` |
| AS-10 | Rests on, hovers and activates the stack, in Light and Dark, opaque and frosted, then reveals fullscreen's tab row | The ring is the colour painted under the tab in each state: shell or black, the track, the tab's fill. Each stacked logo sits whole and centred inside its own 16 px disc (corners included); the disc behind is a full circle painted before the ring, which covers under a third of it; each disc stands off the ground at 3:1 or by an opaque edge at 1.4:1. The single-agent tab draws no disc. | UI tree | `tab strip agent marks: stacked marks sit whole on discs that stand off the tab, …` |
| AS-11 | Starts and stops the work, with and without reduced motion | The status glyph has its own box after the marks and count, on their centre line, inside the tab; its head reads at 3:1 on the tab. The title's x and width and the tab's width don't move. The spinner holds still under reduced motion. | UI tree | `tab strip agent marks: the working indicator sits in its own box …`, `… the title keeps its place and width …` |
| AS-12 | Stacks two, then three agents | Two marks either way; the pane count follows them on their line and its tooltip reads "N panes". | UI tree | `tab strip agent marks: a stack's count follows its marks …` |
| AS-13 | Lays out tabs 112 to 320 px wide with 0 to 5 agents, a count or none, a close or none, working or idle | No two parts overlap except the deliberate two-disc overlap; everything is inside the tab on one centre line; the title never goes negative; work moves nothing. Stacked marks sit on discs with an 11 px logo centred and wholly inside the circle, three quarters or more of the logo behind clears the ring, and a lone mark has no disc. | Pure | `tab parts: …` in `apps/nano/src/tests_tab_parts.zig` |
| AS-14 | Draws a working two-agent stack, a working single-agent active tab and an idle three-agent stack in a window, fullscreen and a split, Light and Dark | As above, on screen. | Visual | `apps/nano/scenes/tab-strip-agent-marks.json`, `tab-strip-agent-marks-light.json` |
| AS-15 | Lays out one-agent tabs at every width, with and without a close; then 118 px (five Developer tabs beside Windows' caption buttons) and 192 px (fullscreen) | A lone mark is 15 px, a stack's discs 16 px, on one centre line; the status box is 7 px. It costs the title at most 8 px against the strip before it (6 px with a close): 53 px or more at 118, 127 or more at 192. With the first cut's geometry (a 16 px lone mark, an 8 px box, 4 px between the parts and 6 px before the title), both fail. | Pure | `tab parts: the status box costs a one-agent tab's title at most status_cost, …`, `tab parts: a lone bare mark and a stack's discs share one centre line, and the status box is 7 px` |
| AS-17 | Finishes a run in a background tab, in Light and Dark | The Done check is drawn 7 px wide in the status box, before the title, at 3:1 or better on the tab's ground. | UI tree | `tab strip agent marks: a finished tab's check sits whole in its 7 px status box at 3:1 on the tab` |
| AS-16 | Lays the window out with Windows' caption buttons: five tabs in Zen and Developer; two tabs, one titled "Rowan palette review", in a window and fullscreen's peek | "New tab" shows whole and keeps its mark. Each title fits its room in both frames: on Windows at its own measured width (Windows CI: "Rowan palette review" 122 px in 125 px, before the 15 px lone mark and 7 px status box gave it 127 px), elsewhere at its width scaled by 122/120, the measured difference between Windows and macOS text. With the first cut's gaps, "New tab" is cut to "New t…" and "Rowan palette review" needs 122 px of a 120 px room. | UI tree | `top tab agent marks follow the configured harness in each tab with Windows caption buttons`, `tab strip agent marks: under Windows caption buttons a title that fit before is never cut, …` |

The existing `top bar density TBD-13` test covers the workspace-title tooltip over the emblem. The existing `top tab agent marks follow the split title while attention names its source chat` test covers the waiting sibling's tooltip over the status dot.

## Re-run

Run from `apps/nano`.

```bash
../../scripts/heavy-build.sh zig build test -Dtest-filter="workspace agent logo stack"
../../scripts/heavy-build.sh zig build snap -- scenes/agent-tab-stacks.json /tmp/agent-tab-stacks-dark
jq '.dark = false' scenes/agent-tab-stacks.json > /tmp/agent-tab-stacks-light.json
../../scripts/heavy-build.sh zig build snap -- /tmp/agent-tab-stacks-light.json /tmp/agent-tab-stacks-light
```

The scene uses synthetic chat records and session states and opens no agent processes.

## Baseline

On `e7c55a6e`, the renderer shows one mark in each split. AS-1 and AS-3 expect two marks and AS-2 expects three. All three tests compile and fail on those counts. AS-1 finds the existing attention dot and confirms its waiting chat before counting marks.

AS-4 renders the window, fullscreen peek, and parked split in Codegraff Light and Dark. The baseline shows the focused chat's single mark beside its pane count and attention dot.

On `255fa138`, testing the neutral Codegraff color and model-maker marks gives 18 passes and three failures. AS-1 finds a blue Codegraff logo, AS-6 finds one Codegraff logo instead of three distinct marks, and AS-7 finds no Qwen SVG after switching to the catalog alias.

## Mutation pass

Each mutation ran independently on `cbb934d2` with the original workspace agent tile stack test filter. All three were killed.

| Mutation | Result | Test evidence |
|---|---|---|
| Set every tile rotation to zero | Killed | AS-1 found both tiles unrotated. |
| Deduplicate equal marks only when both have an explicit brand tint | Killed | AS-3 found three tiles where the two OpenAI routes should share one of two tiles. |
| Paint the stack front to back | Killed | AS-1, AS-2, and AS-3 each found a different agent above the titled chat. |

Each Graff model-mark mutation ran independently on `f4b05201` with AS-8 added.

| Mutation | Result | Test evidence |
|---|---|---|
| Skip the catalog lookup and read the saved model ID only | Killed | AS-7 found no Qwen SVG for the catalog alias. |
| Clear the saved model ID when no catalog entry matches | Killed | AS-6 found one mark, and AS-7 and AS-8 missed the saved Kimi mark. |
| Restore the blue Codegraff tint | Killed | AS-1 detected a non-neutral tint. |
| Treat any colon as the route separator | Killed | AS-8 found no Kimi SVG for the slash route with a colon variant. |

## Narrow fullscreen hover

AS-5 opens the peek with pointer movement, finds all three logos and the attention dot, and allows the tooltip delay to elapse at each target. In its original tile renderer test on `cbb934d2`, it fails with `MissingFrontTileTooltip` at the center of the front tile. The dot and rear-edge checks follow that assertion. The same filtered run passes the other 18 tests.

# Agent logo stacks in desktop workspace tabs

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AS-1 | Focuses a Claude Code pane while a Codegraff pane waits for input | The titled Claude Code logo leads a staggered group with a slight overlap. Each logo has no background or border. The visible attention dot comes from the waiting chat and stays clear of the title. | UI tree | `workspace agent logo stack staggers bare marks and keeps its attention dot` |
| AS-2 | Opens four different agents in one workspace, focuses a different pane, zooms it, then switches workspaces | At most three distinct marks appear, with the titled chat in front. Zooming and switching away preserve the split workspace's marks. | UI tree | `workspace agent logo stack follows the focused title and caps the number of marks` |
| AS-3 | Opens Codex beside Graff on an explicit ChatGPT route, parks an agent in an inactive pane tab, and focuses an empty pane | Both OpenAI routes contribute one logo. The empty pane adds no logo, and the remembered title keeps its logo in front. Switching pane tabs changes the front logo to the newly displayed chat. | UI tree | `workspace agent logo stack ignores blank panes, duplicate brands, and parked pane tabs` |
| AS-4 | Splits a synthetic workspace into three conversations with a different agent in each, reveals the fullscreen tab row, then switches workspaces | The split tab keeps its stack, its focused title and the waiting sibling's attention dot beside the single-agent tab. | End to end and visual | `apps/nano/scenes/agent-tab-stacks.json` |
| AS-5 | Opens a three-agent split in a narrow fullscreen peek with another workspace sent into overflow and a sibling waiting for input | The front and rear logos show the workspace title with its aggregate state. The attention dot names the sibling supplying the state. | UI tree | `workspace agent logo stack shows the aggregate tooltip over the rear logo in fullscreen` |
| AS-6 | Restores a split with Codegraff, Kimi, and Qwen before the model catalog loads, then changes the focused pane | The saved model IDs restore three distinct bare marks. The focused Kimi or Qwen mark leads the group. The active tab is a capsule and the logo after Kimi overlaps it slightly, leaving room for the blue dot. | UI tree | `workspace agent logo stack uses Kimi and Qwen for saved Graff models` |
| AS-7 | Changes a Graff chat's model to an opaque catalog alias attributed to Alibaba, then changes back to a recognizable Kimi ID | The existing tab switches to the Qwen mark and back to Kimi without changing the title position. | UI tree | `workspace agent logo stack uses the catalog maker after a Graff model switch` |
| AS-8 | Opens saved Graff colon routes by model name and by maker, a slash route with a colon variant, and a native Cursor chat using Kimi | The Graff tabs show Qwen or Kimi. The native tab keeps its Cursor mark. | UI tree | `workspace agent logo stack resolves Graff route separators and keeps native harness marks` |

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

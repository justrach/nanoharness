# Layered agent marks in desktop workspace tabs

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AS-1 | Focuses a Claude Code pane while a Codegraff pane waits for input | The titled Claude Code tile fronts the Codegraff tile. Rounded tiles overlap with a diagonal offset and a slight turn. The visible attention dot comes from the waiting chat and stays clear of the title. | UI tree | `workspace agent tile stack overlaps on a diagonal and keeps its attention dot` |
| AS-2 | Opens four different agents in one workspace, focuses a different pane, zooms it, then switches workspaces | At most three distinct marks appear, with the titled chat in front. Zooming and switching away preserve the split workspace's marks. | UI tree | `workspace agent tile stack follows the focused title and caps the number of marks` |
| AS-3 | Opens Codex beside Graff on an explicit ChatGPT route, parks an agent in an inactive pane tab, and focuses an empty pane | Both OpenAI routes contribute one tile. The empty pane adds no tile, and the remembered title keeps its tile in front. Switching pane tabs changes the front tile to the newly displayed chat. | UI tree | `workspace agent tile stack ignores blank panes, duplicate brands, and parked pane tabs` |
| AS-4 | Splits a synthetic workspace into three conversations with a different agent in each, reveals the fullscreen tab row, then switches workspaces | The split tab keeps its stack, its focused title and the waiting sibling's attention dot beside the single-agent tab. | End to end and visual | `apps/nano/scenes/agent-tab-stacks.json` |
| AS-5 | Opens a three-agent split in a narrow fullscreen peek with another workspace sent into overflow and a sibling waiting for input | The front tile and exposed rear edge show the workspace title with its aggregate state. The attention dot names the sibling supplying the state. | UI tree | `workspace agent tile stack shows the aggregate tooltip at the exposed rear edge in fullscreen` |

The existing `top bar density TBD-13` test covers the workspace-title tooltip over the emblem. The existing `top tab agent marks follow the split title while attention names its source chat` test covers the waiting sibling's tooltip over the status dot.

## Re-run

Run from `apps/nano`.

```bash
../../scripts/heavy-build.sh zig build test -Dtest-filter="workspace agent tile stack"
../../scripts/heavy-build.sh zig build snap -- scenes/agent-tab-stacks.json /tmp/agent-tab-stacks-dark
jq '.dark = false' scenes/agent-tab-stacks.json > /tmp/agent-tab-stacks-light.json
../../scripts/heavy-build.sh zig build snap -- /tmp/agent-tab-stacks-light.json /tmp/agent-tab-stacks-light
```

The scene uses synthetic chat records and session states and opens no agent processes.

## Baseline

On `e7c55a6e`, the renderer shows one mark in each split. AS-1 and AS-3 expect two marks and AS-2 expects three. All three tests compile and fail on those counts. AS-1 finds the existing attention dot and confirms its waiting chat before counting marks.

AS-4 renders the window, fullscreen peek, and parked split in Codegraff Light and Dark. The baseline shows the focused chat's single mark beside its pane count and attention dot.

## Mutation pass

Each mutation ran independently on `cbb934d2` with the workspace agent tile stack test filter. All three were killed.

| Mutation | Result | Test evidence |
|---|---|---|
| Set every tile rotation to zero | Killed | AS-1 found both tiles unrotated. |
| Deduplicate equal marks only when both have an explicit brand tint | Killed | AS-3 found three tiles where the two OpenAI routes should share one of two tiles. |
| Paint the stack front to back | Killed | AS-1, AS-2, and AS-3 each found a different agent above the titled chat. |

## Narrow fullscreen hover

AS-5 opens the peek with pointer movement, finds all three tiles and the attention dot, and allows the tooltip delay to elapse at each target. On `cbb934d2` it fails with `MissingFrontTileTooltip` at the center of the front tile. The dot and rear-edge checks follow that assertion. The same filtered run passes the other 18 tests.

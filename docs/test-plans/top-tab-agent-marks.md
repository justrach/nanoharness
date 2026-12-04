# Agent marks in desktop top tabs

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| TM-1 | Opens Graff, Codex, Claude Code, Cursor and a blank tab, then switches between Zen and Developer | Each chat has its agent's SVG before the title. The blank tab has the chat glyph. Claude Code keeps its agent mark when its model has another provider's prefix. | UI tree | `top tab agent marks follow the configured harness in each tab` |
| TM-2 | Opens Graff chats with the ChatGPT, Codex and OpenAI routes, a bare GPT model, and an unfamiliar route. Opens a chat with no saved agent configuration. | The explicit routes use OpenAI, including a colon-delimited Codex route. The other Graff chats and the unconfigured chat show Codegraff. | Routing and UI tree | `top tab agent marks use OpenAI only for an explicit Graff route` |
| TM-3 | Leaves a Graff ChatGPT session in another tab as it begins working and then waits for input | The OpenAI SVG stays visible beside the existing state glyph. The title keeps its position and the tab keeps its width. | UI tree | `top tab agent marks stay visible during work and while awaiting input` |
| TM-4 | Opens a split with Claude Code focused while Codegraff waits for input. Focuses the other pane, returns, opens a blank pane and switches away from the split. | The brand always matches the split's visible title. The attention dot stays visible and names the waiting chat, even when the label names the other chat. A blank focused pane keeps the most recently titled chat's mark when the split is active and parked. | UI tree and pointer | `top tab agent marks follow the split title while attention names its source chat` |
| TM-5 | Opens three synthetic agent tabs, reveals the fullscreen tab row and makes a split with Codex focused | The three brands and the attention dot are visible in a window and fullscreen. After splitting, the first tab shows the Codex mark, the split count and the attention dot from the other pane. | End to end and visual | `apps/nano/scenes/top-tab-agent-marks.json` |
| TM-6 | Changes the focused Graff pane from the ChatGPT route to the Claude Agent route while a narrow fullscreen peek shows the split tab | The focused title stays visible as its mark switches from OpenAI to Codegraff. The waiting sibling pane's attention dot stays visible. | UI tree | `top tab agent marks refresh Graff routes in the narrow fullscreen peek` |

The existing `single Zen chat ends beside the device and controls with or without its sidebar` test covers the windowed lone chat's caption shape, accent dot and alignment.

## Re-run

Run from `apps/nano`.

```bash
../../scripts/heavy-build.sh zig build test -Dtest-filter="top tab agent marks"
../../scripts/heavy-build.sh zig build snap -- scenes/top-tab-agent-marks.json /tmp/top-tab-agent-marks-dark
jq '.dark = false' scenes/top-tab-agent-marks.json > /tmp/top-tab-agent-marks-light.json
../../scripts/heavy-build.sh zig build snap -- /tmp/top-tab-agent-marks-light.json /tmp/top-tab-agent-marks-light
```

The fixture uses synthetic chat records and session states. The pictures and tests exercise desktop rendering without launching an agent.

## Baseline

On `9e82e511`, the four original UI tests build and each reports zero matching leading SVGs. TM-3 finds the working status for the ChatGPT session before checking its mark. TM-4 finds the real attention dot and its source chat before checking the focused chat's mark. The scene renders all three frames in Codegraff Light and Dark.

## Mutation pass

| Change tried | Result |
|---|---|
| Give an unrouted `gpt-` model the OpenAI mark | TM-2 failed when Willow lost its Codegraff mark. |
| Draw the agent mark only while idle | TM-3 failed when work began. TM-4 failed when the focused pane lost its mark while its sibling waited. |
| Choose the agent mark from the chat that supplies the status | TM-4 failed when the waiting chat's Codegraff mark displaced the focused pane's Claude Code mark. |
| Use any provider's brand mark for an explicit Graff route | TM-1 through TM-4 passed. TM-6 failed when the route changed to Claude Agent and the tab lost its Codegraff mark. |

All four mutations were caught after adding TM-6.

## Narrow fullscreen hover

In the narrow fullscreen peek, the active split's attention dot is visible and hovering it shows no tooltip. The probe produced this result on both the pre-feature renderer at `9e82e511` and the agent-mark renderer at `a0a591d3`. TM-6 checks the visible dot and its status source. TM-4 checks the tooltip's content in a window.

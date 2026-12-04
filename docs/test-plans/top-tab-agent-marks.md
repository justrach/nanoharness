# Agent marks in desktop top tabs

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| TM-1 | Opens Graff, Codex, Claude Code, Cursor and a blank tab, then switches between Zen and Developer | Each chat has its agent's SVG before the title. The blank tab has the chat glyph. Claude Code keeps its agent mark when its model has another provider's prefix. | UI tree | `top tab agent marks follow the configured harness in each tab` |
| TM-2 | Opens Graff chats with the ChatGPT, Codex and OpenAI routes, a bare GPT model, and an unfamiliar route. Opens a chat with no saved agent configuration. | The explicit routes use OpenAI, including a colon-delimited Codex route. The other Graff chats and the unconfigured chat show Codegraff. | Routing and UI tree | `top tab agent marks use OpenAI only for an explicit Graff route` |
| TM-3 | Leaves a Graff ChatGPT session in another tab as it begins working and then waits for input | The OpenAI SVG stays visible beside the existing state glyph. The title keeps its position and the tab keeps its width. | UI tree | `top tab agent marks stay visible during work and while awaiting input` |
| TM-4 | Opens a split with Claude Code focused while Codegraff waits for input. Focuses the other pane, returns, opens a blank pane and switches away from the split. | The brand always matches the split's visible title. The attention dot stays visible and names the waiting chat, even when the label names the other chat. A blank focused pane keeps the most recently titled chat's mark when the split is active and parked. | UI tree and pointer | `top tab agent marks follow the split title while attention names its source chat` |
| TM-5 | Opens three synthetic agent tabs, reveals the fullscreen tab row and makes a split with Codex focused | The three brands and the attention dot are visible in a window and fullscreen. After splitting, the first tab shows the Codex mark, the split count and the attention dot from the other pane. | End to end and visual | `apps/nano/scenes/top-tab-agent-marks.json` |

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

On `9e82e511`, the four new UI tests build and each reports zero matching leading SVGs. TM-3 finds the working status for the ChatGPT session before checking its mark. TM-4 finds the real attention dot and its source chat before checking the focused chat's mark. The scene renders all three frames in Codegraff Light and Dark.

# harness-nano

The CodeGraff desktop app, in Zig on [nanoui](https://github.com/justrach/nanoui).
nanoui is vendored in `nanoui/`, pinned and described in `nanoui/PROVENANCE.md`.

The engine (the CodeGraff daemon, or `harness headless`) keeps the workspaces,
sessions and agents; harness-nano talks to it over the engine's local
WebSocket RPC (`crates/rpc`). Other windows and clients on the machine attach
to the same engine.

HTTPS goes through [http-zig](https://github.com/justrach/http-zig), the HTTP/2
client codegraff uses.

The same build makes `harness`, the command-line launcher (`src/cli_main.zig`):
`harness` opens the app, `harness headless` runs the engine through the
`harness-engine` binary beside it, and `harness mcp`, `status`, `login`,
`logout` and `daemon` are served in Zig.

## What it does

- Sidebar: your spaces and their chats, newest first, with each chat's status
  (working, waiting for you, errored). **Add folder** adds a space on this
  device. Workspaces and their panel tabs stay in ordinary navigation;
  **Chat history** reopens conversations, including archived ones.
- Chat: the transcript as it streams in, with Markdown replies (code
  highlighted, with a Copy button), reasoning, and each tool call with how it
  went. In Compact mode, progress stays visible while a turn runs and
  folds when it finishes; the final reply stays visible and the work can
  be reopened.
- Composer: Return sends, Shift-Return starts a new line, **Stop** interrupts a
  running turn. A new chat picks its agent, model, and execution computer
  through **Run on**. Choosing another computer clears an incompatible
  project; an existing conversation stays on its original host. Drop local
  files or images into a chat pane to attach them to that pane (24 MB per
  file), or use the attachment picker. Rejected files show an explanation.
- Agent rows stay visible and open their live transcript in a side tab without
  leaving the parent chat. Finished agents use their saved transcript, falling
  back to the document feed if the snapshot is unavailable.
- In **Settings → Agents**, select a Mac and turn on **Keep awake while agents
  work**. It prevents idle sleep even on battery power. The display can turn off.
  When all chats finish or wait for your input, the Mac can sleep again.
  Closing the lid or running low on battery can still put it to sleep.
- On macOS, a native Browser side tab opens websites, localhost previews and
  generated HTML/MCP App pages. A plain click on a transcript link opens the
  system browser; the link's menu has **Open in CodeGraff**. See
  [the browser's boundaries and checks](../../docs/nano-browser.md).
- Three workspace modes, Zen (the default), Developer and Design, decide how
  much chrome the window shows. On macOS, entering Design mode (`/design`
  or ⌘⌥D) opens the current chat’s embedded web preview. Click **Web preview**
  in the chat header to open the same pane without switching modes. Choose
  **Fill**, **1440**, **768** or **390**, or type a width from 240 to 3840 CSS
  pixels and press Return. The page resizes without reloading. On localhost,
  **Inspect** adds the element, computed styles and viewport size to the draft.
  When a local development build exposes a source file in the current project,
  **Open source** opens it in the editor and selects the reported line, if known.
  Use **← Web preview** to return to the page and finish your request. Nothing
  is sent automatically. Changes appear live if your dev server supports hot reload.
  React, Vue and Svelte development metadata are detected when available. Other
  projects can set `data-source-file="src/Hero.tsx"` and optional one-based
  `data-source-line` and `data-source-column` on an element in development.
  **Annotate** lets you click on the page and type a comment beside a pin.
  Return finishes the note, Shift+Return adds a line, and Escape dismisses an
  empty pin. Click a pin to edit, resolve or delete it. **Add to chat** attaches
  the marked screenshot, unresolved notes and any available project source
  locations for review before you send. See "Workspace modes"
  in [`DESIGN.md`](../../DESIGN.md).

Also: answering the agent's questions, the message queue, the changes pane,
the file explorer and its editor, project actions with their terminal dock,
attachments, dictation, pins and settings.

## Working across chats

- **Ask a side question.** Select part of an assistant reply and choose
  **Ask in side chat**. The selected passage opens as a quote in a new pane.
  Edit the question and send it when ready. Select text in the side reply
  and choose **Add to parent draft** to bring it back without sending it.
- **Save a prompt for later.** Open **Drafts** and choose **Stash prompt**.
  Look beside Send, or in the footer of a narrow pane. Choose a saved
  prompt from an empty composer to restore it. Existing chats have separate
  lists. New drafts share a list within the same project and device. Saved
  prompts are local and reference completed attachments by path, so keep
  those files available.
- **Start work and move on.** In an idle chat, choose **Drafts → Send and
  advance**. Once the engine accepts the prompt, the next visible chat opens.
  After the last chat, you get a new draft. Starting from a fresh draft
  keeps the project and checkout ready for another prompt.
- **Organize a task.** Right-click a chat and choose **Task group** to
  collect related chats, including chats from other projects and devices.
  **Snooze** hides a chat for a chosen interval. A question, approval
  request or error can bring it back early. Expand **Snoozed** to wake a
  chat manually. These sidebar preferences are local to this desktop.
- **Identify a project.** Open the project menu and choose **Project
  appearance**. Pick an icon and color or use **Reset appearance**.
- **Review a running site.** Type a service name or a port such as
  `:3000` in Web preview. Use **Inspect** on a local page to add an
  element to your draft. Hover its numbered chip to locate it, click to
  edit the note, or remove it with the ×. Navigation clears live markers.
- **Check a background command.** Open the terminal dock to inspect the
  output of a running local agent terminal or command. **Stop process**
  targets the watched terminal in that chat.
- **Get a usage reminder.** In **Settings → Agents → Accounts**, choose
  **Remind me** on a usage window with a known reset time. Keep CodeGraff
  open for the reminder. It never sends a prompt automatically.

## Releases

Releases build this app for macOS, Linux and Windows
(`scripts/package-macos.sh`, `scripts/package-linux.sh`,
`scripts/package-windows.ps1`, run by `.github/workflows/release.yml`). The
Linux release job runs `zig build test-visual` before it packages, and a macOS
release is published only Developer ID signed and notarized.

## Build and run

You need Zig 0.17.0 and, on macOS, Xcode or the Command Line Tools.

```sh
cd apps/nano
zig build test          # unit tests (also runs native_math's cargo tests)
zig build test -Dtest-filter="native math"   # only tests whose names contain this
zig build run           # build and open the window
zig build snap -- scenes/narrow-panes.json /tmp/nano-snap   # draw a scene offscreen
```

For a full development bundle with its own engine, data folder and port, run
`./scripts/run-macos-dev.sh` from the repository root. `sh scripts/bundle.sh`
wraps a release build of the window alone as `zig-out/CodeGraff Nano.app`, ad-hoc
signed; it forwards Zig build arguments.

harness-nano needs an engine. With CodeGraff open, its engine is already
running, so harness-nano shows your chats. When nothing answers, harness-nano
starts `harness headless` itself, with its own environment, and writes the
engine's output to `harness-nano-engine.log` in the app's logs folder. It looks
for `harness` in `HARNESS_NANO_ENGINE_BIN`, beside its own executable, in
`/Applications/CodeGraff.app` or `/Applications/Harness.app`, in the same two
under `~/Applications`, then on `PATH`
(`src/engine_start.zig`). It never stops an engine, the one it started
included: once started, that engine is the machine's engine, and every other
window attaches to it. Set `HARNESS_NANO_NO_ENGINE_START` to wait for an engine
instead.

harness-nano connects to `127.0.0.1:27664`. Set `HARNESS_IPC_PORT` to use
another engine.

## Trying it against a throwaway engine

To keep your own chats out of it, run a second engine with its own port, data
and home:

```sh
dir=$(mktemp -d)
HARNESS_IPC_PORT=27990 HARNESS_DATA_DIR="$dir/data" HOME="$dir/home" \
  /Applications/CodeGraff.app/Contents/MacOS/harness headless &
HARNESS_IPC_PORT=27990 HARNESS_NANO_HARNESS=mock zig build run
```

`HARNESS_NANO_HARNESS` sets the agent new chats start with. The engine's
`mock` agent replies without a model or an account.

nanoui's flags render the window offscreen, with no window on screen, for
checks and screenshots:

```sh
HARNESS_IPC_PORT=27990 zig-out/bin/harness-nano --nanoui-snapshot=/tmp/nano.png \
  --nanoui-wait=3 --nanoui-script="click:Do anything…;type:Hello;key:enter;live:8"
```

To open a chat at launch (for those checks), set `HARNESS_NANO_OPEN_CHAT` to
its id.

## Tests that it matches the engine

`protocol/desktop/` holds what this app and the Rust crates must agree on, as
data: the sidebar's rules (times, status marks, order), tool chips and group
summaries, how transcript frames apply, the Codegraff theme roles, and every
request this app sends the engine. `src/parity.zig` runs every file here; the
Rust runners (`crates/*/tests/desktop_*`) run the rules, transcript and request
files, and the request runner sends each request to a real engine. See
`protocol/desktop/README.md`.

After changing a request on purpose: `zig build vectors`, then `cargo test -p harness-engine --test desktop_requests`.

## Themes and artwork

`themes.json` is the built-in theme catalog (22 families, 37 variants), embedded
at build time and read by `src/themes.zig`. Codegraff Light and Dark are its
defaults; `protocol/desktop/theme.json` pins the roles they resolve to. A
change to a Codegraff colour changes both files.

The interface icons are the app's own SVGs in `assets/icons` (Solar Linear by
480 Design, CC BY 4.0, plus the agents' marks). File badges, explorer rows,
tabs and diffs use the Symbols artwork in `assets/file-icons` and its
`assets/file-icons.json` manifest, including exact filenames, compound
extensions and named folders; `file_icons_build.zig` compiles the manifest at
build time rather than parsing it at launch.

## Layout

| File | |
|---|---|
| `src/ws.zig` | WebSocket client for the engine's socket. It sends no `Origin` header, which the engine refuses. |
| `src/rpc.zig` | The RPC frames: calls, replies, streams, cancel. |
| `src/engine.zig` | The connection: a reader thread, messages handed to the UI thread, reconnecting every 2 s. |
| `src/workspace.zig` | Spaces, chats, sessions, agents and models, each list replaced whole. |
| `src/transcript.zig` | A chat's transcript: resets and deltas, checked as `protocol/desktop/transcript.json` pins them. |
| `src/app.zig` | The state, and the calls that open a chat, create one and send. |
| `src/view*.zig`, `src/theme.zig` | The window: title bar, sidebar, transcript, composer, new-chat canvas, menus and pickers. |
| `src/tabs.zig`, `src/rules.zig`, `src/tools.zig` | Tabs; relative times, project monograms and reasoning labels; how tool calls fold and what their groups say. |
| `src/icons.zig`, `src/icons/` | CodeGraff's icons and agent marks, tinted as drawn. |
| `src/markdown.zig`, `markdown_html.zig`, `highlight.zig` | nanoterm's Markdown parser and code highlighting. |
| `src/cli_main.zig` | The `harness` command-line launcher. |
| `src/release.zig` | The newest release, over HTTP/2. |
| `lean-proofs/` | Lean 4 models of UI rules, checked by `scripts/check-nano-proofs.py`. |

## Seeing the window without opening it

`zig build snap -- scene.json out-dir` draws the window offscreen from a
made-up scene (no window on screen, no engine) and saves a PNG for each
`snap` step. A scene gives the window's size and theme, the spaces, chats
and transcripts to show, and steps that press shortcuts, click, type and
check what's drawn (`expect`, `expectNot` fail the run). The format is at
the top of `src/snap.zig`; `scenes/` has examples.

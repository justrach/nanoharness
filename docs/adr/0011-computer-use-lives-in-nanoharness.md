# ADR 0011: Computer Use lives in NanoHarness

- Status: Accepted

## Context

macOS Computer Use Automation (NanoCUA) originally lived in `justrach/codegraff`
under `apps/nanocua/` and shipped as a separate macOS application bundle
(`~/Applications/nanocua.app`) seeded from `graff` release tarballs.

Shipping a second app bundle split macOS Accessibility and Screen Recording
permissions across two separate identities (`Harness.app` and `nanocua.app`),
forced `graff_bundle.rs` to download extra release tarballs solely to install a
missing `~/Applications/nanocua.app`, and required users to grant permissions
and manage controls in a separate window outside Harness.

## Decision

Embed NanoCUA in-process inside NanoHarness (`apps/nano/src/cua/`), migrating
the core CUA implementation from `justrach/codegraff` (`apps/nanocua` at
`d6f73a2e`, recorded in `apps/nano/src/cua/PROVENANCE.md`):

- **In-process GUI host (`harness-nano` / `Harness.app`):** `cua_host.Host` owns
  the MCP JSON-RPC hub, access policy, per-turn hardware-armed input grants,
  approval gate, Unix domain socket server (`nanoui.fdwatch`), global `⌃⌥⌘.`
  stop hot key, hardware-click monitor, and the macOS backend running on a
  dedicated background serial GCD queue (`nanocua.tools`, keeping the UI main
  thread clean per ADR 0007).
- **Standalone CLI (`harness`):** `harness cua mcp [--turn-scoped]` runs the
  stdio-to-socket MCP proxy (answering `initialize`, `ping`, `tools/list`, and
  `nanocua/turnProtocol` locally without launching `Harness.app`, and
  background-launching `Harness.app` via `open -g -a` on first `tools/call`)
  and `harness cua ctl ...` controls status, stop, open, off, allow, and grant.
  Every `cua/` module imported by `cli_main.zig` stays free of `nanoui`.
- **Native UI:** Settings › Agents embeds the Computer Use card
  (`view_settings_agents_cua.zig`) for Accessibility/Screen Recording grants
  (polling every 1s while either is off, with Quit & Reopen guidance and no
  Finder reveal on top of System Settings), input switches, and the Activity
  log. Pending external or whole-screen requests render an inline floating
  approval overlay (`view_cua_overlay.zig`) enforcing the 0.7s arming delay,
  15s deny cooldown, 60s expiry, and hardware-click verification. Active or
  stopped CUA state surfaces a one-click Stop chip in the workspace footer
  (`view_cua_chip.zig`).
- **Retire standalone bundle seeding:** Remove `crates/harness/src/nanocua_bundle.rs`
  and stop `crates/harness/src/graff_bundle.rs` from forcing `graff` downloads
  or installing `~/Applications/nanocua.app`.

## Constraints

- `apps/nano` builds remain runnable down to macOS 12.0 by weak-linking
  `ScreenCaptureKit` (`.needed = false, .weak = true`) and loading it lazily
  with `dlopen` when available, falling back to `CGWindowListCreateImage` on
  older systems.
- Only real hardware clicks (`source_pid == 0 && source_state == 1`, reset on
  every `consumeReal()`) may enable input, resume, or approve a pending request;
  Stop, Deny, and turning switches off always succeed unconditionally.
- `apps/nano/src/main.zig` refuses `--nanoui-*` automation flags in non-debug
  builds (`control.devFlagRefused`) and starts the live CUA server only under
  the live-GUI guard so headless/offscreen tests and scenes remain isolated.

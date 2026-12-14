# NanoCUA Provenance

The core Computer Use Automation (`cua/`) implementation in this directory
originated in `justrach/codegraff` at `apps/nanocua/` (commit `d6f73a2e` on
`main`) and now lives inside `justrach/nanoharness` under `apps/nano/src/cua/`.

Embedding NanoCUA in-process into `Harness.app` (`harness-nano`) lets macOS
Accessibility and Screen Recording permissions live once on `Harness.app`,
eliminates a second standalone app bundle (`~/Applications/nanocua.app`), and
exposes `harness cua mcp [--turn-scoped]` and `harness cua ctl ...` directly
from the standalone `harness` CLI without linking `nanoui`.

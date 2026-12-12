# Opt-in clangd session

The original one-shot path failed SESSION-1 with `MissingEditorServer`. Changing the idle deadline from 30 to 300 seconds failed SESSION-3; the mutant was removed.

Use the mounted editor with a synthetic local C buffer on macOS where `/usr/bin/clangd` is executable. Advance the harness clock for debounce and idle expiry; await and drain workers before checking results. No sleeps or workspace files are needed.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| SESSION-1 | Opens invalid C and waits past debounce before enabling **Live checks** | No retained process before opt-in; the first diagnostic names `missing` and a live PID is present afterward | UI + clangd | `editor tools live clangd reuses one opt-in process until idle` |
| SESSION-2 | Renames the undeclared variable to `unresolved` without saving | After debounce the diagnostic names `unresolved`, not `missing`, and the same process is still alive | UI + clangd | `editor tools live clangd reuses one opt-in process until idle` |
| SESSION-3 | Ticks the editor after 31 seconds of inactivity | No PID is retained and the former process no longer exists | lifecycle | `editor tools live clangd reuses one opt-in process until idle` |
| SESSION-4 | Presses F12 on a call in an unsaved buffer with live checks off | Definition jump succeeds without saving or retaining a clangd process | UI + clangd | `editor LSP F12 jumps within an unsaved buffer without saving` |

# Stopped children and first launch

| Case | Before | After / assertion |
|---|---|---|
| An interrupted worker reports to a live parent | The spawn row becomes `done`. | `harness-doc`'s `subagent_terminal_chip_status_matches_child_outcome` checks interrupted, cancelled, failed, disconnected and completed outcomes separately. |
| The parent has already finished | The parked update also writes `done` for interruption. | The engine regression of the same name checks `cancelled` for interruption and `done` for completion. The document and engine use the same exhaustive mapping. |
| The managed Graff executable is absent | macOS startup waits for a full executable copy. | `mac bundle startup` tests pause the executor and verify that the CLI shim is usable before Graff is copied. Completion publishes the complete executable. |
| A managed installation arrives while the background copy is in flight | A replacing rename could overwrite it. | The no-clobber test preserves both a racing file and a symlink. Replacing the no-clobber publication with a replacing rename fails the sentinel assertion. |
| The seed cannot be written | Installing the managed copy fails. | The synthetic fallback test verifies the engine can still resolve the bundled executable; a failed stage leaves no temporary sibling. |

Both child regressions reproduce on `9e3e4932`. `scripts/bench-mac-bundle-startup.py` compares the time for the real seed call to return with identical synthetic bundles and disposable homes. This measures work removed from the startup thread, not window presentation or total copy time.

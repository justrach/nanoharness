# Repeated tool progress

| ID | Action | Expected result | Layer | Test |
| --- | --- | --- | --- | --- |
| SW-1 | Deliver 32 alternating same-length tool outputs, then replay the last snapshot 32 times between paints. | All changes appear. The repeat burst retires at least five times fewer arenas, with one added to each count to handle zero. | Nano RPC watch | stream work identical live tool snapshots avoid repeated arena replacement |
| SW-2 | Reorder fields and insert ignored records, then change only lifecycle state, reorder items, remove a tool, advance the build wait and clear the feed. | Equivalent input keeps the existing output. Real changes preserve ordered items and clear obsolete status. | Nano RPC watch | stream work equivalent progress preserves state and real lifecycle changes still land |

Use `../../scripts/heavy-build.sh zig build test -Dtest-filter="stream work"` from `apps/nano`. Both tests use the registered feed handler and synthetic frames. Retired arenas measure the cost of replacing owned tool output before paint. The count excludes JSON decoding and does not measure screen refresh rate.

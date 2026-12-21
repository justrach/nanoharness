# NanoHarness journal writer

The native macOS arm64 engine uses `encode.fire` for streamed text and reasoning. Rust owns the journal lock, file and sequence bookkeeping. A short destination is not a partial write: the host discards the scratch contents and serializes the complete row with serde, as it does for other events and portable builds. Only one scratch allocation is retained per `RunJournal`, with a 64 KiB retention limit, not a row size limit.

| Case | Synthetic input | Required behavior |
| --- | --- | --- |
| FE1 | Empty text, with and without an unterminated previous row | Optional leading LF, one trailing LF, exact JSON header and suffix |
| FE2 | Decimal width changes, high bit set, `u64::MAX` | Unsigned, exact sequence number |
| FE3 | All 32 C0 controls | Canonical short escapes or lowercase `\u00xx` |
| FE4 | Quotes, slash, backslash, multilingual UTF-8 and combining marks | No normalization or extra escaping |
| FE5 | Every capacity up to an exact fit, guard bytes on both sides | Reject short output and never modify either guard |
| FE6 | Megabyte-scale plain and escaped deltas | Correct length and bytes across long runs |
| FE7 | Reasoning with and without a torn row, including a sequence above `u32::MAX` | Preserve the distinct reasoning tag, sequence and separator |
| FE8 | Torn prefix, alternating event kinds, dense escapes, 80 KB text, completion | Exact serde bytes, replay all new rows, reuse small buffer and release oversized allocation |
| FE9 | 1,024 warm writes of a 1 KiB text delta (`--test journal_alloc`) | Same bytes as the old two-buffer writer, less than a tenth of its cumulative requested Rust heap bytes |

FE1–7 run directly against the native library (`--test fire_encode`); FE8 runs through `RunJournal::append` (`--lib mixed_appends_match_serde_and_bound_scratch`) with and without `HARNESS_FIREC`. The six initial fixtures failed against a no-output stub before implementation. Fire's `axioms crates/engine/src/encode.fire --lib nanoharness_encode` checks the declared contracts with no capabilities or external symbols. The byte fixtures and serde comparison check wire compatibility separately; partial functions do not prove termination.

## Mutation results

Of 21 mutations, Fire rejected two weaker bounds checks and the first seven tests caught 15 changes to escaping, digits, framing and incomplete writes. Two additional cases caught the four survivors: escaping an apostrophe, rejecting U+10FFFF, always inserting a reasoning separator and narrowing a reasoning sequence to 32 bits.

## Full-engine comparison

The macOS arm64 headless builds replayed each other's mock transcripts in both directions (`scripts/bench-engine-size.mjs --port-parity --repeat=200`). The binary changed from 15,265,760 to 15,265,712 bytes. Across 16 alternating samples per build (`--macos-memory --samples=16 --repeat=200`), median physical footprint was 11.53 → 11.64 MB at startup and 14.14 → 14.03 MB after replay. Startup RSS was 25.56 → 25.48 MB and replay RSS 29.43 → 29.18 MB. The ranges overlap. FE9 measured 4,522,688 → 0 bytes of cumulative Rust allocation requests over 1,024 warm writes on both native and portable builds. The shared buffer accounts for the improvement; this measures churn, not peak or resident memory. The default worker cap remains four: reducing it to two saved memory but left too little margin for synchronous blocking I/O.

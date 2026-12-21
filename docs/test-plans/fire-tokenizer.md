# Qwen4 tokenizer and full context

On Apple Silicon with `HARNESS_FIREC` set, the native engine uses checked Fire
for splitting and ranked byte-pair merges on the matching Qwen4 pipeline.
Rust validates the pipeline, prepares tables, recognizes markers and decodes
bytes. The default `hf-tokenizers` feature keeps the general tokenizer for
Flint, Inkling, other configurations and builds without the native compiler.
`--no-default-features` is for a Qwen4-only native build; it is not a
replacement for the multi-model package. The reference remains a test dependency.

| Id | Caller | Then | Layer | Test |
|---|---|---|---|---|
| FT-1 | Encodes overlapping merges, ties and vocabulary-only words | Exact reference IDs and decoded text | rule | `ranked_merges_and_whole_piece_lookup` |
| FT-2 | Encodes whitespace, contractions, punctuation, digits and adjacent markers | No cross-boundary merges or marker loss; exact reference IDs and text | rule | `split_boundaries_and_added_tokens` |
| FT-3 | Encodes mixed scripts and decodes raw byte tokens and incomplete UTF-8 | Reference IDs and lossy text match | rule | `byte_level_unicode_and_partial_decode` |
| FT-4 | Loads corrupt or incompatible metadata | Rejects instead of silently changing behavior | failure | `rejects_malformed_or_unsupported_tokenizers` |
| FT-5 | Opts into pinned multilingual, marker and 131072-digit parity | Exact reference IDs and decoded text | integration | `pinned_qwen4_parity` |
| FT-6 | Fills 126,976 prompt slots and reserves 4,096 for output | Two prefills, correct usage, full output | backend | `exact_fit_uses_two_prefills_and_returns_the_full_output_budget` |
| FT-7 | Adds one more prompt token | HTTP 400 before worker creation | failure | `one_token_over_with_reserved_output_is_rejected_before_worker_launch` |
| FT-8 | Supplies the pinned tokenizer with a rendered chat | Both worker frames match reference IDs, one extra digit refused | integration | `qwen4_full_context_matches_reference_in_both_worker_frames` |
| FT-9 | Loads a WordLevel checkpoint for any local model | Default build still encodes and decodes | fallback | `nonstandard_tokenizers_keep_the_general_loader` |

The tokenizer tests started red against a stub. The existing backend limits
already passed the synthetic boundary tests. No context or output cap changed.
The full-context integration uses the real tokenizer and a synthetic worker,
not model weights or GPU inference.

## Reproduce

Set `HARNESS_FIREC` to the absolute path of Fire 0.0.3.10 on Apple Silicon.
Run `scripts/heavy-build.sh cargo test --locked -p harness-engine --test fire_tokenizer --test flint_max_tokens`.
For the two opt-in tests, point `QWEN4_TOKENIZER` at the manifest's
`tokenizer.json` (SHA-256 `acfb8b5f1aefe5b6705cb33f4bd82e0525efcd6c26658f26a15397696983262e`)
and append `-- --include-ignored`. To test the slim build add
`--no-default-features` before `--`. Run `scripts/heavy-build.sh cargo test --locked -p harness-engine --lib flint`
with and without `HARNESS_FIREC` for the default loader.

## Mutation results

The direct Fire byte-ABI probes caught all five split mutations (short and long
contractions, final space, punctuation following a newline and number/word
boundaries). The unmodified splitter agreed with the pattern on 11,526 inputs.
Four merge mutations changed existing examples: reversing ties, using position
before rank, skipping the merged edge and leaving a stale backlink. The fifth,
skipping the previous edge, initially survived because `xbc` bypasses merging
via whole-piece lookup. `xbca` exposes it and `xbcd` tests competing edges.
The unmodified merger also matched a greedy oracle on 3,905 short inputs.

# Native Fire worker request JSONL

The oracle is the original `ChildFlintWorker::request` path: `serde_json::to_string(req)` plus one LF. Check exact and spare capacity, one byte short, and guards on both sides of every destination. Failure may modify scratch bytes within the destination.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| FR-1 | Sends empty and singleton token lists with all four reset/logits combinations | The bytes and length match the oracle, including the empty array, both independent flags and LF | Native integration | `empty_and_singleton_frames_preserve_flags` |
| FR-2 | Sends IDs across 32-bit and signed 64-bit boundaries through `u64::MAX`, with token and limit values through `u32::MAX` | Unsigned decimal fields and ordered token values match the oracle without narrowing | Native integration | `unsigned_fields_keep_their_full_width` |
| FR-3 | Sends values around every representable positive power-of-ten digit transition | Decimal widths and zero padding within numbers match the oracle in every integer field | Native integration | `decimal_width_transitions_match_serde` |
| FR-4 | Supplies every capacity from zero through the exact size of a mixed request | All short slices return `None`, including when only the LF is missing; exact fit returns the complete length | Failure boundary | `every_short_capacity_is_rejected` |
| FR-5 | Sends one full 65,536-token native chunk with alternating small and large values | Every token and separator, the suffix and the total byte count match the oracle | Native integration | `full_native_chunk_matches_serde` |
| FR-6 | Sends an empty array with both flags false and maximum request ID and limit | All 100 bytes fit in the allocated frame | Native integration | `widest_empty_frame_fits_allocation` |
| FR-7 | Sends `1_001_003` and `1_999_999_999` | A nonzero middle triplet and a carry boundary retain all digits | Native integration | `wide_interior_triplets_and_million_carry_match_serde` |

The initial five tests all failed against the stub. They caught 9/12 mutations:
wrong field, flag mask, partial success, trailing comma, missing LF, three
incorrect grouping thresholds and lost low-group padding. FR-6 caught the
99-byte allocation mutant. FR-7 caught middle-group zeroing and inaccurate
million division. All 12 mutations were detected with the added cases.

## Reproduce the comparison

On macOS arm64, set `HARNESS_FIREC` to the absolute Fire 0.0.3.10 driver path.

```sh
"$HARNESS_FIREC" axioms crates/engine/src/request.fire --lib nanoharness_request
scripts/heavy-build.sh cargo test --locked --profile headless -p harness-engine \
  --test fire_request -- --include-ignored --test-threads=1 --nocapture
```

The optimized Cargo test checks the bytes before timing. Median ns/frame
across 15 rounds after warmup, rotating method order, on seeded synthetic
inputs. `serde_string` and `fire_alloc` include allocation and the LF; the
other two reuse buffers. No model execution, tokenization or pipe I/O.

| Workload | Bytes | Serde string | Serde reused | Fire allocated | Fire reused | Allocated speedup |
|---|---:|---:|---:|---:|---:|---:|
| single | 84 | 241 | 220 | 121 | 106 | 1.99× |
| followup | 498 | 1537 | 1230 | 616 | 572 | 2.50× |
| prompt | 26918 | 68443 | 67661 | 30952 | 30173 | 2.21× |
| prefill | 429649 | 1044816 | 1052033 | 478591 | 476291 | 2.18× |
| small-ids | 254923 | 841891 | 838125 | 448233 | 436841 | 1.88× |
| wide-ids | 704035 | 987458 | 952600 | 568133 | 544083 | 1.74× |

During tuning, an isolated runner used the same request fields, fixtures,
locked Serde and size optimization. Its 65,536-token speedups vs its own
Serde baseline were 0.87× (individual digits), 0.78× (arithmetic pairs),
1.40× (triplets), 1.56× and 1.48× (two arithmetic width variants), **1.80×**
(triplets with a width table) and 1.63× (separate small-token path).
The table above is the final workspace build, not that runner. The selected
writer uses a 5,000-byte static table and allocates up to 720,996 scratch
bytes per native chunk instead of retaining a large worker buffer.
The default headless executable grew from 14,966,336 to 14,982,864 bytes.
Portable requests and response decoding still use Serde.

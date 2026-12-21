# Fire journal frame boundaries

`first` and `last` return the zero-based byte offsets of the first and last LF in the supplied slice, or `None`. Compare both directions with Rust's `position` and `rposition` on synthetic bytes. These tests exercise the scanner and slicing at a replay boundary, not file I/O or JSON decoding (see [journal replay](journal-window.md)).

| Id | Caller | Required result | Layer | Test |
|---|---|---|---|---|
| FF1 | Scan empty input, an unterminated row, CRLF, leading, trailing or adjacent LFs | Only LF counts; index zero differs from no match. | rule | `only_lf_delimits_rows` |
| FF2 | Scan short slices at all eight starting alignments with LF guards outside the slice | Ignore the guards. Find a lone LF in every lane, including partial words, without confusing adjacent `0x0b` bytes for LF. | boundary | `short_slices_respect_both_bounds` |
| FF3 | Scan each possible byte value and deterministic mixed binary data | NUL, high bytes and invalid UTF-8 neither terminate the search nor match LF. | rule | `binary_data_matches_byte_iteration` |
| FF4 | Scan large slices at varying offsets with absent, single and multiple LFs around 64 KiB boundaries | Both offsets stay slice-relative and retain all index bits, even beyond the second window. | boundary | `large_offsets_survive_window_boundaries` |
| FF5 | Start a 64 KiB tail window inside a wide row, then walk backward through the suffix and the re-read prefix | Recover the same rows as a full reverse split, including the wide row, an empty row and a torn tail, exactly once. | replay | `reverse_slices_preserve_the_cut_row` |
| FF6 | Cut the same binary input at every buffer size | Match forward and reverse splits, including a one-byte unterminated tail. | streaming | `arbitrary_reader_cuts_preserve_records` |
| FF7 | Interrupt a refill and then fail the visitor | Retain the partial record; return the visitor error immediately. | streaming | `interrupted_refill_preserves_partial_row_and_propagates_visitor_errors` |
| RA1 | Repeat absolute reads into a subslice | Read only the window, preserving both guards. | I/O | `repeated_reads_use_absolute_offsets` |
| RA2 | Read across or beyond EOF | Preserve the unused suffix; do not wrap offsets over 4 GiB. | I/O | `short_read_preserves_the_unfilled_suffix`, `at_and_past_eof_do_not_wrap_or_write` |
| RA3 | Empty file, empty destination, or more than one syscall | Stop at EOF or fill the destination exactly. | I/O | `empty_file_and_empty_destination_return_zero`, `fills_across_multiple_journal_windows` |
| RA4 | Write-only descriptor or native offset overflow | Preserve errno, reject invalid ranges before writing. | failure | `write_only_descriptor_is_an_error_not_eof`, `rejects_window_past_off_t_limit` |
| RA5 | Inject short reads, EINTR and EIO | Retry at the right offset; return the actual error even after progress. | native fault injection | `retries_eintr_after_short_read`, `error_after_short_read_is_not_eof` |

## Trust boundary

The native macOS arm64 engine calls `frames.fire` in checked `--lib` mode for both scans. Fire checks `Bytes` indexing and arithmetic; the recursive functions are partial. No capabilities or imports. Rust lends the slice, checks the result, handles spanning rows, decodes JSON and owns the files. Reverse scans no longer allocate an index of every row. The portable path uses Rust scans and seek/read instead of either native object.

Fire 0.0.3.10 has `Io.pread` but rejects `[Io]` at checked library entries. Only `read_at.fire` uses `--system` (proof **skipped**). Its complete foreign interface is Darwin `pread` and `__error` for thread-local errno. The host checks the signed offset range, lends the open descriptor and a writable slice, and translates negative errno. [Firelang PR 110](https://github.com/justrach/firelang/pull/110) exposes named system objects and their trust reports through the public driver. Until released, the pinned toolchain's compiler emits this one object directly. The fault suite substitutes private test calls in a temporary object; it never interposes on libc.

```sh
# Unset HARNESS_FIREC for the portable path. For native, set it to the
# absolute path of the pinned macOS arm64 release driver.
scripts/heavy-build.sh cargo test --locked -p harness-engine --test fire_frames --test fire_read_at --test journal_window
# Native only:
"$HARNESS_FIREC" axioms crates/engine/src/frames.fire --lib nanoharness_frames
"$HARNESS_FIREC" axioms crates/engine/src/read_at.fire --system
scripts/heavy-build.sh sh scripts/test-fire-read.sh
```

## Mutation evidence

The first five frame tests failed on a no-match stub and all six initial positioned-read tests failed on an `Ok(1)` stub. Fire rejected both out-of-bounds scan mutations. The differential tests caught wrong delimiters, direction and miss offsets. Reader tests caught missing, overwritten and retained spills, incorrect absolute offsets, early return and swallowed errors. Eight initial survivors motivated the short-tail, refill, visitor-error, errno, offset-overflow and injected syscall cases. The independent mutation runs accounted for all 11 framing and 9 read mutations.

## Whole-engine comparison

On macOS arm64, the headless builds before and after this slice exchanged identical synthetic transcripts in both directions. Binary size was 15,265,664 → 15,265,760 bytes. Across ten samples, median physical footprint was 11.72 → 11.44 MB at connected startup and 13.17 → 13.49 MB on replay. Startup RSS was 25.58 → 25.32 MB. The sample ranges overlap; this is not evidence of a memory win or a 10 MB cap.

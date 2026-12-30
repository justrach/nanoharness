# Test plan: downloading Qwen4's weights in the app

Settings → Agents → NanoAttention, with Qwen4-35B-A3B selected: **Download
weights** fetches the 4-bit weights and the DFlash2 draft into
`~/.harness/models` instead of opening a browser page. Flint INT4 and
Inkling 2 Mini keep the browser link.

Where things are:

- Rules, the downloader, the HTTP transport and the free-space probe:
  `crates/engine/src/model_download.rs`. Tests:
  `crates/engine/src/model_download_tests.rs` (the downloader on an
  in-memory transport) and `crates/engine/src/model_download_net_tests.rs`
  (the real transport against a loopback listener, the probe, the restart
  record).
- The shipped manifest, as data: `crates/engine/manifests/qwen4.json`.
- The status the card reads: `NativeFlintStatus.downloads`
  (`crates/engine/src/flint.rs`).
- The card's rules: `apps/nano/src/native_flint.zig`. Tests:
  `apps/nano/src/tests_native_download.zig` (rules) and
  `apps/nano/src/tests_ui_native_download.zig` (the card under `ui.Tester`).
- Shared data: `protocol/desktop/model-download.json` (how a byte count
  reads) and three requests in `protocol/desktop/requests.json`.
- Scenes: `apps/nano/scenes/native-model-download.json` and its dark twin
  `native-model-download-dark.json`.

All data is synthetic: a made-up repository of files a few kilobytes long
with hashes computed in the test, an in-memory transport, a fake free-space
probe, temp folders and scripted engine replies. No test reaches the network,
a real models folder or a browser. Randomness is a seeded xorshift. There are
no sleeps; the one test about time (ND-53) drives `App.tick` and the Tester's
clock.

## What the tests fix that the request left open

Each is a decision of the test author; change the row and its test together.

1. **Cancel keeps the bytes and returns to "not downloaded".** The request
   says cancel keeps `.part` files, and that a paused card offers Cancel. So
   Pause ends in *Paused* (Resume, Cancel), and Cancel ends in *Not
   downloaded* with the kept bytes counted; the Download button's note then
   says "12.4 GB already downloaded" and a new download continues from them
   (ND-17, ND-32, ND-44, ND-48). Nothing in this change deletes partial files.
2. **What survives a restart.** Progress is read from the files on disk. A
   failed or cancelled download also comes back as failed (same message) or
   not downloaded, which needs a small record beside the files; an engine
   killed mid-download leaves no record and comes back as *Paused at N of M*
   (ND-29 to ND-33). The record is `<models folder>/<model>.download.json`
   (`~/.harness/models/qwen4.download.json` in the app), written to a
   temporary file and renamed. Starting a download removes it, so a run that
   is killed never comes back as the run before it; a record that is missing
   or isn't whole JSON is no record (ND-66, ND-67).
3. **A finished file is trusted by size when reporting status and hashed
   when a download starts.** Status polls never hash (ND-29, ND-33, ND-35); a
   file with the right size and the wrong bytes is caught by the next start
   and fetched again (ND-27).
4. **Free-space margin: 2 GB** (decimal) beyond the bytes still to fetch
   (ND-5, ND-25, ND-26).
5. **Sizes read in decimal units, one decimal place, rounded down**
   ("32.9 GB", never ahead of the bytes on disk), shared by the engine's
   messages and the card as a vector (ND-7, ND-40). The button's note rounds
   the total to the nearest whole GB ("about 33 GB").
6. **Which failures offer Retry.** Retry: a dropped connection, a short
   body, a hash mismatch, HTTP 408, 429 and 5xx. No Retry: not enough disk
   space, HTTP 401/403/404, a redirect off HTTPS, a write error, an unsafe
   manifest path (ND-6). After a failure Retry can't fix, the card shows
   **Download weights** again, so there is still a way forward once the cause
   is dealt with (ND-51).
7. **The transport does not follow redirects**; the downloader does, to
   HTTPS only, carrying the byte range (ND-22, ND-23).
8. **Requests.** `StartNativeModelDownload` (also resume and retry),
   `PauseNativeModelDownload` and `CancelNativeModelDownload`, each
   `{modelKind, targetDeviceId?}` and each answered with the native status.
   The card learns of progress by asking `GetNativeFlintStatus` again while a
   download is downloading or verifying, and stops asking when it ends
   (ND-53).
9. **An engine that reports no download for a model** (Flint, Inkling, an
   older engine, or a state this build doesn't know) leaves the card as it is
   today, browser link included (ND-41, ND-47). The existing test
   `NanoAttention model choice and buttons are 32-point keyboard controls`
   covers that case for Qwen4 and is unchanged.
10. **After a download completes, the engine saves the downloaded folder as
    Qwen4's weights folder**, so the card and the server use it (ND-38).
11. **While a download is under way the card drops the "Download the …
    weights (about 32 GB) …" setup hint**, which would contradict it (ND-47).
12. **No clock is injected into the engine**: nothing in this change depends
    on time there (no speed, no time remaining, no retry backoff).

## Scenarios

Layers: *rule* is a pure function; *vector* a rule two implementations share
as data; *engine* the downloader on the fake transport; *state* a restart;
*failure* an error path; *refusal* something that must not happen; *perf* a
test of the shape; *status* what the engine reports; *UI tree* the card under
`ui.Tester`; *end to end* the scene.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| ND-1 | Builds the URL of a weights shard, a draft file and a nested path | `https://huggingface.co/<repo>/resolve/<revision>/<path>` | rule | `download_file_url_follows_the_hugging_face_resolve_shape` |
| ND-2 | Asks for the Range header from byte 1, 1536 and 4840536295 | `bytes=<n>-` | rule | `download_range_header_asks_from_the_bytes_on_disk` |
| ND-3 | Plans one file from what is on disk (13 cases) | Missing or an empty `.part` → download; a partial `.part` → resume from its length; a full `.part` or an unchecked finished file → verify; verified → skip; wrong size, wrong hash or an oversized `.part` → redownload | rule | `download_plan_table_covers_missing_partial_complete_and_wrong_files` |
| ND-4 | Sums progress over the weights and the draft | Bytes done over bytes total across every file; an oversized `.part` counts as its file's size; the real model's 33 GB doesn't overflow | rule | `download_progress_sums_weights_and_draft` |
| ND-5 | Checks free space against what is left | Allowed at exactly remaining + 2 GB, refused one byte under; the message carries needed, free and how much to free ("34.9 GB", "23.0 GB", "11.9 GB") | rule | `download_free_space_rule_refuses_below_remaining_plus_margin_with_numbers` |
| ND-6 | Maps each failure to its message and whether Retry helps (14 cases) | Each message names the file (or the path, or the sizes) and the reason; Retry only where decision 6 says | rule, failure | `download_failures_name_the_file_and_say_why` |
| ND-7 | Formats byte counts from `protocol/desktop/model-download.json` in the engine | Exactly the vector's text | vector | `download_sizes_format_as_the_shared_vector_says` |
| ND-8 | Parses a manifest for a model that doesn't exist yet and gives it to a downloader | It parses to repo, revision, folder and files; the downloader reports it not downloaded with its total and folder, with nothing else to register | rule | `download_manifest_is_data_another_model_can_add` |
| ND-9 | Validates manifests whose file path or folder is absolute, has `..`, is empty or nested, or whose hash isn't 64 lowercase hex | Each is refused naming the path or file; parsing runs the same checks | refusal | `download_manifest_refuses_paths_that_leave_the_folder` |
| ND-10 | Reads the manifests this build ships | `qwen4`, `glimmer`, and `glimmer_int8` with non-colliding folders: Qwen4 weights from `https://codegraff.com/qwen4/files/weights/` (`mlx-community/Qwen4-35B-A3B-4bit` at `8f55c017…`) and draft (`RadixArk/Qwen4-35B-A3B-Dflash2` at `cb9d9b21…`, ~33 GB); Glimmer INT4 weights from `https://codegraff.com/glimmer/files/weights/` (`meta-models/Muse-Glimmer-1.5-30B-INT4` at `a40eef96…`) into `muse-glimmer-1.5-30b-int4` and INT4 draft from `https://codegraff.com/glimmer/files/draft/` (`meta-models/Muse-Glimmer-1.5-30B-INT4-assistant` at `1966a87a…`, 17.8 GB total); Glimmer INT8 weights from `https://codegraff.com/glimmer/files/weights-int8/` (`netprojects/Muse-Glimmer-1.5-30B-MLX-8bit` at `54dcae86…`) into `muse-glimmer-1.5-30b-mlx-8bit` and BF16 draft from `https://codegraff.com/glimmer/files/draft-bf16/` (`meta-models/Muse-Glimmer-1.5-30B-assistant` at `f8417c12…`, 39.0 GB total); every part carries its pinned shard sizes, draft SHA-256, `LICENSE`, `NOTICE`, and (for Glimmer) `USAGE_POLICY.md` | rule | `download_shipped_manifest_pins_qwen4_weights_and_draft` |
| ND-11 | Downloads the synthetic model | While a file's bytes arrive it exists only as `<name>.part`; afterwards every file is under its final name with the manifest's bytes and no `.part`; one plain GET per file; complete, bytes done = total | engine | `download_writes_part_files_and_renames_only_after_verifying` |
| ND-12 | Listens to a download's reports | Start answers *downloading* at once; each file is reported downloading then verifying; progress never goes down; the last report is *complete* with no current file | engine | `download_reports_downloading_then_verifying_then_complete` |
| ND-13 | Downloads when a shard arrives with the right length and wrong bytes | Failed, naming the file and "SHA-256"; its `.part` is deleted and no file has its name; Retry fetches it whole and completes | failure | `download_hash_mismatch_deletes_the_part_and_names_the_file` |
| ND-14 | The connection drops 1536 bytes into a shard, then the download is retried | Failed naming the file and "connection reset", retryable, `.part` holds 1536 bytes; the retry asks from byte 1536, resumes any in-flight sibling `.part` from its offset without restarting from byte 0, and completes with exact total bytes served | engine, failure | `download_interrupted_resumes_from_the_bytes_on_disk` |
| ND-15 | Resumes against a server that answers 200 with the whole file | It asked from byte 1536; the finished file is one copy of the right bytes | engine | `download_restarts_a_file_when_the_server_ignores_range` |
| ND-16 | Pauses mid-shard, then resumes | Paused, no error, `.part` kept, nothing half renamed, no chunk asked for after the one in flight; resume asks from the `.part`'s length and completes | engine | `download_pause_keeps_parts_and_resume_finishes` |
| ND-17 | Cancels mid-shard, then downloads again | Not downloaded; the chunk in flight is the last asked for and no further request is made; `.part` kept and counted; nothing half renamed; the new download continues from the `.part` | engine | `download_cancel_stops_promptly_and_keeps_parts` |
| ND-18 | Starts twice while the first is still waiting on the server, then starts a finished download | Both answer *downloading*; each file is fetched once; starting again when complete fetches nothing | engine | `download_started_twice_runs_once` |
| ND-19 | Validates the downloaded folder | `validate_checkpoint_dir` accepts it as Qwen4 and `detect_qwen4_draft_dir` finds the sibling draft | engine | `download_result_validates_as_a_checkpoint_with_its_draft` |
| ND-20 | Starts a download whose manifest has `../escape.bin`, `nested/../../escape.bin`, an absolute path, or the folder `../outside` | Refused naming the path; no request is made; nothing is written beside or inside the models folder | refusal | `download_refuses_manifest_paths_outside_the_destination` |
| ND-21 | A shard answers 404, 403, 500 or 503 | Failed naming the file and the status; Retry for 500 and 503 only; the error page is not kept as the file | failure | `download_bad_status_names_the_file` |
| ND-22 | A shard redirects to `http://…` | Failed naming the file and "HTTPS", not retryable; the plain-HTTP address is never requested | failure, refusal | `download_refuses_a_redirect_to_plain_http` |
| ND-23 | A shard with 1024 bytes on disk redirects to another HTTPS address | The redirect is followed with the range from byte 1024; complete | engine | `download_follows_an_https_redirect_with_its_range` |
| ND-24 | A shard's body ends cleanly after 1024 of 4096 bytes | Failed naming the file, "1.0 kB" and "4.0 kB", retryable; no file has its name | failure | `download_short_body_names_the_file` |
| ND-25 | Starts with 1.5 GB free, then with exactly the files plus the margin | Failed before any request or file: "2.0 GB" needed, "1.5 GB" free, "500.0 MB" to free, not retryable; with enough space it completes | failure, refusal | `download_refuses_to_start_without_enough_free_space` |
| ND-26 | Starts with 2048 bytes already in a `.part` and space for only the rest plus the margin | It starts, asks from byte 2048 and completes | engine | `download_free_space_counts_only_what_is_left` |
| ND-27 | Starts with one finished file too short and one the right size with other bytes | Both are fetched again whole; complete with the right bytes | engine | `download_redownloads_wrong_size_and_wrong_hash_files` |
| ND-28 | Asks a downloader for `flint` or `inkling` | No status; start is refused naming the model; no request | refusal | `download_of_a_model_without_a_manifest_is_refused_by_name` |
| ND-29 | Pauses, restarts the engine, polls status twenty times, resumes | Paused at the same bytes done of the same total, no error, nothing hashed or fetched by the polls; resume completes, re-fetching at most the chunk that was in flight | state | `download_paused_state_survives_a_restart_without_hashing` |
| ND-30 | Opens a folder with nothing in it, then one an engine killed mid-download left (two finished files and a `.part`) | Not downloaded, 0 of the total, naming the destination; then *paused* at the finished files plus the `.part`, with nothing hashed or fetched | state | `download_killed_mid_way_restarts_as_paused` |
| ND-31 | A shard answers 503; the engine restarts | Failed with the same message, the same Retry answer and the same bytes done; nothing hashed | state | `download_failed_state_survives_a_restart` |
| ND-32 | Cancels mid-shard; the engine restarts | Still not downloaded (not paused), with the kept bytes counted | state | `download_cancelled_state_survives_a_restart` |
| ND-33 | Completes; the engine restarts; polls twenty times; starts again | Complete each time with nothing hashed by the polls; the start fetches nothing | state | `download_complete_state_survives_a_restart` |
| ND-34 | Resumes a 64 kB file whose `.part` holds 60 kB | One request, from byte 61440; at most an eighth of the file is served (a from-scratch fetch serves all of it) | perf | `download_resume_fetches_only_the_remainder` |
| ND-35 | Polls status five times before every chunk of a download, then fifty more after | No poll changes the bytes hashed; the whole download hashes each byte about once (between 1× and 2× the total) | perf | `download_status_polls_do_not_rehash` |
| ND-36 | Reads the engine's native status with a downloader attached | `downloads` has one entry, for `qwen4`: `not_downloaded`, 0 of the total, its destination, no error; the JSON keys are the ones the card reads | status | `native_status_lists_the_qwen4_download_and_none_for_flint_or_inkling` |
| ND-37 | Asks the engine to start, pause or cancel a Flint or Inkling download | Refused naming the model and the page its weights come from; no request | refusal | `native_download_of_flint_or_inkling_points_to_the_browser` |
| ND-38 | Starts Qwen4's download through the engine and waits | The status goes *downloading* → *complete*; Qwen4's weights folder is the downloaded one, valid, with the draft detected, and saved; Flint's and Inkling's folders are untouched | status | `native_download_completion_makes_qwen4_startable_from_its_folder` |
| ND-39 | Pauses, then cancels, through the engine | Each answers with a status; paused, then not downloaded (Cancel works from *paused*) | status | `native_download_pause_and_cancel_answer_with_the_new_state` |
| ND-40 | Formats byte counts from `protocol/desktop/model-download.json` in the card | Exactly the vector's text | vector | `native download sizes format as the shared vector says` |
| ND-41 | Reads a status with a `downloads` entry, each state by name, an unknown state, and a status without `downloads` | Qwen4's entry with its state, bytes, file, folder, error and Retry answer; none for Flint or Inkling; an unknown state or a missing list is no download | rule | `native download status reads the engine's entry for Qwen4 only` |
| ND-42 | Asks the percent of 9 done/total pairs | Rounded down; 100 only when every byte is there; never past 100; 0 of 0 is 0 | rule | `native download percent rounds down and keeps 100 for the end` |
| ND-43 | Asks the progress line in each state | "12.4 GB of 32.9 GB · 37%" downloading, verifying or failed part way; "Paused at …" when paused; nothing before, after, or after a failure that fetched nothing | rule | `native download progress line says done of total and percent` |
| ND-44 | Asks the Download button's note, fresh and after a cancel | "about 33 GB", "DFlash2 draft", the folder, the memory it needs, and no "browser"; after a cancel also "12.4 GB already downloaded" | rule | `native download note states the size, the folder and what is kept` |
| ND-45 | Opens the card with Qwen4 not downloaded, hovers **Download weights**, clicks it | One 32-point button; its note has the size, the draft and the folder and no "browser"; the click sends `StartNativeModelDownload` for `qwen4` and opens no browser page; the engine's answer shows at once (Downloading, Pause) | UI tree | `native download card offers Qwen4's weights with their size and folder` |
| ND-46 | Opens the card mid-download; picks Flint INT4, Inkling 2 Mini, then Qwen4 again; clicks **Pause** | "Downloading <file>", "12.4 GB of 32.9 GB", "37%", **Pause** and **Cancel** once each and no Download, Resume or Retry; the setup hint is gone; Flint and Inkling show **Download weights** with "Opens … in your browser", open that page and send no download request; Pause sends `PauseNativeModelDownload` and the card reads "Paused at …" with **Resume** | UI tree | `native download card shows progress with Pause and Cancel while downloading` |
| ND-47 | Opens the card paused; clicks **Resume**, then **Cancel** | "Paused at 12.4 GB of 32.9 GB", "37%", **Resume** and **Cancel** only; Resume sends the start request and shows Downloading; Cancel sends `CancelNativeModelDownload` and brings back **Download weights**, whose note says "12.4 GB already downloaded" | UI tree | `native download card offers Resume and Cancel while paused` |
| ND-48 | Opens the card while a file is being verified | "Verifying <file>" with the progress line, **Cancel**, and no Download, Resume or Retry | UI tree | `native download card says which file it is verifying` |
| ND-49 | Opens the card after a dropped connection; clicks **Retry** | The message names the file and the reason; "15.1 GB of 32.9 GB" stays; **Retry** and **Cancel**; nothing reads as downloading or done; Retry sends the start request, and the message and Retry leave when the answer is *downloading* | UI tree, failure | `native download card names what failed and offers Retry when it can help` |
| ND-50 | Opens the card after "not enough disk space" | The message with "Free 11.9 GB"; no Retry, Pause, Resume or Cancel; **Download weights** is there for afterwards | UI tree, failure | `native download card says how much disk to free and offers no Retry` |
| ND-51 | Opens the card with the download complete | "Weights: <folder> · DFlash2 draft detected"; no Download, Pause, Resume, Retry or Cancel and no progress line; **Choose weights folder…** remains | UI tree | `native download card shows the weights and no download once complete` |
| ND-52 | Leaves the card open while the engine's status goes 37% → 60% → complete (injected clock) | With no click the card shows 60%, then the complete line; once complete it stops asking, and it never asked more than a few times a second | UI tree, state | `native download card follows the engine until the download ends` |
| ND-53 | Paused; opens another Settings page and comes back; closes and reopens Settings | "Paused at 12.4 GB of 32.9 GB" and **Resume** are there each time | UI tree, state | `native download card keeps its progress across Settings pages` |
| ND-54 | Clicks **Download weights** and the engine refuses the request | The engine's reason is on the card; **Download weights** stays; nothing reads as downloading | UI tree, failure | `native download card says why a download request failed` |
| ND-55 | Focuses **Pause** with the keyboard and presses Enter, then **Resume** and Enter | Each sends its request once | UI keyboard | `native download buttons work from the keyboard` |
| ND-56 | Runs `zig build snap -- scenes/native-model-download.json <out>` | The card mid-download in a window, then fullscreen: `expect` finds "Downloading model-00003-of-00007.safetensors", "12.4 GB of 32.9 GB", "37%", Pause and Cancel; `expectNot` finds no "Download weights" | end to end | `scenes/native-model-download.json` |
| ND-58 | Asks the real transport for a file on a loopback listener | 200, the listener's bytes exactly, no `Range`; the request asks for the bytes as stored (`Accept-Encoding: identity`), names a generic client and carries no cookie, authorization or referrer | engine | `download_http_transport_streams_a_whole_body_without_a_range` |
| ND-59 | Asks the real transport from byte 1536 | The listener saw `Range: bytes=1536-`; 206 and the file's tail | engine | `download_http_transport_sends_the_range_and_reports_206` |
| ND-60 | The listener answers 302 with a `Location` | The transport reports 302 and the location; the address it points to is never requested | refusal | `download_http_transport_reports_a_redirect_and_does_not_follow_it` |
| ND-61 | The listener answers 404 | The transport reports 404 as an answer, not as a connection error | failure | `download_http_transport_passes_error_statuses_through` |
| ND-62 | The listener announces 4096 bytes, sends 1024 and closes | The body ends as an error ("the connection dropped"), never as a clean end; the bytes before it are the file's | failure | `download_http_transport_fails_a_body_that_is_cut_short` |
| ND-63 | The listener sends 1024 of 4096 bytes and then nothing, keeping the connection open (idle limit shortened to 0.3 s) | The wait ends as an error that says the connection stalled; as a download failure it names the file and offers Retry | failure | `download_http_transport_fails_a_stalled_body_instead_of_hanging` |
| ND-64 | Asks an address nothing listens on, with a token in its query | "couldn't connect"; the address and its token are not in the message | failure | `download_http_transport_says_when_it_cannot_connect` |
| ND-65 | Downloads two files concurrently through the real transport, one nested and with 8192 bytes already in its `.part` | Complete; both files hold the listener's bytes and no `.part` is left; one request per file, the second from byte 8192; every byte hashed once (23 000 of 23 000); no record is left | engine | `download_over_http_resumes_a_part_file_and_leaves_verified_files` |
| ND-66 | A file answers 503; reads the models folder; restarts; then cuts the record in half, replaces it with text that isn't JSON, empties it, and deletes it | The record is one whole JSON file beside the models with the message and the Retry answer, and nothing else was written there; a restart reads the same status; a broken or missing record is ignored: not downloaded with nothing on disk, *paused* at the `.part`'s bytes with one, no error, nothing hashed | state | `download_record_sits_beside_the_models_and_a_broken_one_is_ignored` |
| ND-67 | A download fails with 500, then is started again and completes | Failed with a record; then complete, the file's bytes right, and no record left | state | `download_starting_again_removes_the_last_runs_record` |
| ND-68 | Asks the real probe for the free space of a temp folder, of a folder under it that doesn't exist yet, and of a relative name that doesn't exist | More than zero for both, of the same order, and the missing folder is not created; the relative name is refused by name | rule | `download_volume_probe_reads_free_space_where_the_models_will_go` |
| ND-69 | Asks where the app keeps downloaded models | `$HOME/.harness/models`; `<data folder>/models` without a home | rule | `download_default_models_root_is_under_the_home_folder` |
| ND-70 | Runs `zig build snap -- scenes/native-model-download-dark.json <out>` | As ND-56, in Codegraff Dark | end to end | `scenes/native-model-download-dark.json` |
| ND-57 | Sends the three download requests (for Flint, which has no manifest) to a real engine with the mock agent | Each is understood: refused by name, never `unknown method` or `bad params` | vector | `the_engine_understands_every_request_harness_nano_sends` (`crates/engine/tests/desktop_requests.rs`) |
| ND-71 | Resolves part file URLs with and without `baseUrl` and validates bad `baseUrl` values | Prefers `<baseUrl><path>` when set; rejects `http://`, missing trailing `/`, query, fragment, and unparseable URLs | rule, refusal | `download_part_file_url_prefers_base_url_and_validates_https` |
| ND-72 | Downloads six files concurrently with a barrier at `DEFAULT_MAX_CONCURRENT_FILES` | Peak active fetches reaches and never exceeds 4; all files complete with exact byte total and hash count | engine, perf | `download_fetches_multiple_files_concurrently_up_to_limit` |
| ND-73 | Downloads four `codegraff.com/qwen4/files/weights/` files through the real HTTP transport against a loopback barrier | Four concurrent HTTP requests overlap simultaneously against `/qwen4/files/weights/*`; all four verify cleanly | engine, perf | `download_over_http_runs_concurrent_requests_against_loopback` |
| ND-74 | A shard redirects with 301, 302, 303, 307 or 308 | Each is followed; complete | engine | `download_follows_every_redirect_status` |
| ND-75 | Resumes a shard against a server that answers 416 to the range | The `.part` is discarded and the file fetched whole: requests from byte 1536, then plain; complete | engine | `download_starts_a_file_over_when_its_range_cannot_be_served` |
| ND-76 | Opens a folder where every file is a whole `.part`; then starts | *Paused* at every byte, not complete; the start verifies and renames each and fetches nothing | status | `download_with_every_byte_in_part_files_is_not_complete_until_verified` |
| ND-77 | Completes, cuts one finished file short, restarts the engine | Not complete; that file's bytes are not counted | status | `download_with_a_wrong_size_file_is_not_complete` |
| ND-78 | A shard's server sends the file and then 10 000 more bytes | The `.part` never passes the manifest's size; the file is the manifest's bytes; at most the chunk that crossed the end was served beyond it; complete | refusal | `download_never_writes_more_than_the_manifest_size` |
| ND-79 | Starts with a wrong-size file under a shard's final name and a partial `.part` beside it | The wrong file is gone before any of the shard's bytes are fetched; the fetch continues from the `.part` | engine | `download_removes_a_wrong_file_before_fetching_its_bytes` |
| ND-80 | Starts with a `.part` longer than its file | It counts as the file's size; it is discarded and the file fetched whole | engine | `download_discards_a_part_longer_than_its_file` |
| ND-81 | Cancels mid-shard and pauses before the cancel has stopped | The pause answers *not downloaded*; it ends not downloaded, and stays so across a restart | state | `download_cancel_stands_against_a_pause_that_follows_it` |
| ND-82 | A shard answers 503; cancels | Not downloaded with no error and no Retry, the kept bytes counted, no request; the same after a restart | state | `download_cancel_after_a_failure_returns_to_not_downloaded` |
| ND-83 | A download fails with 500; starts again and looks before the first answer arrives | The record is already gone: an engine killed now comes back *paused* with no error | state | `download_start_removes_the_last_runs_record_before_it_fetches` |
| ND-84 | Plans an empty file whose `.part` is empty | Download, as for any empty `.part` | rule | `download_plan_fetches_an_empty_file_whose_part_is_empty` |
| ND-85 | Pauses as the verifying of a whole `.part` with wrong bytes begins | Paused at once; the `.part` is still a `.part` with its bytes, and no file has the final name | refusal | `download_paused_while_verifying_a_part_leaves_it_a_part` |
| ND-86 | Reads Qwen4's saved weights folder before every chunk of a download through the engine | Unchanged until the download is complete; then the downloaded folder | status | `native_download_saves_the_weights_folder_only_once_complete` |
| ND-87 | Resumes against a server that answers 206 from 512 bytes before the offset asked for | Failed naming the file and "SHA-256", retryable; no file and no `.part`; a retry against an honest server completes | failure | `download_wrong_range_offset_never_becomes_the_file` |
| ND-88 | A shard's body is empty; a manifest lists an empty file | "0 bytes of 4.0 kB", retryable, no file; the empty file downloads to a file of no bytes, 0 of 0 before and complete after | failure, engine | `download_handles_an_empty_body_and_an_empty_file` |
| ND-89 | Mid-shard: pause, start, cancel, cancel, start, pause, pause, start, start (twenty rounds) | Each answers with the state it asked for; it ends complete with the shard fetched once from the start and once from byte 1024, no other file twice, every byte served once, no record | state | `download_survives_start_pause_and_cancel_in_quick_succession` |
| ND-90 | Opens a folder whose record says `complete`, has an unknown outcome, lacks fields, isn't an object, or is a megabyte of text; a failed record beside finished files; a paused record with no files | Nothing on disk is nothing downloaded, with no error and nothing hashed; finished files are complete whatever the record says; a record never makes it complete or downloading | state | `download_record_that_claims_more_than_the_files_show_is_not_believed` |
| ND-91 | Starts into a models folder that is read-only | Failed naming the first file and "Permission denied", not retryable, 0 bytes, nothing written | failure | `download_into_a_read_only_models_folder_says_so` |
| ND-92 | The weights folder is removed mid-shard; starts again | Failed naming the shard, which has no final name; the new start completes | failure | `download_whose_folder_is_removed_part_way_fails_and_can_start_again` |
| ND-93 | Starts with a symlink under a shard's final name, to a file of the right size and other bytes outside the models folder | The link is replaced by the downloaded file; the file it pointed to is untouched | refusal | `download_replaces_a_symlink_under_a_final_name_and_leaves_its_target` |
| ND-94 | Starts with a shard's `.part` a symlink to a file outside the models folder, or to a name there that doesn't exist | Nothing outside the models folder is written or created. **Defect: fails as committed** | refusal | `download_does_not_write_through_a_part_symlink` |
| ND-95 | Starts with the weights folder a symlink to a folder outside the models folder | Nothing is written there. **Defect: fails as committed** | refusal | `download_does_not_write_through_a_folder_symlink` |
| ND-96 | Validates manifests with the same path twice, two paths or folders that differ only by case, a file named as another's `.part`, a file and a folder with one name, two parts writing one file, a folder named as the restart record | Each is refused. **Defect: fails as committed** | refusal | `download_manifest_refuses_two_files_with_one_destination` |
| ND-97 | Validates manifests with a file path ending in `/`, a NUL in a file path, a NUL in the model name | Each is refused. **Defect: fails as committed** | refusal | `download_manifest_refuses_names_no_file_can_have` |
| ND-98 | A shard redirects to `http://user:password@…` | The message, and the record, name the host and leave out the password. **Defect: fails as committed** | failure | `download_insecure_redirect_message_leaves_out_credentials` |
| ND-99 | Cancels mid-shard and starts again before the cancel has stopped; looks while the second run is fetching | No record is on disk, and an engine killed then comes back *paused*. **Defect: fails as committed** | state | `download_restarted_over_a_cancel_that_is_still_stopping_leaves_no_record` |
| ND-100 | Free space falls to 1.0 GB while the first shard arrives | Failed with "Not enough disk space" and "1.0 GB", not retryable; the next file is not requested. **Defect: fails as committed** | failure | `download_stops_when_free_space_falls_under_the_margin_part_way` |
| ND-101 | Opens the card while a file is downloading, then while one is verified | The pill beside the title does not read "Weights needed". **Defect: fails as committed** | UI tree | `native download card's badge does not ask for weights while they download` |
| ND-102 | Presses **Download weights** twice before the engine's first answer | One `StartNativeModelDownload`; after the answer **Cancel** sends its request | UI tree | `native download card sends one request for two presses before the answer` |
| ND-103 | Leaves the card open while a file is verified and the engine then reports complete (injected clock) | The card asks again and shows the complete line | UI tree, state | `native download card keeps asking while a file is verified` |
| ND-104 | Opens the card failed or downloading with a 600-character file name and a 2 400-character message, and downloading a file with an Arabic and Chinese name, at 820 × 620, 1120 × 920 and 2560 × 1440 | **Retry** or **Pause**, and **Cancel**, are wholly inside the window's width and the progress line is shown at each size; the non-Latin name is shown as it is | UI tree | `native download card keeps its buttons on screen with very long and non-Latin text` |
| ND-105 | Hovers **Download weights** when the folder's path is 405 bytes long | The note still has the size, the folder and the kept bytes. **Defect: fails as committed** | UI tree | `native download card states the size and folder when the folder's path is long` |
| ND-106 | Clicks **Resume** with the engine disconnected | No request; the card says the engine is not connected (or doesn't offer the button). **Defect: fails as committed** | UI tree, failure | `native download card says the engine is not connected instead of ignoring a click` |
| ND-107 | Reads a status whose `downloads` has an unknown model, no model, entries that aren't objects; fields of the wrong type; negative, fractional and 27-digit numbers; more done than there is | An unknown model is nobody's download (not Flint's); wrong types and wild numbers read as none; the bar and the percent never pass full | rule | `native download status ignores entries it cannot read and takes wild numbers as none` |
| ND-108 | A shard arrives with wrong bytes while a folder has its final name | Failed with "SHA-256", retryable, `.part` gone: the bytes are checked before anything is moved to that name | failure | `download_wrong_bytes_are_a_hash_mismatch_whatever_holds_the_final_name` |
| ND-109 | Asks the status of a manifest whose path is `../escape.bin` while that file exists, whole | Not downloaded, 0 bytes: nothing outside the folder is read | refusal | `download_status_of_an_unsafe_manifest_reads_nothing_from_disk` |
| ND-110 | Starts twice while the first waits on the server, then pauses | The pause answers *paused* and reaches the run that is fetching: at most the request in flight, paused, not every byte | engine | `download_started_twice_is_one_run_that_pause_stops` |
| ND-111 | A shard redirects to `http://…?X-Signature=…#…` | The message names the address without its query or fragment; so does the record, and the message after a restart | failure | `download_insecure_redirect_message_leaves_out_the_query` |
| ND-112 | Sends `PauseNativeModelDownload` then `CancelNativeModelDownload` for Qwen4 to a real engine whose (temp) models folder holds a `.part` and no record | Paused with the `.part`'s 13 bytes, then not downloaded with them: each request does its own thing | vector | `the_engine_understands_every_request_harness_nano_sends` (`crates/engine/tests/desktop_requests.rs`) |
| ND-113 | Opens the card with every file downloaded and the folder not accepted by the engine | The engine's reason is on the card; nothing reads as detected or downloading | UI tree | `native download card says why finished weights were not accepted` |
| ND-114 | The same card | Some control starts the download again, which is what hashes the files and fetches a wrong one anew. **Defect: fails as committed** | UI tree | `native download card offers a way on when finished weights were not accepted` |
| ND-115 | Asks Cancel's note with nothing downloaded, then with 12.4 GB | "Stops the download."; then also "12.4 GB already downloaded stays on disk" and that downloading again continues from it | rule | `native download cancel note says what stays on disk` |
| ND-116 | Validates a manifest whose file path or folder has a backslash, or whose folder is `..` or `.` | Refused naming the path | refusal | `download_manifest_refuses_backslashes_and_a_bare_dot_folder` |
| ND-117 | A shard redirects five times and then arrives; another redirects in a loop | The five are followed; the loop fails naming the file and "redirected too many times" after the first address and five redirects (six requests), with no `.part` | failure | `download_follows_five_redirects_and_gives_up_on_a_loop` |
| ND-118 | A shard redirects to `ftp://`, `file://` or `ws://` | Failed naming the file and "HTTPS", not retryable; that address is never requested | refusal | `download_refuses_a_redirect_to_anything_but_https` |
| ND-119 | Starts with the `.part`s of two of the four files fetched at once as symlinks (to a file outside the models folder, and to a name there that doesn't exist); all four are asked for before any answer | Complete; the outside file is untouched and nothing is created beside it; the links are gone and every file is final | refusal, engine | `download_does_not_write_through_part_symlinks_of_files_fetched_together` |
| ND-120 | Free space falls to 1.0 GB while four files are in flight, before any byte arrives | Failed with "Not enough disk space" and "1.0 GB", not retryable; none of the four is finished or has a byte written, and no other file is asked for | failure, engine | `download_stops_every_file_in_flight_when_free_space_falls_under_the_margin` |
| ND-121 | Validates a manifest whose `baseUrl` carries a user name, a password, or both | Refused; the message names the host and leaves out the password | refusal | `download_manifest_refuses_credentials_in_a_base_url_without_repeating_them` |
| ND-122 | A shard served from a part's `baseUrl` redirects to `http://user:password@…?sig=…`, to `ftp://user:password@…`, or to `file://` | Failed naming the file and "HTTPS", not retryable; neither the message nor the record has the user, password or token; the default address and the redirect's are never asked | refusal, failure | `download_from_a_base_url_refuses_a_redirect_away_from_https_and_hides_its_password` |
| ND-123 | Downloads with a free-space probe that records where it is asked | Asked at the weights folder and the draft folder, and nowhere else | rule | `download_asks_for_free_space_where_each_part_is_written` |

## The control against DESIGN.md

"What every control and surface owes the user", one rule at a time:

1. **It works.** Every button the card shows in a state sends its request or
   opens its page: Download (ND-45), Pause (ND-46), Resume and Cancel
   (ND-47), Retry (ND-49), by keyboard too (ND-55); Cancel does something
   from *paused* as well (ND-39). Flint's and Inkling's button still opens
   their page (ND-46). No setting is saved by the card; the engine saves the
   downloaded folder and the server reads it (ND-38).
2. **It says what is true.** The words follow the state underneath: the note
   states the size and folder before the click (ND-44, ND-45); the line
   follows the engine's bytes (ND-43, ND-52); the setup hint leaves while a
   download runs (ND-46); a cancelled download says what is kept (ND-47).
3. **One action, one control.** `expectControl` in the UI tests requires each
   label once on the card, and each state lists the controls that must be
   absent (ND-45 to ND-51). Start, resume and retry are one request under the
   name that fits the state.
4. **Errors help.** Each failure names the file and the reason (ND-6, ND-13,
   ND-14, ND-21, ND-22, ND-24, ND-49); disk space says how much to free and
   offers no Retry (ND-5, ND-25, ND-50); a refused request is shown, not
   swallowed (ND-54).
5. **State stays put.** Across Settings pages and reopening Settings (ND-53),
   and across an engine restart (ND-29 to ND-33).
6. **Text behaves natively.** No new text surface: the card's lines are the
   same text nodes as its existing ones. Not tested here.
7. **Markdown and math render.** Not applicable: the card renders none.
8. **Status is honest.** A failed download never reads as downloading or
   done (ND-49); complete is shown only when the engine reports it and the
   weights validate (ND-19, ND-38, ND-51); percent reads 100 only at the last
   byte (ND-42); a file appears under its final name only after its hash
   matched (ND-11, ND-13).
9. **A window and fullscreen are one design.** The scene captures both and
   expects the same text in each (ND-56).
10. **Evidence is synthetic and reproducible.** Every status payload, file
    and reply is made up in the test or the scene; the scene is the picture's
    source.

## Not covered, and why

- **The shipped manifest's remaining SHA-256 values and small-file sizes
  against the server.** They need the network, which tests must not use.
  ND-10 requires every file to carry a 64-hex SHA-256 and pins the sizes and
  the one hash the request gave. The rest of `manifests/qwen4.json` was
  filled in from the pinned revisions: sizes and LFS hashes from the
  repository's file list, and the small files' hashes from the files
  themselves.
- **TLS, a proxy, and Hugging Face's own redirects.** The real transport is
  tested against a plain-HTTP loopback listener (ND-58 to ND-65) and the
  downloader's redirect rules against the in-memory transport (ND-22,
  ND-23). A relative `Location`, which Hugging Face sends for small files,
  is resolved against the address that sent it; no test covers that case.
  The first real download is the check of the two together.
- **A contrasting theme** for the pictures: the scenes are Codegraff Light
  and Dark, each in a window and fullscreen.
- **A remote device** (`targetDeviceId`): the requests carry it, as the other
  native requests do; no test drives a second engine.
- **Two models downloading at once.** Only one manifest ships, so nothing
  can start a second download. The free-space check counts one model's
  remaining bytes; a second manifest needs that revisited.
- **A relative `Location`, a body longer than its `Content-Length`, and a
  redirect that carries credentials over HTTPS** on the real transport: the
  breaker tried them only on the in-memory transport (ND-117, ND-118,
  ND-74, ND-78, ND-98).

## The breaker's pass

### Mutation

One change at a time to `model_download.rs`, `flint.rs`, `rpc.rs`,
`native_flint.zig`, `view_settings_agents.zig` and
`view_settings_agents_cards.zig`, each restored before the next: 82 tried,
51 killed by the tests before the breaker's (ND-1 to ND-70), 31 surviving. Thirty survivors now fail
a test; one is equivalent.

| Survivor | Now fails |
|---|---|
| `stays_inside` without its backslash check; a folder checked only for being one path part (so `..` passed) | ND-116 |
| `status_of` reading the disk for a manifest that fails validation | ND-109 |
| The fetched bytes renamed to the final name before their hash is compared | ND-108 |
| A whole `.part` renamed before it is verified; the stop check dropped from hashing a file on disk | ND-85 |
| One redirect more than `MAX_REDIRECTS` followed | ND-117 |
| Only `http` redirects refused, not every scheme but `https` | ND-118 |
| 307 and 308 not followed | ND-74 |
| The HTTP 416 branch dropped | ND-75 |
| A whole-`.part` plan for an empty file with an empty `.part` | ND-84 |
| A second start replacing the run that is fetching | ND-110 |
| Pause overriding a cancel; the stop asked for not shown at once | ND-81, ND-89, ND-110 |
| Cancel doing nothing after a failure | ND-82 |
| Start leaving the last run's record until the run ends | ND-83 |
| Complete once the bytes add up, final names or not | ND-76 |
| A finished file of any size counted as whole | ND-77 |
| A chunk written past the manifest's size | ND-78 |
| A wrong file left under its final name while its bytes are fetched | ND-79 |
| The oversized-`.part` branch dropped | ND-80 |
| The redirect's query left in the failure message | ND-111 |
| The weights folder saved on every report but a failure | ND-86 |
| `PauseNativeModelDownload` dispatched to cancel | ND-112 |
| The card polling while downloading only, not while verifying | ND-103 |
| The download's lines (and the hidden setup hint) kept once complete | ND-113 |
| An unknown model's entry read as Flint's; a negative byte count cast | ND-107 |
| The one-request-at-a-time guard dropped from the card's download requests | ND-102 |
| Cancel's note never saying what stays on disk | ND-115 |

Equivalent: `downloadPercent` returning 100 for `done > total` in place of
`done >= total`. The two differ only at `done == total`, where the division
that follows gives `done * 100 / total = 100` as well (`total == 0` has
already returned 0), so no pair of numbers tells them apart.

### Defects found, each with a test that fails as committed

ND-94 to ND-101, ND-105, ND-106 and ND-114. In the order a person would
feel them:

- **The 2 GB margin is checked once, at the start** (ND-100). A download
  takes hours; if the disk fills meanwhile it goes on to the last byte.
- **A `.part` or a weights folder that is a symlink is followed** (ND-94,
  ND-95): bytes are appended to, or created at, whatever it points to, and
  free space is measured on the models folder's volume, not the one written.
- **Finished files the engine doesn't accept leave no way on** (ND-114):
  the state is *complete* by size, so the card offers no download, and only
  a start hashes the files.
- **The pill reads "Weights needed" while they download** (ND-101), against
  "It says what is true": its check names download progress.
- **A click with the engine disconnected does nothing and says nothing**
  (ND-106), against "Errors help". The server switch on this card does the
  same; this file's sign-in code says "Engine not connected".
- **A start over a cancel that is still stopping** leaves the cancelled
  run's record on disk while the new run fetches (ND-99), so an engine killed
  then comes back *not downloaded*, not *paused* (decision 2).
- **The Download note is empty for a folder path past about 280 bytes**
  (ND-105): it is built in a 512-byte buffer and dropped when it doesn't fit.
- **A redirect's password is shown and saved** (ND-98).
- **`validate_manifest` accepts manifests that cannot download cleanly**
  (ND-96, ND-97). The shipped manifest has none of these; they guard the
  next one.

### The fix pass

On the parallel downloader (four files at a time, a part's `baseUrl`):

- **Free space** is asked where each part is written (ND-123), before the
  run, before every request, at a response's first chunk and then every
  32 MiB a file writes (ND-100). A file that fails stops the files in flight
  beside it at their next chunk and keeps any other from starting (ND-120).
- **Links**: a `.part` that is a link is removed and the file fetched into
  one of the download's own, opened without following a link (ND-94,
  ND-119); every folder from the models folder down to a file must be a
  real folder before anything is written, moved or removed there, and a
  link fails the download naming it (ND-95). The models folder itself may
  be a link. The restart record's temporary file is opened the same way.
- **Weights that aren't accepted** offer **Verify weights**, which starts
  the download again: it hashes each file and fetches a wrong one (ND-114).
- **The pill** reads "Downloading weights" or "Verifying weights" while
  they are (ND-101).
- **Offline**, a download button says "Couldn't start the download: Engine
  not connected" and sends nothing (ND-106).
- **A run another start replaced** writes no record, and a run removes any
  record left before it once it has its turn at the files (ND-99).
- **The Download note** is built in a buffer sized for the folder's path,
  and falls back to the folder's last part, so it is never empty (ND-105).
- **Addresses** in messages and the record lose their user, password,
  query and fragment (ND-98, ND-122); a `baseUrl` with credentials is
  refused without repeating them (ND-121).
- **`validate_manifest`** refuses two destinations that are one on a
  case-insensitive volume (a path twice, case only, a `.part`, a file where
  a folder goes, two parts, the restart record) and names with a NUL or an
  empty, `.` or `..` part (ND-96, ND-97).

### Decided not to be defects

- **"Choose weights folder…" stays enabled during a download.** It works,
  its label is true, and it is the way to point at weights that are already
  somewhere else (ND-51 keeps it once complete). One consequence to know: a
  finished download saves its own folder as Qwen4's (decision 10, ND-86),
  replacing a folder chosen and started from while it ran.
- **A 206 from the wrong offset** costs the whole `.part`: it is caught by
  the hash at the end, never by its `Content-Range`, which the transport
  doesn't report (ND-87).
- **A restart record whose files are gone** shows as the record says:
  "Paused at 0 bytes" or the old failure, with Resume or Retry (ND-90).

## Commands

Rust from the repository root, nano from `apps/nano`, one build per call:

```bash
scripts/heavy-build.sh cargo test -p harness-engine --lib download          # ND-1 to ND-39, ND-58 to ND-69, ND-71 to ND-100, ND-108 to ND-111, ND-116 to ND-123
scripts/heavy-build.sh cargo test -p harness-engine --test desktop_requests # ND-57, ND-112
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="native download"
zig-out/bin/test 2>&1 | cat                                                 # ND-40 to ND-55, ND-101 to ND-107, ND-113 to ND-115
../../scripts/heavy-build.sh zig build snap -- scenes/native-model-download.json /tmp/native-model-download-snap  # ND-56
../../scripts/heavy-build.sh zig build snap -- scenes/native-model-download-dark.json /tmp/native-model-download-snap  # ND-70
../../scripts/heavy-build.sh zig build vectors   # after changing a request builder
```

As committed by the breaker, eleven tests fail, one per defect above: seven
in `model_download_tests.rs` (ND-94 to ND-100) and four in
`tests_ui_native_download.zig` (ND-101, ND-105, ND-106, ND-114). Every other
test passes. With the fix pass every test passes; ND-119 to ND-123 fail
against the downloader before it.

As committed by the test author, every test above fails against the stubs:
39 of 39 in `model_download_tests.rs`, the requests runner on three unknown
methods, 16 of 16 nano tests, and the scene at its first download `expect`.

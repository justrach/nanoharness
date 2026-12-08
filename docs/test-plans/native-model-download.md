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
| ND-10 | Reads the manifests this build ships | Only `qwen4`; weights from `https://codegraff.com/qwen4/files/weights/` (`mlx-community/Qwen4-35B-A3B-4bit` at `8f55c017…`) into `qwen4-35b-a3b-mlx-4bit` with the seven shard sizes, config, tokenizer, README, `LICENSE` and `NOTICE`; draft from `https://codegraff.com/qwen4/files/draft/` (`RadixArk/Qwen4-35B-A3B-Dflash2` at `cb9d9b21…`) into `qwen4-35b-a3b-dflash2` with `model.safetensors` at 790326352 bytes and its known SHA-256, `config.json`, `README.md`, `LICENSE` and `NOTICE`; every file has a size and a 64-hex SHA-256; the total is about 33 GB | rule | `download_shipped_manifest_pins_qwen4_weights_and_draft` |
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
- **Two models downloading at once**, a symlinked destination, a 206 with the
  wrong offset, a redirect loop, a full disk part way through: left for the
  breaker's attack pass.

## Commands

Rust from the repository root, nano from `apps/nano`, one build per call:

```bash
scripts/heavy-build.sh cargo test -p harness-engine --lib download          # ND-1 to ND-39, ND-58 to ND-69
scripts/heavy-build.sh cargo test -p harness-engine --test desktop_requests # ND-57
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="native download"
zig-out/bin/test 2>&1 | cat                                                 # ND-40 to ND-55
../../scripts/heavy-build.sh zig build snap -- scenes/native-model-download.json /tmp/native-model-download-snap  # ND-56
../../scripts/heavy-build.sh zig build snap -- scenes/native-model-download-dark.json /tmp/native-model-download-snap  # ND-70
../../scripts/heavy-build.sh zig build vectors   # after changing a request builder
```

As committed by the test author, every test above fails against the stubs:
39 of 39 in `model_download_tests.rs`, the requests runner on three unknown
methods, 16 of 16 nano tests, and the scene at its first download `expect`.

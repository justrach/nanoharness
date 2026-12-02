# On-device dictation: test plan

Dictation recognized on an Apple Silicon Mac by a downloaded speech model
(nanoattention's Parakeet), beside the existing dictation path. Every test
name starts with `on-device dictation:`, so
`zig build test-build -Dtest-filter="on-device dictation"` runs them all.
Synthetic bytes with their own pin, a loopback server, a canned model
(`Echo`), a fake capture and a fake microphone permission: no real weights,
no microphone, no network.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| OD-1 | Presses the mic on every combination of Apple Silicon, switch, model and existing path | Local only with the switch on and the model installed; switch on without the model is setup, never the existing path; elsewhere the existing path or nothing | rule | `route sends a press on this Mac only with the switch on and the model here` |
| OD-2 | Stops a take under 200 ms, a silent one, one at the threshold | Too short / silent / speech as the rules say | rule | `a take under 200 ms or silent goes nowhere` |
| OD-3 | Keeps talking | The take is full at exactly two minutes | rule | `a take stops at two minutes` |
| OD-4 | Leaves the model unused | It unloads at last use + 300 s, not 1 ms before | rule | `the model unloads five minutes after its last use` |
| OD-5 | Queues a take, a load, an unload, a load that fails | Answers by number, warmed load, failure named, unload on the engine's thread | rule (thread) | `the engine loads, warms, answers by number, and unloads on its thread` |
| OD-5b | Queues a load before the engine's thread runs | Reads loading until the thread has done it (replaces the author's racy check right after `load`) | rule (thread) | `a queued load reads loading until the engine's thread has done it` |
| OD-6 | Loads a folder with no model through the real backend | Refused with the engine's error | failure | `the real backend refuses a folder with no model` |
| OD-7 | — | The catalog pins one file by revision, SHA-256, exact byte size, and the converted copy's hashes | rule | `the catalog pins one model by revision, hash and exact size` |
| OD-8 | — | Sizes show as rounded decimal MB | rule | `decimal megabytes round to the nearest` |
| OD-9 | Writes and reads the `verified` marker | It vouches only for the pinned hash, this engine and the files' current sizes | rule | `a marker round-trips and vouches only for the pin, the engine and the sizes` |
| OD-10 | — | Model at `{data}/models/dictation/<id>`, part and staging beside it | rule | `models live in the data folder's models/dictation, the download and staging beside` |
| OD-11 | Changes, removes or never verifies the files | Not installed | state | `a folder is installed only with both files and a marker that matches them` |
| OD-12 | Crashes after converting, before the rename | The staging folder never counts | state | `a staging folder is never the installed model` |
| OD-13 | Has a part of 0, some, all, too much | Fresh, resume, verify, discard | rule | `a part on disk is resumed, checked, or discarded by its size` |
| OD-14 | Watches the download | Progress = part / pinned size, clamped | rule | `progress is the part's size over the pinned size` |
| OD-15 | Starts with a part on disk | Space needed = rest of the download + converted copy | rule | `the space needed is the rest of the download and the converted copy` |
| OD-16 | Reads the card | "Downloading speech model… 366 of 731 MB", "Download paused at …", "needs X MB and Y MB is free" | rule | `the card's words for a download say where it is` |
| OD-17 | Starts or resumes | curl: HTTPS only (redirects too), connect and stall timeouts, `--continue-at` the part's size | refusal | `curl fetches over HTTPS only, with timeouts, resuming at the part's size` |
| OD-18 | curl ends in each way | Verify, pause (part kept), 404/410 not found, ignored range restarts once | rule | `after curl, a pause keeps the part and an ignored range starts over once` |
| OD-19 | Turns it on | Fetched, checked, converted, marker, renamed, download deleted | end to end (loopback) | `a download is fetched, checked, converted and installed whole` |
| OD-20 | Loses the connection mid-stream, then resumes | The part is kept; the second request asks `bytes=100000-` | failure | `a download cut off mid-stream is kept and resumed from its size` |
| OD-21 | Resumes against a server that ignores ranges | Starts over from zero once, then installs | failure | `a server that ignores the range is fetched again from zero, once` |
| OD-22 | Receives wrong bytes | Fails its check, the part is deleted, nothing converted or installed | failure | `wrong bytes fail the check and are deleted, nothing installed` |
| OD-23 | The file is gone (404) | Not found, nothing installed | failure | `a model gone from its address says so and installs nothing` |
| OD-24 | Starts under DO_NOT_TRACK / HARNESS_OFFLINE | Refused with the variable named, no request made, no part | refusal | `the killswitch refuses the download before anything is asked` |
| OD-25 | Starts with too little disk | Refused with need and free, no request | refusal | `too little free space refuses with what is needed and what is free` |
| OD-26 | Cancels mid-download; starts twice | curl killed, part kept, paused; a second start is busy | state | `cancel stops curl and keeps what came` |
| OD-27 | Removes | Part, staging and model folder deleted | state | `remove deletes the download, the staging folder and the model` |
| OD-28 | Restarts after a crash with a stale staging folder and an oversized part | Both replaced; fetched from zero | state | `a stale staging folder and an oversized part don't survive an install` |
| OD-29 | The conversion fails | Failed install with the error; checked download kept; nothing installed | failure | `a failed conversion keeps the checked download and installs nothing` |
| OD-30 | Chooses a folder: empty, a changed copy, the pinned file | Missing at once; wrong copy (user's file untouched); installed (file untouched, no part) | failure / state | `Choose folder installs the published file through the same check and leaves it` |
| OD-31 | Chooses a folder with a converted copy | Its files' pins match; copied, not converted again | state | `Choose folder takes a converted copy whose files match their pins` |
| OD-32 | — | A file's SHA-256 is read in full; unreadable is null | rule | `a file's SHA-256 is read in full` |
| OD-33 | Starts before the models folder exists | Free space read from the nearest existing parent | rule | `free space is read for a folder that doesn't exist yet` |
| OD-34 | Reads the killswitch message | Names the variable, HARNESS_OFFLINE first; null by default | refusal | `model downloads off message names the variable and is null by default` (privacy.zig) |
| OD-35 | — | The download's `start` consults the killswitch (a curl spawn isn't found by any HTTP-client scan) | refusal | `privacy killswitch: every background network entry point consults it` (gated entry) |
| OD-36 | Presses, speaks, presses (existing path also found) | Local session, not the existing one; "Loading speech model…" then "Listening — click the mic to stop", "Transcribing…"; words inserted at the caret, spaced; model loaded once for two takes | UI state | `with the switch on and the model here, a press dictates on this Mac, not the existing path` |
| OD-37 | Takes under 200 ms | Nothing inserted, model not asked, "Didn't catch anything." which clears after 3 s | failure | `a take under 200 ms inserts nothing and says so` |
| OD-38 | Takes silence; the model hears nothing | Nothing inserted, same caption | failure | `a silent take, or one the model hears nothing in, inserts nothing` |
| OD-39 | Presses with the switch on and no model | Settings › Agents opens with the notice; no session, no existing path | refusal | `the switch on without the model opens Settings › Agents, never the existing path` |
| OD-40 | The model won't load | The error, how to fix it; mic closed; nothing sent elsewhere; nothing typed | failure / refusal | `a model that won't load says so and nothing falls back to the existing path` |
| OD-41 | Microphone refused, never asked then refused, then allowed | Existing text + "Open System Settings" link; asked once; a yes starts the take; another notice drops the link | failure | `a refused microphone says how to allow it, with a link to System Settings` |
| OD-42 | Leaves it idle five minutes, presses again | Unloaded at 300 s, not 299.5; loads again | state | `the model unloads after five minutes idle and loads again on the next press` |
| OD-43 | Talks for two minutes | The take stops and is transcribed by itself | state | `a take stops by itself at two minutes` |
| OD-44 | Clicks while transcribing | Cancelled; the late words are dropped | state | `clicking the mic while transcribing cancels; the words don't arrive later` |
| OD-45 | — | The mic shows when a press goes somewhere (local, setup, or the existing path) | UI state | `the mic shows wherever a press goes somewhere` |
| OD-46 | Turns it on under the killswitch | Refused with the message; switch stays off | refusal | `turning the switch on under the killswitch refuses and leaves it off` |
| OD-47 | Turns it on, restarts, removes the model | Downloads and installs; survives a restart; Remove deletes and turns off | state (loopback) | `switching on downloads and installs; Remove model deletes it and turns it off; it survives a restart` |
| OD-48 | Opens Settings › Agents, off | Title, body, "Turning this on downloads a 731 MB speech model.", licence line, Choose folder… | UI tree | `the card, off, says what turning it on downloads` |
| OD-49 | Downloads | "Downloading" pill, progress text, Cancel; no Choose folder… | UI tree | `the card while downloading shows how far, and Cancel` |
| OD-50 | Waits for the check and conversion | Still "Downloading"; no Ready, no Cancel | UI tree | `the card while the download is checked or prepared still reads Downloading` |
| OD-51 | Pauses | "Paused", where it stopped, Resume and Remove | UI tree | `the card, paused, offers Resume and Remove` |
| OD-52 | Is ready | "Ready", when it loads and unloads, Remove model | UI tree | `the card, ready, says when the model loads and offers Remove model` |
| OD-53 | Turned off with the model kept | Says so, Remove model, no download note | UI tree | `the card, off with the model here, offers Remove model and no download` |
| OD-54 | Hits each failure | Each names what failed and offers only the remedy that applies | failure | `each failure on the card names what failed and offers only what helps` |
| OD-55 | Clicks Remove model | Folder deleted, switch off, the off note back | UI tree | `Remove model on the card deletes the model and turns the switch off` |
| OD-56 | — | Captions for loading, listening, transcribing, nothing heard | rule | `the composer's captions say what the mic is doing` |
| OD-57 | Dictates in the composer | The caption is drawn and changes with the state | UI tree | `the composer draws the caption over the field and the mic as listening` |
| OD-58 | — | Switch, pill and remedies follow the state; Ready only for a verified model | rule | `the card's switch, pill and remedies follow the state (rules)` |
| OD-59 | Opens Settings › Agents mid-download, cancels | Downloading, then paused with Resume | end to end (snap) | `scenes/on-device-dictation.json` |
| OD-60 | Dictates in an open chat | The listening caption over the composer, not the existing path's | end to end (snap) | `scenes/on-device-dictation-composer.json` |
| OD-61 | Queues two takes behind a load | Taken back in the order queued | rule (thread) | `finished takes come back in the order they were queued` |
| OD-62 | A load fails, then one works | The failure text is cleared | rule (thread) | `a load that works clears the last load's failure` |
| OD-63 | Waits for the engine while a job is running and the queue is empty | Returns only once the job is done | rule (thread) | `waiting for the engine waits for the job in hand, not just the queue` |
| OD-64 | Reads a marker with an unknown key; one with extra spaces, tabs, CRLF, blank lines | Not a marker; the loose one still vouches | rule | `a marker with a line it doesn't know isn't a marker; spacing and line ends don't matter` |
| OD-65 | Leaves a folder where the weights go, marker sized to it | Not installed | state | `weights that are a folder never count as installed` |
| OD-66 | Cancels as the server answers 404/410 or ignores the range | Paused, never "not found" or a restart | rule | `a cancel reads as paused whatever the server said` |
| OD-67 | Resumes with exactly the space the rest needs (less than a fresh download) | Starts and installs | refusal | `free space exactly enough for the rest of a part starts the download` |
| OD-68 | Gets a whole reply shorter than the pin | Paused, the bytes kept, no check | failure | `a reply that ends short of the pinned size pauses and keeps what came` |
| OD-69 | Installs over a model folder an older engine left | Replaced; installed | state | `an install replaces a model folder an older engine left` |
| OD-70 | Cancels a stalled download | curl stopped at once (under 10 s), not at its 30 s stall timeout | performance | `cancel stops curl at once, not at its stall timeout` |
| OD-71 | Chooses a folder with too little free space | Refused with need and free; nothing read or installed | refusal | `Choose folder with too little free space refuses before anything is read` |
| OD-72 | Cancels, then resumes | Installs | state | `a cancelled download resumes and installs` |
| OD-73 | Server ignores the range twice, the part can't be deleted | Paused after two requests, no third | failure | `a range ignored twice pauses, even where the part can't be deleted` |
| OD-74 | The marker can't be written into the converted copy | Failed install; no model folder appears | failure | `a converted copy that can't be marked verified never takes the model's place` |
| OD-75 | Cancels a take whose words are waiting, takes another | Only the new take's words go in | state | `words from a cancelled take never land in the next one` |
| OD-76 | Turns the switch off mid-take | Microphone closed, nothing typed | state | `turning the switch off mid-take closes the microphone and types nothing` |
| OD-77 | Turns the switch on with the model here | Only on; no download, no card failure | state | `turning the switch on with the model here only turns it on` |
| OD-78 | Restarts with an empty part on disk | Not "paused" | state | `an empty download left by an earlier session doesn't read as paused` |
| OD-79 | Presses while the idle unload is queued | The model loads again; the take is heard | state | `a press while the idle unload is on its way loads the model again and hears the take` |
| OD-80 | Takes nothing at 50 s | Caption still at 52.9 s, gone at 53 s | rule | `"Didn't catch anything." stays the full three seconds` |
| OD-81 | Turns the switch off while a chosen copy installs | Installed; the switch stays off | state | `turning the switch off while a chosen copy installs keeps it off` |
| OD-82 | — | Paused and off: no pill, Resume and Remove; not found with a part: Remove; installing over a model: Downloading, not Ready | rule | `the card's rules for a paused download with the switch off, a gone file with a part, and a copy installing over a model` |

### Breaker: defects

Each test failed when the breaker committed it and passes after the
implementer's fix ("Now:" says what it did before): a part path that isn't a
file is cleared before a fetch and on Remove; a load queued behind an unload
clears the unload flag; the microphone's late "yes" starts a take only if a
press would still dictate on this Mac; the switch turned on while a download
or import runs just waits for it; an installed model's leftover download is
deleted at the next look.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| OD-83 | Starts a download where a folder sits at the part's path | The folder is cleared and the model fetched fresh and installed. Now: curl can't write, paused for good | failure | `a part that is a folder is cleared and the download starts fresh` |
| OD-84 | Removes, with a folder at the part's path | It is deleted. Now: `deleteFile` fails silently and it stays | state | `Remove deletes a part that is a folder` |
| OD-85 | Presses while the idle unload is queued, then leaves it idle five minutes | It unloads again. Now: `unloading` stays true, so it never unloads and every press reloads | state | `a press while the idle unload is on its way still lets the model unload after five idle minutes` |
| OD-86 | Turns the switch off while the system's microphone question is up, then answers yes | No take starts. Now: `micAnswered` starts one without looking at the route | refusal | `a microphone yes that comes after the switch went off starts no take` |
| OD-87 | Turns the switch off and on while a chosen copy installs | On once installed, no card failure. Now: "already being downloaded" and the switch ends off | state | `turning the switch off and on again while a chosen copy installs leaves it on` |
| OD-88 | Restarts after a crash between the rename and deleting the download | The whole `.gguf.part` beside the installed model is deleted. Now: kept until Remove (731 MB) | state | `a whole download left beside an installed model is deleted at the next look` |

### Mutation pass

48 mutants, one at a time, against the tests above (`git checkout` after each).
Tried 48; killed by the earlier tests 21; surviving 27, of which 25 are now
killed by the breaker's tests (OD-61 to OD-82) and 2 are equivalent.

| # | File | Mutant | Result |
|---|---|---|---|
| 1 | dictation_local | `route` ignores Apple Silicon | killed (OD-1) |
| 2 | dictation_local | `verdict` `<` → `<=` min take | killed (OD-2) |
| 3 | dictation_local | `verdict` `>` → `>=` silence peak | killed (OD-2) |
| 4 | dictation_local | `unloadDue` `>=` → `>` | killed (OD-4, OD-42) |
| 5 | dictation_local | `takeFull` `>=` → `>` | killed (OD-3, OD-43) |
| 6 | dictation_local | `load` doesn't mark `loading` | killed (queued-load test) |
| 7 | dictation_local | a working load keeps the failure text | survived → OD-62 |
| 8 | dictation_local | `take` returns the newest first (`pop`) | survived → OD-61 |
| 9 | dictation_local | `waitIdle` ignores `busy` | survived → OD-63 |
| 10 | dictation_models | `parseMarker` ignores unknown keys | survived → OD-64 |
| 11 | dictation_models | `markerMatches` drops the engine check | killed (OD-9) |
| 12 | dictation_models | `fileSize` drops the regular-file check | survived → OD-65 |
| 13 | dictation_models | `mb` rounds with 499,999 | killed (OD-8) |
| 14 | dictation_download | `resumeFor` drops the empty-part case | killed (OD-13) |
| 15 | dictation_download | `progress` unclamped | killed (OD-14) |
| 16 | dictation_download | `spaceNeeded` `>` → `>=` | killed (OD-15) |
| 17 | dictation_download | `after` checks 404/410 before the cancel | survived → OD-66 |
| 18 | dictation_download | `after` restarts every time | killed (OD-18) |
| 19 | dictation_download | `fetch` never sets `restarted` | survived → OD-73 |
| 20 | dictation_download | `fetch` checks a short download | survived → OD-68 |
| 21 | dictation_download | a failed check keeps the part | killed (OD-22) |
| 22 | dictation_download | `seal` renames, then writes the marker | survived → OD-74 |
| 23 | dictation_download | `seal` doesn't clear the old folder | survived → OD-69 |
| 24 | dictation_download | `start` skips the killswitch | killed (OD-24, OD-46) |
| 25 | dictation_download | `start` space `<` → `<=` | survived → OD-67 |
| 26 | dictation_download | `start` ignores the part when sizing | survived → OD-67 |
| 27 | dictation_download | `cancel` doesn't signal curl | survived (OD-26 passes after curl's 30 s stall) → OD-70 |
| 28 | dictation_download | `spawn` keeps the last cancel | survived → OD-72 |
| 29 | dictation_download | `importFrom` skips the space check | survived → OD-71 |
| 30 | dictation_download | `importGguf` drops its size comparison | **equivalent** (below) |
| 31 | app_dictation | `routeFor` counts "probed, not found" as found | killed (OD-45) |
| 32 | app_dictation | setup press doesn't pick Settings › Agents | killed (OD-39) |
| 33 | app_dictation | `loadFailed` leaves the microphone open | killed (OD-40) |
| 34 | app_dictation | `loadFailed` doesn't bump `take_id` | **equivalent** (below) |
| 35 | app_dictation | `pump` drops the take-id check | survived → OD-75 |
| 36 | app_dictation | `tick` doesn't finish a full take | killed (OD-43) |
| 37 | app_dictation | `tick` unloads 0.5 s early | killed (OD-42) |
| 38 | app_dictation | `beginTake` ignores a queued unload | survived → OD-79 |
| 39 | app_dictation | switch off leaves the microphone open | survived → OD-76 |
| 40 | app_dictation | switch on downloads even with the model here | survived → OD-77 |
| 41 | app_dictation | install turns the switch on without `enable_on_install` | survived → OD-81 |
| 42 | app_dictation | `refreshLocal` reads an empty part as paused | survived → OD-78 |
| 43 | app_dictation | "Didn't catch anything." lasts 1 s | survived → OD-80 |
| 44 | app_dictation | `removeModel` leaves the switch on | killed (OD-47, OD-55) |
| 45 | view_settings_dictation | "Paused" pill with the switch off | survived → OD-82 |
| 46 | view_settings_dictation | not found offers no Remove for a part | survived → OD-82 |
| 47 | view_settings_dictation | "Ready" while installing over a model | survived → OD-82 |
| 48 | dictation_local | unload doesn't set `empty` | killed (OD-5, OD-42) |

Equivalent mutants:

- **30**, `importGguf` without `st.size != model.bytes`: the SHA-256 check
  that follows compares the whole file with the pin, so a file of any other
  size fails it too (short of a SHA-256 collision). The result is
  `wrong_copy` either way; only the time spent hashing differs.
- **34**, `loadFailed` without `take_id += 1`: `loadFailed` sets the session
  off, and `pump` delivers a result only while the session is
  `transcribing`. The session only becomes `transcribing` again in
  `finishTake`, which increments `take_id` before queuing the take, so every
  result queued before the failure carries a lower id than the current one
  and is dropped either way.

Not tested here, and why: the real microphone and the system's permission
prompt (an automated run must not trigger it on a person's Mac); recognition
accuracy (that needs real speech). The real model's hash, conversion, load
and a synthetic-tone transcription were checked once by hand on an Apple
Silicon Mac; see the pull request.

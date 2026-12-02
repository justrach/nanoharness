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

Not tested here, and why: the real microphone and the system's permission
prompt (an automated run must not trigger it on a person's Mac); recognition
accuracy (that needs real speech). The real model's hash, conversion, load
and a synthetic-tone transcription were checked once by hand on an Apple
Silicon Mac; see the pull request.

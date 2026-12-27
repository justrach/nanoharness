# Composer voice setup

The composer uses the existing NanoAttention speech models on Apple Silicon. Setup is transient. The mic opens it only when a local model is missing. Only the Download button starts a model transfer.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| VG-1 | Selects Parakeet, Cohere Transcribe or Cohere 2B and presses the mic without the weights | Setup names that model, describes local, editable dictation and offers the matching download size. No microphone prompt, recording, transfer or external link opens. | Rule and state | `voice guidance: setup names the local model and explains that the prompt stays editable` |
| VG-2 | Switches from Parakeet to Cohere 2B while setup is visible, then to hosted voice | The old offer clears or updates in full. The next local offer matches the new model and size. Hosted voice leaves no offer. | State | `voice guidance: switching speech models cannot pair an old description with a new download` |
| VG-3 | Tries the mic after the model becomes available but permission is denied | The permission remedy replaces setup. No recording begins. | Failure | `voice guidance: switching speech models cannot pair an old description with a new download` |
| VG-4 | Types a draft, tabs from Attach to the mic and presses Return | Typing stays quiet. The mic tooltip and accessible name describe setup. Return opens the card without sending the draft, installing anything or starting capture. Ready, listening and transcribing states name the action available. | UI tree | `voice guidance: mic explains setup and opens it by keyboard without sending or recording` |
| VG-5 | Clicks the mic, dismisses setup, types more and opens it again in regular and compact windows | The title, benefit, one sized download and upper-right close fit above the draft. Dismissal restores focus and retains the editable text. | UI tree | `voice guidance: compact and regular cards keep the action and close clear of the draft` |
| VG-6 | Clicks Download with model transfers disabled | The refusal gives its reason in place of the setup title and action. The draft remains, and no transfer begins. | Failure | `voice guidance: a refused download replaces the offer with the reason` |
| VG-7 | Enters a draft, clicks the mic and switches between windowed, fullscreen and compact layouts in Light and Dark | With no saved choice, setup offers Cohere Transcribe 2.0 Nano and one 472 MB download. The draft stays visible. | End to end | `scenes/transcription-composer-download.json` |
| VG-8 | Uses assistive presses on the mic and Download for each local provider with transfers disabled | The refusal leaves the selected provider, model ID and draft unchanged. | UI tree and state | `voice guidance: assistive Download keeps the selected model even on refusal` |
| VG-9 | Tries the mic during a global translation, then during download, verification and installation | Global work disables the mic. During each preparation stage its accessible label and tooltip match the caption, and pressing it starts neither setup nor capture. | UI tree | `voice guidance: mic announces preparation and cannot interrupt global dictation` |
| VG-10 | Activates setup twice and dismisses it with assistive presses in a compact, offline window | Focus returns to the field, with empty, right-to-left and long multilingual drafts intact. | UI tree | `voice guidance: repeated assistive setup and dismissal preserve empty and multilingual drafts offline` |
| VG-11 | Opens the microphone on a fresh Apple Silicon Mac | The copy names Nano, explains editing before sending and leaves the file size in the button. No download starts. | UI state | `voice guidance: a fresh Mac offers Nano and keeps the model size out of the explanation` |
| VG-12 | Chooses an empty speech model folder in Settings | Both Cohere models ask for model.safetensors and config.json. The optional English model still names its own file. | Failure | `voice guidance: each Cohere model points to its own import files` |
| VG-13 | Selects a Cohere model in Settings | Nano and 2B come first and select their respective 472 MB and 2.4 GB downloads. | UI tree | `voice guidance: settings puts both Cohere models first and binds each to its own download` |

Run from `apps/nano` on an Apple Silicon Mac. The scene uses synthetic state and never accepts the download.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter='voice guidance'
../../scripts/heavy-build.sh zig build test -Dtest-filter='the paperclip and microphone'
../../scripts/heavy-build.sh zig build snap -- scenes/transcription-composer-download.json /tmp/voice-guidance-light
sed 's/"dark": false/"dark": true/' scenes/transcription-composer-download.json > /tmp/voice-guidance-scene-dark.json
../../scripts/heavy-build.sh zig build snap -- /tmp/voice-guidance-scene-dark.json /tmp/voice-guidance-dark
```

## Mutation and attack results

Each change ran separately against `3638887b` with the `voice guidance` filter. The original tests caught four of six mutations. VG-8 and VG-9 caught both survivors on rerun, for **6 tried, 6 killed, 0 surviving**.

| Mutation | First pass | Regression check |
|---|---|---|
| Shorten the title to “Voice” | Killed | VG-4, VG-5, VG-6 missed the expected title. |
| Omit clearing the notice on dismissal | Killed | VG-5 still found the card after closing it. |
| Invert the provider-change check | Killed | VG-2 found Parakeet copy after selecting Cohere 2B. |
| Always expose “Dictate” as the accessible mic name | Killed | VG-4 could no longer locate the mic by its setup tooltip. |
| Send every composer download to Cohere Transcribe | Survived | The refusal looked identical. VG-8 caught the provider changing from Parakeet to Cohere. |
| Label the mic “Dictate” during model preparation | Survived | VG-9 could no longer locate the mic by its progress caption. |

VG-10 also exercised repeated setup and assistive dismissal offline at 600 × 560 with synthetic drafts. These tests use an offscreen UI, simulated transfer phases and a local download refusal. They never open the system microphone or fetch weights.

After restoring the implementation, all eight voice guidance tests passed in 20 consecutive runs of the filtered binary.

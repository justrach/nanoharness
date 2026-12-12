# iOS keyboard context: test plan

All tests are in `HarnessTests/KeyboardDictationTests.swift`. Context strings, tap times, and PCM bytes are synthetic; no host app input or microphone is needed.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| KC-1 | Enters a field with `.none`, even at an empty field or after a sentence | Shift stays off unless set manually | Model | `testHostAutocapitalizationUsesFieldTrait` |
| KC-2 | Enters a `.words` field at the start, after a space, or in a word | Shift is on at a word start, not mid-word or after punctuation alone | Model | `testHostAutocapitalizationUsesFieldTrait` |
| KC-3 | Enters an `.allCharacters` field and types a letter | The next key is uppercase too; the host trait is not manual Caps Lock | Model | `testHostAutocapitalizationUsesFieldTrait` |
| KC-4 | Types sentence punctuation with or without trailing whitespace in a `.sentences` field or one with no trait | Shift starts a new sentence only after whitespace, including after closing quotes or brackets | Model | `testSentenceAutocapitalizationUsesContextBoundaries` |
| KC-5 | Starts an empty field or a new line and optionally indents | Shift is on, but an ordinary inter-word space does not capitalize | Model | `testSentenceAutocapitalizationUsesContextBoundaries` |
| KC-6 | Has text but the proxy gives nil or empty pre-cursor context | No speculative auto-capitalization | Model | `testSentenceAutocapitalizationUsesContextBoundaries` |
| KC-7 | Taps Shift or locks Caps Lock and the host refreshes context | Manual Shift lasts for one character; Caps Lock remains on until unlocked | Model state | `testManualShiftAndCapsLockSurviveContextRefresh` |
| KC-8 | Double-spaces after a smart closing quote, apostrophe, or bracket, with or without sentence punctuation inside | An unpunctuated ending gets `. `; an already punctuated ending gets only a space | Model | `testDoubleSpaceHandlesClosingPunctuation` |
| KC-9 | Receives PCM while armed or recording locally, then drains a final chunk while transcribing | Only armed and recording PCM feeds the live preview; the WAV data header and payload include the drained chunk | Shared capture phase / file | `testLocalCaptureWritesTailPCMUntilWriterCloses` |
| KC-10 | A late PCM chunk arrives after finalize or cancellation | Finalized bytes do not change; cancellation deletes the file and late PCM cannot recreate it | Writer lifecycle | `testLocalCaptureWritesTailPCMUntilWriterCloses` |
| KC-11 | The host proxy reports an autocapitalization trait and whether the document has text, but withholds context | The adapter forwards both values and the model sets Shift accordingly | Proxy adapter / model | `testDocumentProxyForwardsAutocapitalizationAndHasText` |
| KC-12 | Receives local PCM while idle, starting, recording via the warm host, or translating | No WAV write or live preview | Shared capture phase / file | `testLocalCaptureWritesTailPCMUntilWriterCloses` |
| KC-13 | Taps Shift, enters a letter, and taps Shift again within the double-tap interval | The letter breaks the double-tap sequence; the next Shift tap sets one-shot Shift, not Caps Lock | Model state | `testTypingBetweenRapidShiftTapsDoesNotEnableCapsLock` |

The breaker's initial pass had two survivors: returning `nil` from `DocumentProxyTextTarget.autocapitalizationType` (model tests bypassed the proxy) and rejecting `.transcribing` PCM before the shared append helper (the WAV test bypassed phase admission). On rerun, KC-11 caught the missing trait, KC-9 caught the dropped tail (4 bytes instead of 6), and KC-13 caught the unintended Caps Lock when the tap timestamp was retained across a letter. The three mutations caused exactly those three tests to fail.

The keyboard extension is not importable by `HarnessTests`; live host-trait wiring and extension callback ordering still need an on-device check.

# Conversation under the iPhone keyboard

| ID | User action | Expected result | Layer | Test |
|---|---|---|---|---|
| GC-1 | Read earlier messages with 400 pt reserved for the composer and keyboard | Rows continue behind both to the bottom edge. The header still has its underlay. The logical reading area ends above the composer, and the newest reply fits there when following the tail. | UIKit layout | `testHistoryRendersUnderKeyboardWithoutExpandingTouchOrVoiceOverArea` |
| GC-2 | Tap or explore the area below the reading viewport with VoiceOver | Fully obscured rows receive neither touches nor accessibility focus. Visible rows remain accessible. | UIKit hit testing and accessibility | `testHistoryRendersUnderKeyboardWithoutExpandingTouchOrVoiceOverArea` |
| GC-3 | Open the synthetic transcript in Codegraff Light, scroll back and type a multiline draft | The editor sits above the controls. Send stays enabled with a 44 pt tap target clear of the native keyboard. Jump to latest keeps focus and puts the last message above the composer. The draft survives dismissal. | iPhone UI | `testGlassComposerInLightMode` |
| GC-4 | Repeat in Codegraff Dark | The same controls and behavior remain available. | iPhone UI | `testGlassComposerInDarkMode` |
| GC-5 | Reverse the keyboard transition six times while following the latest reply | The presented reply stays within 4 pt of its original gap from the composer throughout the motion. | UIKit motion | `testInterruptedKeyboardMotionKeepsTranscriptAttached` |
| GC-6 | Ask VoiceOver for a later page while already at the latest reply with 400 pt reserved below the viewport | Report that there is no later page. Keep the same offset and continue following new replies. | UIKit accessibility | `testVoiceOverAtLatestWithKeyboardCannotPageBackwards` |

Use a portrait iPhone simulator with the hardware keyboard disconnected. Run the two `HarnessUITests/MobilePolishTests` methods and the three `HarnessTests/TranscriptLayoutTests` methods in the table alongside `testRowsRemainRealizedBeneathTopSafeArea` and `testAccessibilityPagesThroughVirtualizedHistory`. The UI tests use `-demo -huge -phoneSplit off` and the system keyboard. Inspect the saved `glass-*` attachments at rest, in history with the keyboard up, after jumping to the latest reply, and after dismissing the keyboard. Check the glass edge, button spacing and blurred rows in history. At the latest reply the area behind the keyboard can be empty.

## Spelling in the app composer

Run these `HarnessUITests/MobilePolishTests` on a portrait iPhone with the English software keyboard and auto-capitalization enabled. They tap individual system keys in an empty demo chat. On iOS 27, pressing Space after `Helo` can produce the same edits as choosing `Help` explicitly. Only the app's “Use Hello” button should change that choice.

| ID | User action | Expected result | Layer | Test |
|---|---|---|---|---|
| GC-7 | Type `Hello` and `Help` separately, then press Space and dismiss the keyboard. Repeat with `Helllo`, tapping “Use Hello” before Space. | Only the typo offers a 44 pt button. After acceptance the button disappears and the keyboard stays up. The draft keeps the correct word and one trailing space. | iPhone UI | `testComposerSpellingBeforeSpace` |
| GC-8 | Type `Helo`, press Space, tap “Use Hello”, type `z` without refocusing, then dismiss the keyboard. | The 44 pt action is available before Space and after iOS leaves `Helo` or substitutes `Help`. No automatic override. Acceptance preserves the separator, the caret stays at the end and the final draft is exactly `Hello z`. | iPhone UI | `testComposerSpellingAfterSpace` |
| GC-9 | Check valid words, a partially flagged word, mixed case, duplicate dictionary guesses and invalid candidates | Only complete misspellings qualify. Keep the requested language and initial capital. Count each valid suggestion once. | Dictionary stub | `testDictionaryFiltersAndCapitalization` |
| GC-10 | Rank missing or extra doubled letters, transposed pairs and ambiguous candidates | Prefer a unique repair with an intact suffix. Preserve dictionary order for ties and first-letter swaps such as `adres` with `address` and `dares`. | Ranking rule | `testUniqueRepairsAndTies` |
| GC-11 | Edit English prose after an emoji, then vary the language, focus, selection, typing settings and type of text | Match the exact UTF-16 word range only at the end. Ignore marked text, commands, code, paths, handles and ineligible lengths. | UIKit text view | `testFinalWordRequiresFocusedEnglishProse` |
| GC-12 | Simulate iOS replacing `Helo` with `Help` before Space. Tap after moving the caret, with an obsolete choice, or with the current choice. | Only the current offer at the original caret can replace the word. Preserve the emoji and separator, clear the offer and place the caret at the end after acceptance. | UIKit text view | `testTapRevalidatesOfferAndCaret` |

## App spelling mutation checks

Run `-only-testing:HarnessTests/ComposerSpellingTests` on the iPhone simulator. GC-12 uses the English system dictionary and observes the offer before tapping. The other checks use synthetic dictionary entries or text view state.

Against `5179bb1f`, each temporary copy of the app rule or model in the test target had one change. All four controls passed against the production source. **21 tried, 21 killed, 0 surviving.** The temporary copies were removed after the run.

| Mutants | Individual changes | Observed failure |
|---|---|---|
| 1–5 · GC-9 | Skip deduplication, ignore the flagged range, allow mixed case, discard capitalization, or accept misspelled candidates | Duplicate guesses favored `Help`. Valid and partial words received offers, mixed case passed, the capital was lost or a rejected guess appeared. |
| 6–10 · GC-10 | Accept ambiguous doubles, accept ambiguous swaps, allow first-letter swaps, or drop the suffix check separately for swaps and doubles | Ties favored a later candidate, `dares` displaced `address`, or `hellx` counted as a repair. |
| 11–18 · GC-11 | Remove each guard separately for focus, marked text, selection, English input, commands, inline code, autocorrection and spell checking | The final token became eligible in each excluded state. |
| 19–21 · GC-12 | Skip offer identity, skip the caret check, or discard the original typed word | An obsolete choice changed the draft, a tap replaced text after moving the caret, or the offer never arrived after iOS substituted `Help`. |

## App transcript mutation checks

Four changes to `NativeTranscriptTable.swift` ran together against synthetic history. The existing tests detected three. The VoiceOver paging clamp survived `testAccessibilityPagesThroughVirtualizedHistory`, which pages away from the tail first. GC-6 caught it in isolation. All four mutations were detected, with zero survivors. The transcript source was restored byte for byte after each run. All five selected transcript layout tests passed after restoration.

| Temporary change | Check | Failure observed |
|---|---|---|
| Shorten the table by 64 pt when the dock is tall | GC-1 | History ended at 780 pt in an 844 pt window. |
| Expand the VoiceOver area by 400 pt | GC-2 | Three fully obscured rows appeared in the accessibility list. |
| Stop mirroring the table offset during keyboard motion | GC-5 | The gap changed by 278 pt during interrupted motion, exceeding the 4 pt limit. |
| Ignore the bottom inset when paging with VoiceOver | GC-6 | Asking for a later page moved history backward by 371 pt and released follow mode. |

## Streaming disclosure regression

On the first app change, `testToolToggleReversalWhileStreamingKeepsTailAttached` failed ten consecutive runs. On the sixth append, the last tool row scrolled 24 pt above the realized area. A row that began at 64.67 pt remained at its mid-animation estimate of 214 pt after settling. Three instrumented trials confirmed the cell had left the table's realized rows.

Keep the existing window of rows above the composer's edge and extend the table below it by the covered height. Retain the original runway-based spring. The test checks that UIKit still has the row, its closed height is restored within 1 pt, intermediate frames remain smooth, and the reply stays pinned. All seven focused checks passed, including interrupted motion, real keyboard movement and VoiceOver paging.

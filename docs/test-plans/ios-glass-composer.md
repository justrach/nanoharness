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

## App transcript mutation checks

Four changes to `NativeTranscriptTable.swift` ran together against synthetic history. The existing tests detected three. The VoiceOver paging clamp survived `testAccessibilityPagesThroughVirtualizedHistory`, which pages away from the tail first. GC-6 caught it in isolation. All four mutations were detected, with zero survivors. The transcript source was restored byte for byte after each run. All five selected transcript layout tests passed after restoration.

| Temporary change | Check | Failure observed |
|---|---|---|
| Shorten the table by 64 pt when the dock is tall | GC-1 | History ended at 780 pt in an 844 pt window. |
| Expand the VoiceOver area by 400 pt | GC-2 | Three fully obscured rows appeared in the accessibility list. |
| Stop mirroring the table offset during keyboard motion | GC-5 | The gap changed by 278 pt during interrupted motion, exceeding the 4 pt limit. |
| Ignore the bottom inset when paging with VoiceOver | GC-6 | Asking for a later page moved history backward by 371 pt and released follow mode. |

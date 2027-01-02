# Conversation under the iPhone keyboard

| ID | User action | Expected result | Layer | Test |
|---|---|---|---|---|
| GC-1 | Read earlier messages with 400 pt reserved for the composer and keyboard | Rows continue behind both to the bottom edge. The header still has its underlay. The logical reading area ends above the composer, and the newest reply fits there when following the tail. | UIKit layout | `testHistoryRendersUnderKeyboardWithoutExpandingTouchOrVoiceOverArea` |
| GC-2 | Tap or explore the area below the reading viewport with VoiceOver | Fully obscured rows receive neither touches nor accessibility focus. Visible rows remain accessible. | UIKit hit testing and accessibility | `testHistoryRendersUnderKeyboardWithoutExpandingTouchOrVoiceOverArea` |
| GC-3 | Open the synthetic transcript in Codegraff Light, scroll back and type a multiline draft | The editor sits above the controls. Send stays enabled with a 44 pt tap target clear of the native keyboard. Jump to latest keeps focus and puts the last message above the composer. The draft survives dismissal. | iPhone UI | `testGlassComposerInLightMode` |
| GC-4 | Repeat in Codegraff Dark | The same controls and behavior remain available. | iPhone UI | `testGlassComposerInDarkMode` |

Use a portrait iPhone simulator with the hardware keyboard disconnected. Run the two `HarnessUITests/MobilePolishTests` methods and the new `HarnessTests/TranscriptLayoutTests` method alongside `testRowsRemainRealizedBeneathTopSafeArea`. The UI tests use `-demo -huge -phoneSplit off` and the system keyboard. Inspect the saved `glass-*` attachments at rest, in history with the keyboard up, after jumping to the latest reply, and after dismissing the keyboard. Check the glass edge, button spacing and blurred rows in history. At the latest reply the area behind the keyboard can be empty.

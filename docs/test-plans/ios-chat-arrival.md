# Streaming replies on iOS

Use synthetic text and an injected clock in milliseconds. Check each append
against its own arrival time, including while more words are streaming.
The opacity multiplier applies to the original text color for each style.

| Id | Scenario | Expected result | Test |
|---|---|---|---|
| CA-1 | Append words to a visible paragraph | On their first frame the new words have at least 65% opacity. They brighten gradually, never dim, and reach full opacity within 120 ms. | `testNewSuffixIsRegisteredBeforeItsFirstRender` and `testNewWordsStartReadableAndFadeSmoothlyWithin120Milliseconds` |
| CA-2 | Append 48 characters at 5 ms intervals, pause and resume | The first half finishes during the burst. The last character finishes within 120 ms. A new append leaves the settled text fully visible. | `testFastBurstsNeverExtendAnEarlierWordsDeadline` |
| CA-3 | Shorten or extend Markdown and reattach a row | Each visible character appears exactly once and existing words never fade again. | `testVisibleSuffixNeverDimsAcrossBurstsOrMarkdownLengthChanges` and `testReattachedStreamingTextStartsVisibleAndOnlyNewTextFades` |
| CA-4 | Append a multi-code-unit emoji followed by inline code | The initial letter retains its color. The emoji and code brighten together using their own foreground colors. | `testVeilUsesCharacterOffsetsAcrossEmojiAndStyleBoundaries` |
| CA-5 | Render without a veil, as the streaming row does with Reduce Motion | Plain text and code immediately use their full style opacity. | `testUnveiledTextUsesFullStyleOpacityImmediately` |
| CA-6 | Turn Reduce Motion on, append emoji and right-to-left text, then turn it off | Words already drawn at full opacity stay bright. The next character alone fades in. | `testTurningReduceMotionOffMidReplyKeepsVisibleWordsBright` |

For an end-to-end check, enable Reduce Motion in the simulator and stream a
synthetic reply. Confirm that words appear with no fade. The unit test for
CA-5 covers the renderer once the row has passed it a nil veil.

Mutation pass (1 tried, 1 killed, 0 surviving). CA-1 caught a first frame at
64% opacity. The separate CA-6 check exposed a second fade on visible words
when Reduce Motion was switched off mid-reply.

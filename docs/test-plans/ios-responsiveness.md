# iOS session responsiveness

| Id | Interaction | Expected result | Layer | Test |
|---|---|---|---|---|
| IR-1 | Show the default or expanded session header | The default header requests no session list. The expanded header loads it once in order. | Unit | `SessionPagingTests.testOnlyVisibleHeaderControlsLoadChats` |
| IR-2 | Change sessions or release a short swipe | Slides take at most 180 ms, returns at most 120 ms. Reduce Motion removes both. | Unit | `SessionPagingTests.testSessionMotionBudgetsAndReducedMotion` |
| IR-3 | Stream, append, reorder or replace transcript rows | Existing rows retain their previous versions by ID. New rows have none. Only a positioned, nonempty strict prefix qualifies for append. | Unit | `TranscriptLongSessionPerfTests.testTranscriptRefreshIdentities` |
| IR-4 | Stream updates over 2,000 rows with eight visible | Median refresh planning takes less than half the time of indexing every row. Both paths identify the changed row. | Performance | `TranscriptLongSessionPerfTests.testStreamingRefreshPlanningCost` |
| IR-5 | Swipe the default header left, then right | The next session appears, then the original returns without exposing auxiliary buttons. | Demo UI | `DefaultSessionSwipeUITests.testDefaultHeaderSwipesBothWays` |
| IR-6 | Press a button or resize the composer | Press feedback takes at most 90 ms and composer changes take at most 140 ms. A swipe down dismisses the keyboard. | Unit and demo UI | `SessionPagingTests.testComposerAndPressMotionBudgets`, `ComposerKeyboardUITests.testSwipeDownInPromptDismissesKeyboard` |
| IR-7 | Open the overview with 1,000 unpinned sessions | Newest chats still come first. Median sorting time improves by at least 1.5×. Searching still finds matching sessions and shows the empty state. | Performance and demo UI | `SessionOrderTests.testUnpinnedOverviewCost`, `HomeFilterUITests.testSearchFindsSessionsAndShowsEmptyState` |
| IR-8 | Append new text to a long streaming reply | Both fixtures end in a streaming text part. The cached rows match a fresh build as the reply grows and settles. | Unit and performance | `TranscriptLongSessionPerfTests.testCachedRowsMatchFromScratchAcrossUpdates`, `testRowRebuildPerformance` |

## Regression checks

An independent Swift runner compared the refresh plan against an ID lookup
across 8,450 synthetic combinations of old and new rows and positioning state.
The tests caught all 10 mutations, covering transcript identity and append
checks, header loading, motion settings, paging boundaries and the counter.
IR-3 now includes a swap and a replacement with the same row count. A count
check alone missed both cases.

The two timing tests compare medians against the previous algorithms in the
same process. They measure ordering and refresh planning separately from
layout, drawing and network time.

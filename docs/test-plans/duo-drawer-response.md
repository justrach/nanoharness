# Duo cover sessions drawer

Run the drawer tests with synthetic sessions on the Duo cover. The original
slide took 180 ms and the list recomputed the results for its empty state.

| Id | What the person does | What must then be true | Layer | Test |
|---|---|---|---|---|
| DR-1 | Opens or closes Sessions | The slide duration is positive and at most 150 ms. Reduce Motion disables the slide. | Rule | `testDrawerSlidesWithin150MillisecondsUnlessMotionIsReduced` |
| DR-2 | Searches for part of a title, clears the search or enters an absent term | Matches keep recent-first order. Search ignores case and surrounding spaces. The rows and empty state use one result per render. | Rule | `testDrawerSearchPreservesRecentFirstOrder` |
| DR-3 | Opens Sessions and taps the backdrop | The whole chat page moves together and returns to its original position. | UI | `testDrawerPushesWholeChatAndRestoresIt` |
| DR-4 | Searches for an absent term, clears the search and switches sessions | The empty state disappears and both the other and original session open in place. | UI | `testSearchAndSelectionSwitchInPlaceIncludingBackToTheOriginalSession` |
| DR-5 | Searches for ten matching titles among 1,000 sessions | The matching IDs and order are identical. Median time is at least 1.5× faster than sorting all sessions before filtering. | Performance | `testSelectiveDrawerSearchCost` |
| DR-6 | Pastes Arabic text surrounded by line breaks | The drawer finds the matching title. | Rule | `testDrawerSearchTrimsNewlines` |

## Results

DR-1 failed at 180 ms with and without Reduce Motion. DR-5 originally took
about 6.5 ms on both paths. With sorting limited to the matches, the median
of 20 Debug simulator runs was 0.92 ms versus 6.46 ms for sorting first.
This measures filtering and ordering only.

DR-6 caught a mutation that trimmed spaces but kept newlines. All nine
mutations failed the final tests. Results matched the original search in
105 comparisons including tied timestamps, Unicode and long search strings.

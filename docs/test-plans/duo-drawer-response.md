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

# Typing on the Duo cover

Use the demo chat with the software keyboard on the 466 × 678 pt Duo cover.
The system bar leaves 382 pt for chat and the focused composer has 344 pt inside its margins.

| Id | What the person does | What must then be true | Layer | Test |
|---|---|---|---|---|
| DC-1 | Focuses the editor with a model token on a 344 pt cover composer | The editor gets its own row. Without the token, on a non-cover layout, or at 600 pt the composer stays inline. | Rule | `DuoChatTests.testOnlyANarrowCoverWithAModelTokenStacksTheEditor` |
| DC-2 | Types “Synthetic cover draft” while a turn runs | The editor has at least 290 pt and the model has at least 100 pt. Attach, model, microphone and send remain tappable below the editor and above the keyboard. The transcript keeps its inset. | UI | `DuoCoverUITests.testTypingKeepsComposerAndTranscriptInsideTheCover` |
| DC-3 | Opens the model picker and taps Close without changing the selection | The original draft remains in the tappable editor. | UI | `DuoCoverUITests.testCoverDraftSurvivesOpeningAndClosingModelPicker` |
| DC-4 | Sizes the cover composer just below and at the inline width | The draft gets a row of its own at 407.5 pt and shares a row at 408 pt. | Rule | `DuoChatTests.testCoverInlineWidthBoundary` |

## Results

The keyboard test failed on the original layout. Its text field was 132 pt wide
and the model button was about 42 pt wide. On the 466 × 678 pt Duo simulator
they measured 320 pt and 163 pt after the change. The short draft fit on one
line and the controls stayed above the keyboard. Its composer occupied 18 pt
more height. Opening and closing the model picker kept the draft intact.

The first mutation pass missed two changes to the width cutoff. DC-4 caught
both. All six mutations failed the final tests. A separate sweep checked
14,404 combinations of width, cover and token availability.

Both keyboard tests require the keyboard frame to be inside the window.
A separate run reported a keyboard starting at 722 pt on a 678 pt display
despite passing the existence check. With the software keyboard visible,
its keys began at 433 pt and the toolbar ended at 376 pt.

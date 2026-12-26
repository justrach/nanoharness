# Typing on the Duo cover

Use the demo chat with the software keyboard on the 466 × 678 pt Duo cover.
The system bar leaves 382 pt for chat and the focused composer has 344 pt inside its margins.

| Id | What the person does | What must then be true | Layer | Test |
|---|---|---|---|---|
| DC-1 | Focuses the editor with a model token on a 344 pt cover composer | The editor gets its own row. Without the token, on a non-cover layout, or at 600 pt the composer stays inline. | Rule | `DuoChatTests.testOnlyANarrowCoverWithAModelTokenStacksTheEditor` |
| DC-2 | Types “Synthetic cover draft” while a turn runs | The editor has at least 290 pt and the model has at least 100 pt. Attach, model, microphone and send remain tappable below the editor and above the keyboard. The transcript keeps its inset. | UI | `DuoCoverUITests.testTypingKeepsComposerAndTranscriptInsideTheCover` |
| DC-3 | Opens the model picker and taps Close without changing the selection | The original draft remains in the tappable editor. | UI | `DuoCoverUITests.testCoverDraftSurvivesOpeningAndClosingModelPicker` |

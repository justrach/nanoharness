# iOS composer measurement

| Id | Interaction | Expected result | Layer | Test |
|---|---|---|---|---|
| CT-1 | Request the same size repeatedly while a long draft is open | The editor gives UIKit’s height every time. Repeated proposals take less than one fifth of the uncached time. | Native editor performance | `testRepeatedComposerMeasurementCost` |
| CT-2 | Replace a draft with the same UTF-16 length through the controller, then edit text storage directly and clear | Newline changes alter the height immediately. Clearing returns to a single line. | Native editor | `testComposerMeasurementTracksEqualLengthEditsAndClearing` |
| CT-3 | Change the available width, line cap or Dynamic Type font | The editor matches fresh UIKit measurement at every size, including a return to the original width. | Native editor | `testComposerMeasurementTracksWidthLineCapAndDynamicType` |
| CT-4 | Compose marked text, replace it, then commit | The editor grows during composition, preserves focus and marked text during layout, and measures the committed result correctly. | Mounted native editor | `testComposerMeasurementFollowsMarkedTextBeforeCommit` |
| CT-5 | Expand the standard portrait composer with a short draft, then enter several lines and enlarge the font | A single line reserves 44 pt above the toolbar. Additional lines and larger text grow the card. | Hosted SwiftUI shell | `testExpandedComposerReservesOneTouchTargetAndGrowsWithText` |

Run `HarnessTests/ComposerEditorTests` on a simulator. All inputs are synthetic.
The benchmark measures synchronous layout on the main actor, excluding typing, network and rendering.

Mutation pass (1 tried, 1 killed, 0 surviving). CT-3 failed when the editor
reused the previous height after the available width changed.

On the Duo cover, run `DuoCoverUITests` with the English software keyboard.
Injecting the entire draft with XCTest hid the keys during the layout check.
The two typing cases tap each visible key and verify the draft before checking
the toolbar and opening the model picker. See [the cover cases](duo-cover-typing.md).

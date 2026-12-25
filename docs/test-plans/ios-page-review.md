# Review a localhost page on iPhone

| ID | Action | Expected | Layer | Test |
|---|---|---|---|---|
| IP-1 | Open a chat’s localhost link and tap Annotate over the Water button | Mark the frozen frame without tapping the remote page. Finish the note and add to the owning composer. One marked image and feedback appear, nothing sends. | Demo UI | `testAnnotatingAButtonReturnsOnlyToTheDraft` |
| IP-2 | Place a pin in an aspect-fitted image, rotate or open the keyboard | Pins stay normalized and report CSS coordinates. Invalid taps or sizes are rejected. | Model | `PageReviewTests.testPinsStayNormalizedAcrossResizesAndReportCSSPixels` |
| IP-3 | Open a URL with a query and fragment, delete or edit a note, then add | No URL suffix, deleted or blank note reaches the draft. At most eight pins fit; replacing one preserves existing IDs and assigns a fresh ID. | Model | `PageReviewTests.testFeedbackOmitsURLSuffixAndDeletedOrBlankPins` |
| IP-4 | Cancel and return to the page | No attachment, page action or draft change from placing the pin. | Demo UI | `testCancelReviewRestoresPage` |

## Model breaker pass

**1 tried, 1 killed, 0 surviving.** Removing `page.query = nil` from
`PageReview.feedback` exposed `?draft=private` in the heading. IP-3 failed
(exit 1). Restored that line by hand and verified the original file checksum.

`sh .graff/ios-review/breaker.sh` assembled the model and both model test
bodies into one `xcrun swift` script with Foundation-only assertion helpers.
All 20 iterations passed before mutation and again after restoration. Extra
checks covered repeated deletion and stale edits, 601 multi-scalar emoji,
right-to-left text, and an IPv6 URL with escaped path delimiters.

# iPhone Duo keyboard spacing: test plan

`DuoKeyboardSpacingTests` calls the real `KeyboardPlaneLayout.build` at its `preferredHeight`, using synthetic scene and extension dimensions. The spacing references are from [Hex's keyboard measurements](https://github.com/anomalyco/hex/blob/49feaee907cb6b09b134d550df900fb363f661f8/ios/HEXShared/FullKeyboard/KeyboardLayout.swift#L470-L538) and [the Duo comparison](https://github.com/anomalyco/hex/issues/3683).

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| DK-1 | Types on the 466 × 678 pt cover screen (452 pt extension) | One space bar; `q` starts 18.5 pt from the screen edge (11.5 pt inside the extension); 45 pt key height, 56 pt row pitch, 6 pt column gap | Layout | `testCoverMatchesScreenInsetAndNativeRowSpacing` |
| DK-2 | Types unfolded on the 669 × 951 pt inner screen (655 pt extension) | One joined plane with a tappable center; 19 pt screen inset, 49.6 pt key height, 63.7 pt row pitch, 9 pt column gap | Layout / hit testing | `testUnfoldedTallStaysJoinedWithNativeRowSpacing` |
| DK-3 | Types unfolded on the 951 × 669 pt inner screen (801 pt extension inset by 75 pt per side) | `q` starts 11 pt inside the extension; 46.3 pt letter width on a 57 pt column pitch, 41.7 pt key height on a 55.1 pt row pitch; `t` and `y` remain tappable on opposite sides, every row's center is untappable, and both space bars work | Layout / hit testing | `testUnfoldedWideMatchesSplitSpacingWithDeadCenterAndTwoSpaceBars` |
| DK-4 | Types in the same 801 pt extension width on an iPad or a regular Max-class phone in landscape | One space bar and a tappable top-row center; matching view width alone cannot cause a split, and iPad stays joined even with synthetic Duo screen dimensions | Layout / hit testing | `testWideHostDoesNotSplitAnIPadOrRegularPhone` |

DK-1 through DK-3 failed with the signature-only `screenWidth` stub; DK-4 passed. All four passed with the new layout. The separate wide-inset mutation run timed out before producing a result; the mutation was reverted. After implementation, compare with Apple's keyboard in the same plain text field on the Duo in all three postures. Capture before/after in light and dark, and test rotating or unfolding while focused, tapping both space bars and the split center. The geometry tests do not verify live scene bounds delivery or extension rendering.

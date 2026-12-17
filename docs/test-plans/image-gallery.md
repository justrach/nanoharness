# Moving between images in a transcript

The desktop viewer already supports keyboard navigation in a group of image
reads (#406). The pointer should reach the same neighbours. The phone should
keep Save and Share attached to whichever picture is on screen.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IG-1 | Opens one image or asks for a neighbour after the group has gone away | Both directions are unavailable | Shared rule | `image gallery shared neighbours and zoom limits` and `testImageGalleryNeighboursAndZoomLimits` |
| IG-2 | Opens the first, middle or last image in one group | Only adjacent pictures are available. Navigation stops at each end | Shared rule | Same runners, `apps/parity/vectors/image-gallery.json` |
| IG-3 | Zooms in, out or toggles between fit and actual size | The scale stays between fit and four times original size. At fit the percentage button goes to actual size, elsewhere it returns to fit | Shared rule | Same runners, zoom rows |
| IG-4 | Opens the last thumbnail, zooms in, clicks Previous image, then Next image, then presses Escape | The image changes, zoom resets, the unreachable arrow disappears, and closing removes the controls | Desktop UI | `image gallery arrows switch the opened picture and reset the zoom without leaving the group` |
| IG-5 | Expands a read, opens the picture, navigates with arrow keys, closes and repeats in fullscreen | Each picture fits, the middle picture has both arrows, and a closed viewer has no zoom controls | Desktop scene | `scenes/image-gallery-light.json` and `scenes/image-gallery-dark.json` |
| IG-6 | Opens a single picture on iOS, then the middle of a group | The single picture has no arrows. Changing images updates the title, save and share targets. Dismissing returns to the same transcript | iOS UI | Exercise a synthetic transcript on iPhone and iPad in both appearances |
| IG-7 | Uses Tab from Close in the viewer | Focus reaches the available arrow and enabled toolbar controls, then returns to Close without entering the transcript | Desktop UI | `image zoom ui Tab stays inside the enlarged view while it is up` |
| IG-8 | Opens native or Markdown images individually, then opens the gallery stage | Single images have no navigation. The gallery moves through its original chat's pictures in order and closes on Escape | Desktop UI | `reply images actual native and Markdown pictures open the enlarged viewer` and `reply images multi-image runs group into a gallery card with switching and preview` |
| IG-9 | Taps one of several pictures with the same name, with other images unavailable | The selected picture stays selected. Loaded neighbours retain their original order | iOS rule | `testImageGalleryKeepsLoadedNeighboursAndSelectedOccurrence` |
| IG-10 | Opens a missing or out-of-range picture | No preview opens and the lookup does not consult siblings | iOS rule | `testImageGalleryDoesNotSubstituteAnUnavailableSelection` |
| IG-11 | Taps the final A in a generated reply containing A, B, A | The selected part opens at index 2. A row from another message or a missing part cannot select a picture | iOS rule | `testGeneratedImageGallerySelectsByPartWithinItsMessage` |

Run the desktop tests with the filter `image gallery` and run the Swift
fixture through `HarnessTests/ParityTests/testImageGalleryNeighboursAndZoomLimits`.
The desktop scenes use three names for the same synthetic 240 × 120 image.
Check the footer for the name of the selected picture. Compare the first,
middle, last and fullscreen middle frames. In the baseline the keyboard
already changes the name, while the viewer has no on-screen arrows.

## Breaker findings

Selecting the last of two identical generated references originally opened
the first occurrence. The A, B, A reproduction returned index 0. IG-11 now
checks that matching the message and part selects index 2. IG-9 also checks
distinct objects with identical non-ASCII filenames. Run all four phone
rules with `-only-testing:HarnessTests/ParityTests`.

The independent mutation pass used temporary extracts of the production
helpers. The Swift harness ran the parity cases with stand-ins for image
objects. The Zig harness drove the navigation and reset helpers with two
synthetic siblings. These checks exercise the rules separately from native
rendering. The original helpers passed all 20 repetitions of each check.

| Rules changed | Tried | Killed | Survived |
|---|---:|---:|---:|
| Swift direction, edge bounds and invalid positions | 5 | 5 | 0 |
| Swift fit, actual size, upper and lower bounds and zoom increment | 5 | 5 | 0 |
| Swift sibling selection, ordering, invalid images and message identity | 11 | 11 | 0 |
| Zig zoom reset, next direction, stale frame and ungrouped image | 4 | 4 | 0 |

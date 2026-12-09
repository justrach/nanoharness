# Test plan: an inline picture enlarged in place

A picture in the activity card (a row's 44 × 28 thumbnail, or the picture
an opened row shows inline) used to open in the side pane when pressed, and
every other picture (a reply's, a gallery's, a before/after pair, a sent
attachment, a GitHub description's) opened a near-full-window "Image
preview" sheet. Now there is one image viewer, and a press enlarges the
picture in place: the picture grows out of the rect it sits in
to the largest size that fits the window less a 48 px margin, never past its
own pixels, over a scrim, and every way out shrinks it back into that rect
(or fades it where it is when the row has gone). The side pane stays one
named action away. The old sheet's capabilities (zoom, pinch and scroll
zoom about the pointer, drag to pan, copy, annotate, Esc) live on in the
viewer's quiet icon bar.

Rules: `apps/nano/src/image_zoom.zig` (`targetRect`, `lerpRect`,
`clampInto`, `coverPart`, `closeTo`, `pressAction`, `keyAction`,
`hitCloses`, `step`, `State`, `pose`). View:
`apps/nano/src/view_image_zoom.zig` (`open`, `observe`, `keys`, `draw`,
`palette`), wired in `view_tool_tree.zig` (the thumbnail and the inline
picture) and `view.zig` (keys first, drawn over everything else).

Tests: `apps/nano/src/tests_image_zoom.zig` (rules) and
`apps/nano/src/tests_ui_image_zoom.zig` (the real window under nanoui's
Tester), plus the changed `activity card preview the file name opens the
file in the side pane, the picture enlarges in place` in
`tests_ui_activity_card.zig`. Scenes: `apps/nano/scenes/image-zoom-*.json`.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IZ-R1 | Enlarges a 2560 × 1600, a 4000 × 1000 and a 600 × 3000 picture in a 1440 × 900 window | Each is as large as fits the window less 48 px a side, aspect kept, centred | rule | `image zoom rule a large picture fits the window less its margin, keeping its aspect, centred` |
| IZ-R2 | Enlarges a 240 × 120 picture | It centres at 240 × 120, never upscaled | rule | `image zoom rule a small picture centres at its natural size, never upscaled` |
| IZ-R3 | Gives the rule a pane's rect instead of the window's | The target centres in that rect | rule | `image zoom rule the target follows the bounds it is given, a pane or an offset window` |
| IZ-R4 | Zero, infinite or tiny sizes | A finite rect, never negative | rule | `image zoom rule degenerate sizes give a finite, non-negative rect` |
| IZ-R5 | A spring overshoot past the window | Clamped inside it; only the spilling side moves | rule | `image zoom rule an overshoot is clamped into the window` |
| IZ-R6 | Interpolates source to target | 0 is the source, 1 the target | rule | `image zoom rule lerp runs from the source at 0 to the target at 1` |
| IZ-R7 | Draws a 2:1 picture in a 44 × 28 box, then at its own aspect | Cropped to fill, then the whole picture | rule | `image zoom rule the crop fills the box and is the whole picture at its own aspect` |
| IZ-R8 | Closes with the source on screen, half hidden, culled or scrolled away | Shrinks to it when at least half shows, else fades | rule | `image zoom rule close shrinks to a source on screen and fades when it is gone or mostly hidden` |
| IZ-R9 | Presses the picture, the thumbnail, the row, the file name, with and without a picture to show | Enlarge, enlarge, fold, side pane; nothing (no empty overlay) for a missing picture | rule | `image zoom rule which press opens what` |
| IZ-R10 | Presses keys while it is up, then while it closes | Esc closes, arrows step, Enter/Space activate, Tab cycles, the rest is swallowed; closing passes everything on | rule | `image zoom rule keys while it is up never reach the composer or the transcript` |
| IZ-R11 | Clicks the scrim, the picture, the close control, an action | The first three close, the action doesn't | rule | `image zoom rule the scrim, the picture and the close control close it, the actions don't` |
| IZ-R12 | Steps left and right through three pictures | Moves one at a time, never wraps | rule | `image zoom rule left and right step through a card's pictures without wrapping` |
| IZ-R13 | Opens it under Standard, Expressive and Crisp (injected clock) | Over 85% there by 150 ms, overshoot under 5%, at rest under 0.5 s | rule | `image zoom rule opening grows to the target in about a fifth of a second with each motion scheme` |
| IZ-R14 | Closes after it lands | Quicker than it opened; never shrinks past its source | rule | `image zoom rule closing is quicker than opening and ends at its source` |
| IZ-R15 | Closes mid-open, then opens mid-close | Same position and velocity at the switch, no jump, never reaches full size | rule | `image zoom rule a close mid-open reverses from where it is, without a jump` |
| IZ-R16 | Opens and closes with reduced motion | Shown and hidden at once | rule | `image zoom rule reduced motion shows and hides at once` |
| IZ-R17 | Closes twice in one frame, or closes a closing picture | The close in flight carries on | rule | `image zoom rule a closed or closing zoom ignores a second close` |
| IZ-R18 | Samples the pose at 0, ½, 1, past 1 and below 0 | Rect, corners (4 → 8 px) and scrim move together; inside the window; never inside out | rule | `image zoom rule the pose grows from the source, dims the scrim and rounds the corners with it` |
| IZ-R19 | Samples a fading pose | It stays where it is; it and the scrim fade together | rule | `image zoom rule a fading picture stays where it is and fades with the scrim` |
| IZ-U1 | Opens a row and presses its inline picture, Light and Dark | Enlarged at 1:1, centred, scrim over the whole window; no side pane | UI tree | `image zoom ui pressing the inline picture enlarges it over the window, not in the side pane` |
| IZ-U2 | Presses a folded row's thumbnail, then another row behind the scrim | Enlarged; the row stays folded; the second click only closes it | UI tree | `image zoom ui pressing a folded row's thumbnail enlarges it and leaves the row folded` |
| IZ-U3 | Presses a row's verb | The row folds open; nothing enlarges | UI tree | `image zoom ui a press on a row folds it and never enlarges` |
| IZ-U4 | Presses a thumbnail and watches the frames | The first frame is exactly the thumbnail's rect, then it grows to the target | UI tree | `image zoom ui the picture grows out of the thumbnail it was pressed on` |
| IZ-U5 | Scrolls, presses Page Down and types while it is up | No row moves, the composer stays empty | UI tree | `image zoom ui the transcript behind neither scrolls nor reflows` |
| IZ-U6 | Closes with Esc, the scrim, the picture, the close control | Each closes it; it opens again after | UI tree | `image zoom ui Esc, the scrim, the picture and the close control each close it` |
| IZ-U7 | Presses Esc after it lands | It shrinks every frame, stays in the window and ends on the thumbnail | UI tree | `image zoom ui it shrinks back into the thumbnail it came from` |
| IZ-U8 | Uses each way out two frames into opening | It reverses from where it is (no jump to either end) and closes | UI tree | `image zoom ui every way out works mid-open and reverses from where the picture is` |
| IZ-U9 | Tabs to the thumbnail (a 32 px target), presses Enter, then Esc | Opens; focus moves into it; Esc returns focus to the thumbnail | UI tree | `image zoom ui focus returns to the thumbnail that opened it, from the keyboard` |
| IZ-U10 | Tabs to the inline picture, presses Space, then Esc | Opens, closes, focus back on the picture | UI tree | `image zoom ui Space on the focused inline picture enlarges it` |
| IZ-U11 | Presses Tab six times while it is up | Focus stays on its own controls | UI tree | `image zoom ui Tab stays inside the enlarged view while it is up` |
| IZ-U12 | Looks at and hovers the close control | A 32 px disc 16 px in from the top right, clear of the picture, tooltip "Close (Esc)" | UI tree | `image zoom ui the close control is a labelled 32 px disc in the top right that names Esc` |
| IZ-U13 | Presses Open in side panel | The file opens in the side pane, the picture closes | UI tree | `image zoom ui Open in side panel is a named action that opens the file there` |
| IZ-U14 | Presses Copy image | The clipboard holds the picture's bytes, "Copied" shows, it stays up | UI tree | `image zoom ui Copy image copies the picture's bytes and keeps it open` |
| IZ-U15 | Reads the bar | The file name, then "240 × 120 · 548 bytes" in tabular figures | UI tree | `image zoom ui the bar names the picture with its size` |
| IZ-U16 | Presses Left, Right, Right in a card with two pictures, then Esc | Steps to the picture above and back, stops at the last, closes into the one showing | UI tree | `image zoom ui left and right step through the card's pictures` |
| IZ-U17 | Turns on Reduce motion, presses the thumbnail, then Esc | At its target on the press's frame; gone on Esc's | UI tree | `image zoom ui reduced motion shows and hides it at once` |
| IZ-U18 | Resizes the window while it is up | The picture, scrim and close refit the new window | UI tree | `image zoom ui a window resized while it is up refits the picture` |
| IZ-U19 | Has its row folded away while it is up, then presses Esc | It fades where it is instead of shrinking toward nothing | UI tree | `image zoom ui a source gone from the transcript fades out where it is` |
| IZ-F1 | The engine refuses the picture (gone, another device) | No thumbnail, the "Couldn't load this image" line; pressing it opens no overlay | failure | `image zoom failure a picture that can't be loaded shows its line and never an empty overlay` |
| IZ-S1 | Opens it from the left pane of a split | It covers the whole window, centred on it | state | `image zoom state it covers the whole window in a split, from either pane` |
| IZ-S2 | Opens it in fullscreen, Light and Dark | The whole screen, the same close in the same corner | state | `image zoom state fullscreen is the same design: the whole screen, the same close` |
| IZ-S3 | Clicks the picture or the file name of an opened image row | The file name opens the side pane; the picture enlarges | UI tree | `activity card preview the file name opens the file in the side pane, the picture enlarges in place` |
| IZ-T1 | Reads the overlay's colours over a white and a black picture, Light and Dark | The close disc's edge stands at 3:1 off the dimmed ground, its glyph and the bar's words at 4.5:1 on their opaque fills | UI tree | `image zoom themes the close control and the bar read over any picture in Light and Dark` |
| IZ-R20 | Asks for the fit of a large and a small picture, and the percentage at several scales | Largest that fits, never past 1:1; the percentage is the picture's own pixels | rule | `image zoom rule fit is the largest scale that fits, never past 1:1, and the percentage says so` |
| IZ-R21 | Clamps scales below the fit and past 4 | Held between the fit and 400% | rule | `image zoom rule scale stays between fit and four times the picture's pixels` |
| IZ-R22 | Zooms a small and a large picture | It grows to its room, then is cropped about a centre held inside the picture | rule | `image zoom rule zooming in grows the picture to the room it has, then crops it` |
| IZ-R23 | Zooms about a pointer to three scales | The picture point under the pointer stays put | rule | `image zoom rule a zoom keeps the picture point under the pointer where it is` |
| IZ-R24 | Drags by (−100, 40) and far past the edge | The view moves by those pixels and stops at the edge | rule | `image zoom rule a drag pans the picture with the pointer, held inside its edges` |
| IZ-R25 | Uses the percentage control at and away from the fit | Fit goes to 1:1, anything else to fit; the label says which | rule | `image zoom rule one control toggles fit and actual size, and says which` |
| IZ-R26 | Lets go on the picture after a click or a drag, in and out of annotate mode | A click closes (drops a pin when annotating); a drag only pans | rule | `image zoom rule a click on the picture closes it, a drag pans, in annotate a click drops a pin` |
| IZ-V1 | Opens it, Light and Dark | Close and one bar of 32 px icon controls, each named, with tooltips; "100%"; none of the old sheet's title, word buttons or instructions | UI tree | `image zoom viewer the chrome is a close disc and one bar of named icon controls, never a sheet` |
| IZ-V2 | Presses Zoom in, the percentage, Zoom out at fit | 150% and 360 px wide about the centre; back to 100%; Zoom out is off and closes nothing | UI tree | `image zoom viewer Zoom in grows the picture about its centre and the percentage is honest` |
| IZ-V3 | Scrolls over the picture, drags it, scrolls over the scrim | 400% about the pointer; the drag pans and doesn't close; the scrim's wheel zooms nothing | UI tree | `image zoom viewer the wheel zooms about the pointer, a drag pans and doesn't close` |
| IZ-V4 | Annotates: clicks the picture, writes a note, sends | A pin, not a close; the draft gets the note and the file name; it closes | UI tree | `image zoom viewer annotate drops pins on the picture and sends them to the composer` |
| IZ-C1 | Presses a native or Markdown reply picture, zooms, fits, Esc | The viewer (not the sheet), no new reads | UI tree | `reply images actual native and Markdown pictures open the enlarged viewer` |
| IZ-C2 | Tabs round the viewer, Enter on Zoom in, Shift-Tab, Esc, reopens with Enter | Focus stays in it with a ring; returns to the picture | UI tree | `reply images viewer contains keyboard focus and restores its trigger` |
| IZ-C3 | Wheel, drag, pinch over the scrim and over the picture, reduced motion | Anchored zoom to 400%, pan, nothing from the scrim, back to 100% | UI tree | `reply images wheel zoom is cursor anchored and isolated from the page` |
| IZ-C4 | Presses an assistant picture in a four-pane split, a Markdown one, a sent one | The viewer covers the window; zoomed it is wider than the pane | UI tree | `reply images production pane opens and closes window previews for assistant and sent pictures` |
| IZ-C5 | Copies at 4× with a moved centre, then with a failing clipboard | Original bytes, "Copied", zoom kept; "Copy failed" | UI tree | `image viewer Copy image copies original bytes preserves zoom and surfaces failure` |
| IZ-C6 | Annotates in the viewer, at full and narrow width; Esc peels note, mode, viewer | As before the change | UI tree | `image viewer Annotate mode drops numbered pins and attaches feedback to composer`, `image viewer Annotate full production desktop handoff works at narrow width`, `reply images Escape peels pin note focus then annotate mode before closing preview` |
| IZ-C7 | Presses a gallery's stage | The viewer | UI tree | `reply images multi-image runs group into a gallery card with switching and preview` |
| IZ-C8 | Presses a GitHub description's and an activity comment's picture | The viewer over the window, no Annotate or side panel, anchored zoom, fit, close; no fetches | UI tree | `github child description and activity images open the image viewer without navigating away` |
| IZ-E1 | Opens a picture in a window, in fullscreen, in a split, over a very light and a very dark picture, Light and Dark | The pictures in the pull request | scene | `scenes/image-zoom-*.json` |

# The image viewer

Pressing a picture in the app enlarges it in place: an activity row's thumbnail or the picture an opened row shows, a reply's image, a generated image, a gallery's stage, a before/after pair, a picture you sent, or a picture in a GitHub description or comment. The picture grows out of the rect it sits in, over a dimmed scrim, to the largest size that fits the window with a 64 px margin, never past its own pixels. The chat stays faintly visible behind the scrim and doesn't scroll or move. It covers the whole window, in a split as in fullscreen.

The picture is the surface. Around it there is only:

- **Close**, a 32 px disc in the window's top right corner (below Windows' own caption buttons). Its tooltip is "Close (Esc)".
- One bar under the picture: its name and "width × height · size", then icon controls, each with a tooltip and an accessible name: **Zoom out**, the percentage (it toggles **Actual size** and **Zoom to fit**, and says which), **Zoom in**, **Copy image**, **Annotate**, and **Open in side panel** for a picture in the open chat's checkout. A GitHub picture has no Annotate or Open in side panel. **Copy image** copies the original bytes and shows "Copied" or "Copy failed".

Ways out: Esc, a click on the scrim, a click on the picture, or Close. Each works while it is still opening, and turns it round from where it is. It shrinks back into the rect it came from; if that rect has scrolled away, folded or gone, it fades where it is. Focus returns to the control that opened it.

- Scroll or pinch over the picture to zoom around the pointer; the page underneath does not scroll.
- Drag to pan once it is larger than the room it has. A drag never closes it.
- The percentage is the picture's own pixels: 100% is one pixel a point. Zoom runs from the fit to 400%; the buttons step by 1.5×.
- Left and Right step through the pictures of one turn's activity card.
- Esc closes it (in annotate mode it first leaves the note you are typing, then annotate mode).

The open and close follow Settings → Appearance → Motion's spatial spring (the close is a little quicker), and the scrim and the corners move with the picture. With reduced motion it shows and hides at once.

A large picture is never decoded on the UI thread: the viewer draws the worker's larger copy (at most 1600 px a side), or the thumbnail's until it comes.

## Code

- `apps/nano/src/image_zoom.zig`: the rules (where it lands, the spring, zoom, pan, keys).
- `apps/nano/src/view_image_zoom.zig`: the viewer, its controls and keys.
- `apps/nano/src/app_attachment_images.zig`: the image cache; the shown picture is pinned there.

## Tests

From `apps/nano`:

```sh
zig build test -Dtest-filter="image zoom"
zig build test -Dtest-filter="reply images"
zig build test -Dtest-filter="image viewer"
```

The plan is [`docs/test-plans/inline-image-zoom.md`](test-plans/inline-image-zoom.md).

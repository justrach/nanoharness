# Image annotation

Point at parts of an image before asking the agent about it: drop numbered pins on the image and give each one a note.

## Flow

1. Click a picture in the chat (an activity row's picture, a reply's picture or one you sent). It enlarges in place; see [the image viewer](image-preview.md).
2. Choose **Annotate** (the pen) in the viewer's bar. A card of notes opens above the bar, and a click on the picture now drops a pin instead of closing it.
3. Click the picture to drop a numbered pin, up to eight. Its note field opens in the card. Clicking an existing pin edits its note instead of adding another.
4. The × beside a note deletes that pin. **Undo** removes the last pin and **Clear** removes them all.
5. **Send feedback (N)** attaches the image to the chat's composer, adds the notes to the draft (after any text already there) and closes the viewer. Nothing is sent until you send the message.

Esc first leaves the note you are typing in, then annotate mode, then closes the viewer.

The draft gets one line per pin, its position as a percentage of the image's width and height:

```
Image feedback on billing.png:
1. (62%, 18%): Make this the primary button
2. (31%, 44%): (marked area)
```

A pin with no note reads `(marked area)`. Pins are not drawn into the image; the agent gets the original picture and the text.

## Code

- `apps/nano/src/image_annotate.zig`: pin state (add, remove, undo, clear), screen-to-image mapping under zoom, and the feedback text.
- `apps/nano/src/view_image_zoom.zig`: the Annotate control, pins, notes and the feedback handoff.
- `apps/nano/src/app_attachment_images.zig`: the pins' state, and the picture the viewer shows.

## Tests

From `apps/nano`:

```sh
zig build test -Dtest-filter="image annotation"
zig build test -Dtest-filter="Annotate"
```

## Limits

- Pins cannot be moved; delete one and drop another.
- The iOS app does not annotate.

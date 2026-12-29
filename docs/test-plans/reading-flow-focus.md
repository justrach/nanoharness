# Keeping the edit point and revealing attachment actions

Use synthetic chat, diff and attachment data. Keep the unsent composer and the inline comment separate.

| ID | Action | Required result | Layer | Test |
|---|---|---|---|---|
| RF-1 | Move left in a review comment, open Settings, search and exit via Escape or Back | The next characters land at the original insertion point in the review. The composer stays empty. | NanoUI | `reading flow Settings returns to the inline review caret on Escape and Back` |
| RF-2 | Remove a draft while in Settings, then open another and return from Settings with the composer active | The composer takes focus if the target disappeared. A visible draft cannot steal the composer's caret. | NanoUI | `reading flow Settings respects a composer caret alongside a review and drops a stale focus target` |
| RF-3 | Hover over one file, move away, Tab to the removal button and press Enter | Only the hovered or focused tile shows its named button. Geometry stays fixed. Only that file is removed in either theme. | NanoUI | `reading flow attachment removal appears on tile hover or Tab without moving either filename` |
| RF-4 | Hover over the file and return to typing mid-draft after searching Settings | The attachment remains staged. Text is inserted before the period. | Scene | `apps/nano/scenes/reading-flow-settings.json` |

Run the `reading flow` filter and the existing opaque thumbnail hover regression. The scene captures idle, hover and restored states.

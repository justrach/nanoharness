# Review an earlier turn

The earlier **Review** control currently asks for the checkout diff and can show edits made after the selected reply. The test checkout always answers with an unrelated file. All data is synthetic.

| ID | Action | Expected result | Layer | Test |
| --- | --- | --- | --- | --- |
| TR-1 | Review the earlier of two edits to the same path, then the latest | Show only the earlier saved text, omit failed edits and destructive controls, make no checkout request, then restore the live latest-turn view | UI tree | turn review isolates the selected edits and returns to the latest live diff |
| TR-2 | Open a historical edit with line counts only | Show the file and “Diff unavailable” without requesting or displaying checkout content | UI tree | turn review explains unavailable content without substituting the checkout |
| TR-3 | Review while a second reply streams, then change chats and review the same entry IDs | A streaming reply has no Review yet. History belongs to its chat, even with identical file names and IDs | UI tree | turn review while a later turn streams stays scoped to its origin chat |
| TR-4 | Open Review after asking a follow-up question | Show the earlier saved file and both colors in the Changes panel | Scene | scenes/turn-review.json |
| TR-5 | Review a saved edit with a diff reference and line counts | Request the referenced blob only once after the click and show its old and new text without fetching the checkout | UI tree | turn review fetches a saved diff once on demand |
| TR-6 | Return a blob for a different path | Keep the selected file, show “Diff unavailable” and omit the unrelated path and contents | UI tree | turn review rejects a saved diff for a different path |

From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -Dtest-filter="turn review"`, then `../../scripts/heavy-build.sh zig build snap -- scenes/turn-review.json /tmp/turn-review`. The scene saves a normal window and fullscreen before checking the panel. Repeat with a temporary copy using `"dark": true`.

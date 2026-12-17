# Desktop chat feedback

All examples use synthetic transcripts. Exercise the existing classification and
recovery routes through Nano's real transcript, without an engine or an account.
The only specific transport heading below is for a known connection closure.

| Id | The user | Expected result | Layer | Test |
|---|---|---|---|---|
| CF-1 | Reads the connection closure shown in Reading lists | A specific title, original explanation, no irrelevant account or retry action. Unknown errors stay generic. | UI / fallback | `chat feedback: name a closed connection without diagnosing unrelated failures` |
| CF-2 | Reads a long diagnostic in a narrow window in Light and Dark | The medium heading and wrapped explanation share a leading edge, with 13/12 pt type and readable contrast on the card. | UI / geometry | `chat feedback: a narrow notice has a legible text column in both themes` |
| CF-3 | Clicks the outside edge of Copy | One accessible 32 pt target copies the entire explanation and keeps its position. | UI / pointer | `chat feedback: Copy works at its edge and keeps the entire diagnostic` |
| CF-4 | Reads recovery notices after an update or restart | Neutral notices share the card hierarchy and cannot be mistaken for a provider failure. | UI / status | `chat feedback: restart and update keep a neutral hierarchy` |
| CF-5 | Activates Log in or Update key through accessibility | Only the appropriate action is available, clears the wrapped explanation and opens the local Graff account page. | UI / recovery | `chat feedback: a named recovery action opens the correct account settings` |
| CF-6 | Stops a partial response | A nearby icon marks the interrupted state, preserving text without claiming completion or showing a duplicate error. | UI / status | `chat feedback: interrupted replies keep their text and a distinct inline status` |
| CF-7 | Moves between failed, paused and interrupted replies and enters fullscreen | Each chat shows its own state and only applicable actions. | Native scene | `apps/nano/scenes/chat-feedback.json` |
| CF-8 | Opens the signed-out reply at 390 pt with the sidebar closed and 1160 pt with it open in both themes | The single-line title stays within 2 pt of the Copy target's vertical center and the explanation starts within 12 pt of the title. | UI / geometry | `chat feedback: a short sign-in heading stays level with Copy at every width` |
| CF-9 | Receives a direct closure report or a quotation in another error | Only the direct report gets the connection heading. Case variants, similarly named words, empty text and a right-to-left quotation are covered. | Rule | `chat feedback: only a direct closure report gets the connection heading` |
| CF-10 | Reviews a sign-in code and dismisses it in a narrow chat | The 32 pt actions share a line at 1160 pt and stack at 300 pt. Cancel is reachable through accessibility and restores the sign-in offer. | UI / geometry | `chat feedback: the device-code actions stack when narrow and Cancel is reachable` |

Run from `apps/nano` with `../../scripts/heavy-build.sh zig build test -Dtest-filter="chat feedback:"`
and `../../scripts/heavy-build.sh zig build snap -- scenes/chat-feedback.json /tmp/chat-feedback`.

## Before implementation

All six new tests compiled and failed on the existing desktop build. The filter
also ran 15 passing tests. The baseline showed a generic Error title, a 28 pt
offset between the heading and its explanation, a 20 pt Copy target, a 12 pt
restart title, no accessible Log in button and no icon for the interrupted
reply. The native scene saved six frames and failed at step 24 when the
fullscreen reply had no **Connection closed** heading.

## Mutation checks

| Temporary change | Original coverage | Repeat with regression |
|---|---|---|
| Treat any mention of `connection closed` as a closure, including a quotation | Survived | CF-9 caught the misleading heading |
| Keep the device-code actions side by side when the available width is too small | Survived | CF-10 caught Cancel beside the primary action at 300 pt |

Both changes ran separately with the same filter. Two tried, two caught and
none remaining. Each source file matched its initial checksum after restoration.
The first runs also exposed an unrelated mismatch in CF-8. The compact example
now closes the sidebar as the gallery does, keeping the title and spacing checks.
After restoration all 25 tests in the `chat feedback:` filter passed in 20 consecutive runs.

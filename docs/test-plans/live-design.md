# Live HTML poster workflow

These tests use synthetic chats, a scripted workspace file read, the real editor and transcript views, and an injected URL resolver. The live run opened the first poster. The timing tests cover other orders in which the chat list, transcript and send acknowledgment can arrive.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| LD-1 | Sends a new chat's first brief before its chat metadata arrives, or receives an initial snapshot while the write is pending | Wait for local ownership and a successful live write. Open the requested file once. An empty or unresolved snapshot alone opens nothing. | Send and state | `design preview waits for a fresh chat and a live write after the initial snapshot` |
| LD-2 | Leaves a new chat and returns before acknowledgment, waits ten minutes, receives a different turn, or gets remote metadata | Keep the panel closed and never resolve the file. | Refusal | `design preview rejects a late first acknowledgment after leaving the new chat` |
| LD-3 | Clicks Preview in a clean root HTML editor, returns with View source, previews again and asks for an edit | Open the browser in one click. Keep the same editor, browser and viewport and refresh the matching file. A dirty, remote, nested or SVG file must not open the local poster. | UI tree and state | `design preview switches directly from clean HTML source and reuses the browser on edits` |
| LD-4 | Right-clicks a local poster link in the transcript | Keep Open file and Copy file path. Offer Preview for the root HTML file by relative path, absolute path or encoded file URL. Selecting it opens the correct poster. Exclude a remote chat, another folder, traversal and Markdown. | UI tree and refusal | `design preview offers Preview on a project HTML link in the local chat only` |
| LD-5 | Receives a standalone browser completion directive from the assistant | Show its title. Preserve user messages, fenced examples, inline prose and stored transcript text. | UI tree | `design preview renders a standalone assistant browser completion as a caption` |
| LD-6 | Reads a poster reply in a normal window and fullscreen | Show the browser status without directive syntax. | Snap | `scenes/live-design.json` |
| LD-7 | The agent writes the poster and changes its spacing again during one response | Refresh after the second successful edit, preserve mobile width, and ignore repeated frames. | UI tree | `design preview refreshes a second edit in the same response only once` |
| LD-8 | A new chat receives a completed write in its first snapshot after the send acknowledgment | Neither the snapshot nor the next count update opens a browser. | State | `design preview ignores a completed write in a fresh chat snapshot after acknowledgment` |
| LD-9 | The caption title is blank, contains a quote or line break, or uses Arabic text | Reject malformed titles and retain the exact Arabic title. | Rule | `design preview keeps malformed caption text literal and preserves RTL titles` |
| LD-10 | A completed write arrives in the new chat snapshot before the send acknowledgment | A later acknowledgment and count update must still leave the browser closed. | State | `design preview ignores a completed write in a fresh chat snapshot before acknowledgment` |
| LD-11 | Opens Preview from source, asks for a change from 07 to 08, then chooses View source | The same clean editor shows 08 and has no unsaved changes. | UI tree | `design preview shows revised source in the retained editor after a chat edit` |
| LD-12 | An assistant status paragraph and a poster link arrive in one text part | Show the title and following prose, hide the directive, keep the link menu and preserve the original bytes. | UI tree | `design preview captions an assistant status paragraph without losing the following file link` |

Keep [DP-5](design-preview.md) green. A completed historical write in a reset must never open a browser, including on a later count-only frame. DP-12 checks the single error notice for a missing or unreadable file.

Run from `apps/nano`.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter='design preview'
../../scripts/heavy-build.sh zig build snap -- scenes/live-design.json /tmp/live-design
```

On the pre-change desktop tree, the filtered suite reported five failures and 30 passes. LD-1 saw zero URL resolutions instead of one. LD-2 saw one instead of zero. LD-3 still showed Open live preview. LD-4 lacked Preview. LD-5 showed raw directive syntax.

LD-6 failed at step 4 because the window displayed raw directive syntax.

LD-7 initially resolved only one of the two writes. The browser now opens at most once per request. A second write can only refresh the same visible preview.

## Control review

1. Preview opens the rendered file from its source or transcript link. View source returns to the editor.
2. The preview toolbar names the file. Browser activity is a caption from the agent, independent of the state of the app's browser.
3. The source and preview each offer one way to switch to the other. The intermediate launcher is skipped for eligible local HTML.
4. Dirty editors retain the buffer and explain that the user needs to save. Missing files use the existing file notice.
5. Reuse the editor and browser with the same owner. Preserve the selected viewport and zoom. Opening another chat expires the request.
6. User text, code samples, the underlying assistant text, copying and selection remain intact.
7. The existing Markdown renderer handles all ordinary prose, code and math.
8. Only resolved successful writes can initiate a preview. A tool's status title gets a neutral globe, never an inferred success check.
9. Narrow panels use the same View source action as wide panels with the text label in its tooltip.
10. The tests and screenshots use the synthetic Market project.

## Mutation and failure checks

Three temporary changes were tested separately against the first implementation. The existing tests caught one. The new tests caught both survivors on separate reruns. All three changes were reverted.

| Change | Initial result | Evidence |
|---|---|---|
| Rebind the pending send each time its chat is selected | Killed | LD-2 observed one file resolution after leaving and returning. It expected zero. |
| Ignore completed `writeFile` calls when scanning a new chat's reset | Survived | DP-5 starts in an existing chat. LD-8 starts a fresh one and observed an unexpected file resolution on the count update. |
| Accept quotes and line breaks inside a caption title | Survived | LD-5 only tested a valid title inside several message formats. LD-9 rejected the altered parser's acceptance of an embedded quote. |

The expanded suite before the follow-up fixes passed 38 of 41 tests. LD-10 observed one unexpected file resolution after reversing the order of the reset and acknowledgment in LD-8. LD-11 displayed `<h1>07</h1>` when the workspace read would have supplied `<h1>08</h1>`. LD-12 found the title and prose but no accessible link labeled `poster.html`. The live app also displayed the directive above the reply.

## Desktop verification

The combined reply, stale source and reversed acknowledgment tests passed after the follow-up fixes. The link test waits for Markdown's second layout pass
before asking for its hit box. The source text in the transcript stays intact.

In an isolated macOS workspace, the first prompt wrote the orange poster and
opened it in WebKit. The next prompt changed the numerals to cobalt while the
view stayed at 390 px. After switching to source and back, a third prompt
changed only the page background. The live page refreshed in place. Reopening
the existing editor showed the new CSS without a manual reload.

The agent's own browser connection failed during the first turn. Its report
stays visible as a caption. The desktop preview runs independently.

# Test plan: the activity card, the checklist card and inline images

A turn's tool calls, now drawn as one quiet list (DESIGN.md, "The quiet list:
one container, one line per item"):

- **A. Summary line.** A collapsed group is one muted 13 px line after its
  chevron. Its words are `tools.label`'s, unchanged.
- **B. Activity card.** Opened, the calls sit in one bordered card (12 px
  corners, `border` hairline, no fill or shadow) with full-width hairlines
  between rows. Each row is one fixed 38 px line: a muted verb ("Read",
  "Ran", "Edited", "Running subagent"), the object in the primary colour
  (file name, command, or the call's own description), then right-aligned
  metadata (diff counts in the diff colours, "2 files", the passed chip, a
  status word: "Failed" in `danger`, "Stopped" in `muted`), then a chevron.
  Objects are cut (paths and URLs in the middle, the rest at the end), never
  wrapped. No tree rail, elbows, leading icons or dotted wash.
- **C. Thumbnails.** A row about a raster image the transcript may load (the
  reply-picture rule, `view_reply_images.resolve`, jailed by the engine)
  shows a 44 × 28 thumbnail (4 px corners, hairline edge, aspect fill) at its
  right edge, through the shared attachment cache; a large original is never
  decoded on the UI thread. Unloadable: nothing, and nothing moves.
- **D. Checklist card.** A turn's latest todo call is its own bordered card,
  one 28 px line per item, no hairlines: done (filled check, muted text),
  first unfinished (ring, primary text, turning only while the turn runs and
  motion is allowed), later (dashed circle, muted text). Earlier todo calls
  stay rows in their group, whose label counts only what it holds.
- **E. What survives.** Row and group expansion keys and their persistence,
  details opening inside the card under their row, keyboard access (Tab in
  drawn order, Enter or Space toggles, a visible focus edge), the MCP "Open
  app" row and "Tool access" outside the card, the turn's "N files changed ·
  Review" line, compact and expanded modes, the running timer in the status
  slot.
- **G. Inline image preview.** An image row (the thumbnail rule, never
  wider) toggles the picture inside the card under it: scaled down to fit the
  content width, never past 1:1, at most 320 px tall, 6 px corners, hairline
  edge, and a muted tabular caption "1920 × 1080 · 284 KB". Second round:
  when the picture's size is known as it opens, the stage is exactly the
  picture and its caption (no empty band) and nothing moves; only when it
  isn't, it opens at the placeholder height (the smaller of 320 and a 16:9
  box of the content width) and settles once to the picture's height over
  the 140 ms fold (snapping under reduced motion), never moving the text
  above it. Where no off-thread copy of a large original can be made, one
  line says "Can't preview this image here". The thumbnail hides while it is open.
  Clicking the picture or the row's file name opens the file in the side
  pane. An unloadable picture shows one line, "Couldn't load this image:
  <the engine's reason>", and the row still closes.

Rules: `apps/nano/src/activity_card.zig` (new; geometry constants plus
`row`, `truncation`, `status`, `statusWord`, `statusTone`, `thumbnailPath`,
`thumbSource`, `hasInlinePreview`, `previewStageHeight`, `previewFit`,
`previewCaption`, `previewFailure`, `previewStage` and `previewUnavailable` (second round), `itemStates`, `glyph`, `itemLabel`,
`liveTodo`). View: `view_tool_tree.zig` (`group`, `row`, new
`checklistCard`), `view_tool_rows.zig`, `view_transcript.zig` (`partRows`
holding the live todo out of its group, as it holds app calls).

**Shared helpers on another branch.** `fix/file-pane-image-preview` adds
`apps/nano/src/file_preview.zig` with `fitRect`, `caption`, `sizeLabel` and
`classify`. `previewFit` is `fitRect`'s rule in a box of the content width by
`previewStageHeight`, and `previewCaption` is `caption`; once that branch
merges, the implementer calls them rather than keeping copies (the rule
tests here then pin both).

Synthetic data only: chats "Synthetic onboarding" and "Synthetic other" in
`/synthetic`, the 240 × 120 four-colour `reply-image-fixture.png` (548 bytes)
as every picture, a scene engine answering `ReadAttachmentChunk`.

Tests: `apps/nano/src/tests_activity_card.zig` (rules) and
`apps/nano/src/tests_ui_activity_card.zig` (UI tree, failure, state, themes,
performance); both registered in `apps/nano/src/tests.zig`. Every test name
starts with "activity card", so `-Dtest-filter="activity card"` runs them.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AC-R1 | Asks for the row of each tool kind, finished (exec, read, write, edit, patch with and without a path, search, glob, fetch, web search, MCP, unknown, todo, the agent's own controls, reasoning) | Verb and object as listed ("Ran" zig build test, "Read" parser.zig, "Patched" workspace, "Called" synthetic · render, "Updated todos" 1/2 done, "Waiting on" subagent, "Thought process"); object kind path, url, command, prose or none | rule | `activity card rule each tool kind reads as a muted verb and its object` |
| AC-R2 | Asks for an unresolved call's row while its turn runs, and after it ended | "Running", "Reading", "Writing", "Editing", "Searching", "Fetching", "Calling"; past tense once the turn ended | rule | `activity card rule a live call reads in the present tense, a settled one in the past` |
| AC-R3 | An MCP or unknown call carries `input.description` (multi-line, blank) | The description, on one line, is the prose object; a blank one is ignored | rule | `activity card rule a call's own description replaces its raw arguments` |
| AC-R4 | Subagent calls running, cancelled, failed, done, still "running" after the turn; a "Wait for agent" call | "Running subagent" / "Ran subagent" with its task; status running, stopped, failed, none, ended; a wait keeps "Waiting on" and fails as failed | rule | `activity card rule subagents read as running or ran subagent with their task` |
| AC-R5 | Asks for status words and tones; ordinary calls failed, live, unresolved after the turn, passed | "Failed" is danger, every other word muted; failed, running, none, none | rule | `activity card rule status words carry colour only for failure` |
| AC-R6 | Asks how each object kind is cut | Paths and URLs in the middle; commands, prose and none at the end | rule | `activity card rule paths and URLs truncate in the middle, commands and prose at the end` |
| AC-R7 | Asks for the thumbnail path of image reads, writes, SVGs, sources, escapes, encoded paths, file and UNC URLs, no chat folder, a failed or unfinished call, a command naming an image | Only the finished raster image calls resolve, to the reply-picture rule's path | rule | `activity card rule thumbnails only for raster images the transcript may load` |
| AC-R8 | Compares the thumbnail path with `view_reply_images.resolve` over twelve sources | Never non-null where the rule is null; exactly the rule's three | rule, refusal | `activity card rule a thumbnail is never wider than the transcript's image rule` |
| AC-R9 | Asks which bytes to draw: loading, failed, empty, small original, large original with and without a worker preview | none, none, none, original, none until the preview, then preview | rule | `activity card rule a large original waits for its off-thread preview` |
| AC-R10 | Asks the states of checklists (mixed, none done, all done, done out of order, empty) | done; the first unfinished in progress; the rest pending | rule | `activity card rule checklist items: done, the first unfinished in progress, the rest not started` |
| AC-R11 | Asks each item's glyph live / finished / reduced motion, and its name | Ring turns only live with motion; done a filled check, pending a dashed circle, both muted; "Done", "In progress", "Not started" | rule | `activity card rule the in-progress ring turns only while the turn runs and motion is allowed` |
| AC-R12 | Two todo calls, an empty one, none | The latest with items is the live card | rule | `activity card rule only the latest todo of a turn is the live card` |
| AC-R13 | The mixed group's summary | "Ran 2 commands · edited 1 file · read 1 file · searched 1 time · 1 failed", unchanged | rule (guard, passes before and after) | `activity card rule guard the collapsed summary keeps tools.label wording` |
| AC-R13a | A group of a sed refused by the planning gate, a grep that matched nothing and a cat of a missing file, all `isError` (#380) | "Ran 3 commands · 1 blocked · 1 no match · 1 failed"; fails on main, which says "3 failed" | rule | `activity card rule a group summary counts blocked calls and empty searches apart from failures (#380)` |
| AC-R13b | The same calls and a declined write, row by row | Blocked, No match, Failed, Blocked; "Blocked" and "No match" muted, "Failed" danger | rule | `activity card rule a blocked call and an empty search say so in muted words, a failure in danger (#380)` |
| AC-R14 | Looks for the old tree's pieces in the code | No `connectorProgress`, `connectorParts`, `washCell`, `wash_width`, `gutter`, `Result.washed` in tool_rows.zig, no `Row.wash` or `Row.settled_at` in tool_ui_state.zig, no `wash` or `rail` in view_tool_rows.zig (second round) | rule | `activity card rule the tree's rail and result wash are gone from the code` |
| AC-G1 | Image reads with and without output, a source, an escape, an SVG, no chat folder, a failed read | A preview exactly where a thumbnail is | rule, refusal | `activity card rule an inline preview is offered exactly where a thumbnail is` |
| AC-G2 | Fits 960×640, 160×1280, 1280×640, 2400×600, 240×120 at 600 wide and 512×672 at 300 wide; nothing | Stage 320 (168 at 300); 480×320, 40×320, 600×300, 600×150, 240×120 (never enlarged), 128×168; nothing out | rule | `activity card rule the inline preview fits the card, never upscales, caps its height` |
| AC-G3 | Captions and failure lines | "1920 × 1080 · 284 KB", "240 × 120 · 548 bytes", "1 × 1 · 1 byte", "1.2 MB"; "Couldn't load this image: Synthetic resource unavailable", or without a reason | rule | `activity card rule the preview caption and failure line read plainly` |
| AC-G4 | Asks which bytes the inline picture draws: loading, failed, empty, small original with and without a larger copy, large original without and with the worker's larger copy | none, none, none, original, original, none, the larger copy (added by the implementer) | rule | `activity card rule a large original's inline picture waits for the worker's larger copy` |
| AC-G5 | Asks how a middle cut splits 3, 2, 20 and 8 kept characters of a name with a 4-character extension | "vie…" keeps all three at the start; 12 at the start and 8 at the end; ".png" whole at the end of 8 (added by the implementer) | rule | `activity card rule a middle cut keeps the start's first characters and a short extension` |
| AC-G6 | Asks the stage height for known sizes 240×120, 960×640, 2400×600 at 600 wide, 512×672 at 300, a zero size, and an unknown size at 600 and 300 | 120, 320, 150, 168, 0; 320 and 168 (the placeholder); never past the cap (second round) | rule | `activity card rule a known picture's stage is its fitted height, an unknown one's the placeholder` |
| AC-G7 | Asks whether the preview is unavailable: a ready large original with no copy and none coming, one still coming, one with a copy, a small one, a loading one, a refused one | Only the first; "Can't preview this image here" (second round) | rule | `activity card rule a large original with no copy coming says it can't be previewed here` |
| AC-U1 | Opens the mixed group, dark and light | Every row in one card at 12 px in `border`; no card inside it; no fill but the ground, no shadow; five hairlines in `border` across the whole inside | UI tree | `activity card ui an expanded group is one bordered container with hairlines between rows` |
| AC-U2 | Opens it | No vertical rail, no elbow SVG, no wash SVG, no gradient, no shadow; nothing left of any verb | UI tree | `activity card ui no connector rail, elbows, leading icons, wash or other decoration` |
| AC-U3 | Opens it | Six rows, each 36 to 40 px and all equal; 13 px muted verb, primary mono object; every text one line; a target of 32 px or more around each | UI tree | `activity card ui every row is one line 36 to 40 px tall with a 32 px target` |
| AC-U4 | Opens it at 900 and 360 px with a 120-character image name | The row is as tall as a short one; the name is cut with "…" and still ends in ".png" | UI tree | `activity card ui a long image file name stays on one line, cut in the middle` |
| AC-U5 | Opens it | "+8" in `diff_add`, "−3" in `diff_del`, "2 files" muted, all tabular 11 px; "48 passed" on the soft success chip; "Failed" in `danger`; all right of the object on its line; no "1 failed" trail | UI tree | `activity card ui metadata sits at the right: diff counts, file count, passed chip, failure word` |
| AC-U6 | Clicks the failed command, then again | Its error inside the card, under its row, rows below pushed under it; the row keeps its height; closes again | UI tree | `activity card ui expanding a row shows its detail inside the card under that row` |
| AC-U7 | Tabs through the open group, then Enter twice | Each row takes focus once, top to bottom, with a focus edge; Enter opens and closes its detail | UI tree | `activity card ui rows are reached and toggled from the keyboard in visual order` |
| AC-U8 | Opens the group with the picture available, dark and light | One 44 × 28 picture box at the row's right edge (only the chevron after it), cropped not letterboxed, 4 px corners, `border` edge, on the row's centre line, from the attachment cache's tile bytes; one read asked | UI tree | `activity card ui a readable image shows a 44 by 28 thumbnail at the row's right edge` |
| AC-U9 | Opens the group, then the picture arrives | No placeholder; every row, verb and object position identical before and after | UI tree | `activity card ui a late thumbnail moves no text and no row` |
| AC-U10 | A finished turn's checklist, dark and light, nothing opened | One card; item lines 28 px apart; no hairlines; muted / primary / muted text; 14 px glyphs named "Done", "In progress", "Not started" left of their items; only "Not started" dashed | UI tree | `activity card ui a checklist is one card, one line per item, no hairlines, with stated glyphs` |
| AC-U11 | The checklist card while running, running with reduced motion, finished (injected clock) | Frames requested only while running with motion | UI tree | `activity card ui the in-progress ring turns only while the turn runs` |
| AC-U12 | A turn with two todo calls around a command | The second plan's items once, as the live card, below the group "Ran 1 command · updated todos"; opened, the group holds "Updated todos 0/1 done" and not the live plan | UI tree | `activity card ui only the latest todo is the live card, earlier ones fold into the group` |
| AC-U13 | A cancelled and a failed subagent | Each one line in a card: muted "Ran subagent", primary task in the interface face, "Stopped" muted or "Failed" in `danger` | UI tree | `activity card ui a subagent row reads Stopped or Failed on one line` |
| AC-U14 | A live command | "Running zig build test --summary all" with a tabular timer in the status slot; row height kept | UI tree | `activity card ui a running call shows its running state in the status slot` |
| AC-U15 | A finished turn, nothing opened | The summary in `muted` at 13 px, one line, a chevron before it; no card | UI tree | `activity card ui the collapsed summary is one quiet muted line with a chevron` |
| AC-U16 | Opens three file reads (README.md, Cargo.toml, main.rs), dark and light | Each row has its file type's own badge (`file_icons`, untinted identity colours, at most 16 px) on its line, after the verb and within 8 px before the file name; one a row, a row (39 px) apart; no new SVG decode on a redraw (second round; retargeted from the old leading badge) | UI tree | `file tool badges preserve CodeGraff identity colors and reuse their cached SVGs` (tests_ui.zig) |
| AC-P1 | Clicks the image row's verb with the picture loaded, dark and light, then again | Inside the card under the row: the picture at 240 × 120 (1:1), 6 px corners, `border` edge; "240 × 120 · 548 bytes" muted and tabular under it; no thumbnail on the row while open; closing brings the thumbnail back | UI tree | `activity card preview clicking an image row opens the picture inside the card under it` |
| AC-P2 | Clicks the inline picture; separately, the row's file name | The side pane opens on `assets/<name>` | UI tree | `activity card preview the picture and the file name open the file in the side pane` |
| AC-P3 | Tabs to the image row, Enter, then Space | Opens with its caption, then closes | UI tree | `activity card preview Enter and Space on the focused image row toggle it` |
| AC-F1 | The engine refuses the picture (outside the chat's folder and uploads, or missing) | Asked once, not again; no picture, no "Image unavailable", no "Loading image"; the row as tall as the others | failure, refusal | `activity card failure an image the engine refuses leaves no thumbnail and no glyph` |
| AC-F2 | The bytes aren't a picture | Asked once; no picture, no fallback text; the row's height kept | failure | `activity card failure undecodable image bytes leave no thumbnail` |
| AC-F3 | Reads of an allowed PNG, an escape, an SVG and a URL | Only the allowed path is asked for; one picture, on its row | failure, refusal | `activity card failure a path outside the transcript's image rule never asks the engine` |
| AC-F4 | A picture past 256 KiB with no worker copy, then the copy arrives | The original never reaches `ui.image`; no thumbnail; then only the copy is drawn | failure, performance | `activity card failure a large original draws only its off-thread preview` |
| AC-F5 | Opens the preview of a refused picture, then closes the row | One muted line containing "Couldn't load this image" and "Synthetic resource unavailable" under the row; no picture; the row closes again | failure | `activity card preview an unloadable picture says so in one line with the engine's reason` |
| AC-F6a | Opens the image row with the picture already in the cache (its size known) | The stage is the picture's own 120 px and its caption: what follows starts within 12 px of the caption, nothing like the 320 px placeholder, and nothing moves over the next 30 frames (second round) | failure, layout | `activity card preview a picture whose size is known opens at its own height` |
| AC-F6b | Opens the image row while the picture is still loading, then it arrives (with and without reduced motion) | The placeholder's height first; then the stage settles to the picture's height once. The transcript is bottom-anchored, so the card's bottom edge, "Tool access", the subagent row and the answer never move (within 0.5 px); the image row and the rows above it move down together, monotonically, within 14 frames, through at least one in-between position (on the first frame under reduced motion); row, picture and caption keep their order and the same spacing in every frame; no empty band at the end (third round; replaces "moves nothing above it", which assumed a top-anchored column) | failure, layout | `activity card preview a picture arriving late settles once, smoothly, keeping the card's bottom and all below it still` |
| AC-F7 | Opens the preview of a large original while the worker is still making its copy | The original never reaches `ui.image`; neither failure line; the picture's own 240 × 120 box is held (its size is known from the header), not the 320 px placeholder (amended: no row order assumed) | failure, performance | `activity card preview a large original is never decoded for the preview on the UI thread` |
| AC-F8 | Opens the preview of a large original where no copy can be made (no worker on the platform, or it gave up) | After 2 s still one muted line "Can't preview this image here" under the row, no "Loading", no picture, the original never drawn; the file name still opens the side pane (second round) | failure | `activity card preview a large original with no copy coming says it can't be previewed here` |
| AC-S1 | Opens the group and a row; another chat and back; another tab and back; a split, then this pane | The row's detail is open again each time, inside the card; the other chat's group is closed | state | `activity card state group and row expansion survive chats, tabs and panes` |
| AC-S2 | Compact mode: "Worked for 4s", then the group | The same card and rows | state | `activity card state compact mode opens the same card` |
| AC-S3 | A turn with an MCP app call; opens the group; clicks "Tool access" | "Open app" and "Tool access" are below the card, outside it; the access map opens | state | `activity card state the Open app row and Tool access stay outside the card` |
| AC-S4 | Opens the image preview; another chat and back; another tab and back | The preview and its caption are open again; closed in the other chat | state | `activity card preview state an open preview survives chats and tabs` |
| AC-S5 | A finished turn that changed files | "N files changed · Review" once, under the answer, above the composer | state (guard, existing) | `expanded tree results live beside the command, not in a duplicate list` (tests_ui_tool_tree.zig) |
| AC-T1 | Codegraff Dark and Light, then fullscreen | Muted verb, primary object; the same card, rows and row height in fullscreen | UI tree, themes | `activity card themes both Codegraff appearances and fullscreen draw the same card from theme roles` |
| AC-T2 | Scenes, dark, light and fullscreen | Group opened: "Edited", "Patched", "Failed", "48 passed", "2 files", "+8", "−3", "Ran subagent", "Audit synthetic icons", "Stopped", "Tool access", the cut image name; no "Image unavailable" or "Loading image"; the failed row's error; the image row's inline picture with "240 × 120 · 548 bytes" and no "Couldn't load this image" | end to end | `scenes/activity-card-dark.json`, `scenes/activity-card-light.json`, `scenes/activity-card-fullscreen.json` |
| AC-T3 | Scenes, dark and light: a finished turn and a live one, each with a checklist | Both cards' items show unopened; the earlier plan is a row "0/3 done" in its group, the live plan isn't | end to end | `scenes/checklist-card-dark.json`, `scenes/checklist-card-light.json` |
| AC-PF1 | Groups of 50 and 500 commands, opened (best of five frames) | One card in each; the 500-row frame under 25 × the 50-row one (linear is 10 ×) | performance | `activity card perf a 500-row group lays out within a generous ratio of a 50-row one` |
| AC-B1 | Asks the row of resolved exec, read, edit, fetch and MCP calls while their turn still runs | "Ran", "Read", "Edited", "Fetched", "Called"; status none (breaker: kills `now = live`) | rule | `activity card breaker a call that finished while its turn still runs reads in the past tense` |
| AC-B2 | Asks the thumbnail path of an edited and of a patched PNG | The reply-picture rule's path, and an inline preview, as for a read (breaker: kills dropping edit and patch from the rule) | rule | `activity card breaker an edited or patched picture gets a thumbnail like a read one` |
| AC-B3 | The engine's reason has line breaks and tabs, or is only blanks; the line's buffer is too small for a reason with accents | One line, words joined by single spaces; blanks are no reason; a cut line is still valid UTF-8 (breaker; the last fails: `previewFailure` cuts inside a character) | rule, failure | `activity card breaker an engine reason on several lines or only blanks reads as one line` |
| AC-B4 | A large picture whose copy hasn't started (all worker slots busy), one being made, one done | Coming, coming, not coming: only the last says "Can't preview this image here" (breaker: kills `copyPending` = `shrinking`) | rule | `activity card breaker a copy still waiting for a worker slot is coming, a finished one isn't` |
| AC-B5 | The worker's job finishes with a thumbnail and a larger copy; then another after the workers stopped | The image holds both copies and nothing is pending; the late copies are freed, not applied, not leaked | lifetime | `activity card breaker the worker's larger copy reaches the inline picture, and is freed at shutdown` (app_attachment_images.zig) |
| AC-B6 | An undrawn image holds a larger copy over twice the attachment budget | The next reap evicts it (breaker: kills `held` ignoring `large`) | lifetime | `activity card breaker the larger copies count against the cache's budget` (app_attachment_images.zig) |
| AC-B7 | Points at the file name of the image row and of "Read parser.zig" in the open chat | The name's own control (it opens the file) is at least 32 px tall (breaker; fails: it is the 18 px text line) | UI tree | `activity card breaker a file name's own control is a 32 px target` |
| AC-B8 | Every word drawn in the open card (failed row's error, caption), the loading placeholder, "Can't preview this image here", the checklist, dark and light | Each at 4.5:1 or more on its ground, fills composited (breaker guard; lowest is "+8" in Light at 5.0:1) | UI tree, themes | `activity card breaker every word on the cards reads at 4.5 to 1 in Codegraff Dark and Light` |
| AC-B9 | A turn starting with a plan, then a command; opens "Ran 1 command"; a second plan arrives (detailed and compact transcripts) | The same group stays open with the command and "0/1 done" rows; the second plan is the live card (breaker; fails: the group is keyed by its first held part, which changes) | state | `activity card breaker an opened group stays open when a later plan takes the live card` |
| AC-B10 | Opens the group, then the preview, of an 8 KB PNG whose header says 8192 × 8192 | The original never reaches `ui.image` (breaker; fixed: an original is drawn directly only when small in bytes and at most 4096 px on its longer side) | performance, failure | `activity card breaker a small file with enormous pixel dimensions is never decoded on the UI thread` |
| AC-G8 | Asks whether originals small or large in bytes and pixels, of unknown size or empty, draw directly; reads the 8192 × 8192 fixture's header | Only small in both; the fixture needs the worker's copies, which the thumbnail and inline picture then draw, and says it can't be previewed when none comes (added by the implementer) | rule | `activity card rule an original is drawn directly only when small in bytes and in pixels` |
| AC-B10r | A reply picture of the same 8 KB, 8192 × 8192 file, with no copy coming | The original never reaches `ui.image`; "Can't preview this image here" (added by the implementer) | performance, failure | `reply images a small file with enormous pixel dimensions is never decoded on the UI thread` (tests_reply_images.zig) |
| AC-G9 | Reads the pixel size from PNG, GIF, BMP, JPEG and WebP headers, cut headers, zero sizes and non-pictures | The header's size, or nothing (added by the implementer) | rule | `file preview pixelSize: a header's own size, without decoding` (file_preview.zig) |
| AC-B11 | Cuts names with decomposed accents, emoji ZWJ sequences and flags in the middle at widths from 40 to 400 | Both cut points fall between whole characters (breaker; fails: `middleEllipsized` cuts between code points) | UI tree | `activity card breaker a middle cut never splits a letter from its accent or an emoji sequence` |
| AC-B12 | With the preview open, resizes to 320, 2560 and back to 900 px | The row stays 38 px; one picture, never past 240 × 120, inside the card's inset; the caption inside the card (breaker guard) | UI tree | `activity card breaker an open picture stays inside the card at 320 px and in a wide window` |
| AC-B13 | Opens the group in the open chat, where "parser.zig" is a link | Its badge is after the verb and within 8 px before the name (breaker: kills drawing the badge after a linked name) | UI tree | `activity card breaker a file badge sits right before a linked file name too` |
| AC-B14 | In a running turn whose latest plan is all done, opens the earlier plan's row | No frames start: an earlier plan's ring never turns (breaker: kills passing the turn's `live` to it) | UI tree | `activity card breaker an earlier plan opened in its group never turns` |
| AC-B15 | Asks the middle cut's split of 5, 6 and 7 characters with a 4-character extension | 3+2, 4+2, 3+4 (breaker: kills `n >= ext` for `n >= ext + 3`) | rule | `activity card breaker a short middle cut keeps three start characters before the extension` |

## Existing tests amended for the new row

These encoded the old tree's look; each now states the card's rule instead.
None loses what it protects.

| Test (file) | Was | Now |
|---|---|---|
| The three `retention 309 …` tests, `opening an edit preserves …` (tests_ui_tool_tree.zig) | Clicked the chip "Run" / "Edit" | Click the verb "Ran" / "Edited" |
| `desktop issues failed tool keeps red title and expandable error details` (tests_ui_tool_tree.zig) | The chip "Run" in `danger` | Renamed `… says Failed in the danger colour …`: the verb "Ran" muted, "Failed" in `danger` on the same row; the error still expands |
| `agent rows use task labels and leave room for descenders in narrow panes` (tests_ui_tool_tree.zig) | Line height ≥ 20 pt for "Agent" / "Waiting on" | Line box ≥ 1.3 em and the text box not clipped, also for "Ran subagent" / "Running subagent" (the 13 px verb's 18 pt line is enough for descenders) |
| `narrow split tool tree shows target filenames and commands instead of anonymous verbs` (tests_ui_tool_tree.zig) | A 7-character prefix of each target at 160 to 320 pt (the old rows stacked onto two lines below 190 pt) | Rows never stack: the first 3 characters at every width, 7 at 320 pt |
| `desktop issues failed tool chrome has no pill or patterned wash` (tests_desktop_regressions.zig) | Called `view_tool_rows.wash` | No longer calls it, and (second round) no longer asserts `Result.washed()`, so the wash can be deleted; AC-U2 checks no wash is drawn, AC-R14 that its code is gone |
| `scramble preserves unicode ends and separators and reduced motion snaps` (tool_rows.zig) | Also asserted `connectorProgress` and `connectorParts` | Second round: those two lines removed (they only pinned the removed rail); scramble and `rowProgress` checks stay |
| `history is static, live timers survive remount and motion state is bounded` (tool_ui_state.zig) | Also asserted `Row.wash` | Second round: that line removed (it only pinned the removed wash); the rest stays |
| `desktop issues failed tool says Failed in the danger colour …` (tests_ui_tool_tree.zig) | Followed the system appearance | Second round: the appearance is pinned and the test runs in both Dark and Light |
| `access map opens from the footer and shows real call input and output` (tests_ui_tool_tree.zig) | `!hasText("Failed")` anywhere | Second round: no "Failed" inside the access panel (it counts "2× · 1 failed" instead); the transcript's failed row may say "Failed" |
| `file tool badges preserve CodeGraff identity colors and reuse their cached SVGs` (tests_ui.zig) | Three leading badges, 32 pt apart | Second round: AC-U16, a badge beside each file name, a row apart |
| `a linked agent stays visible and opens its transcript without changing the parent` (tests_ui_surfaces.zig) | Clicked 16 pt left of the "Agent" label | Second round: the "Ran subagent" row with its arrow at the right; a click in the row's inset opens it; the rest unchanged |
| `809 expanding Todo in the task tree renders a structured checklist instead of raw JSON` (tests_ui_agent_work.zig) | Opened "Updated todos", then the Todo row | Second round: the checklist card shows the three items unopened with their state names; no "1/3 done" row; still no raw JSON; the live subagent progress assertion stays |
| `activity card ui a long image file name stays on one line, cut in the middle` (tests_ui_activity_card.zig, via `openMixed`) | Clicked the full summary, which a 360 px pane shortens | Second round: `openMixed` clicks the summary where it fits, else opens the group by its key |
| Scenes `checklist-card-dark.json`, `checklist-card-light.json` | Clicked the earlier turn's summary while it was scrolled above the window | Second round: scroll up first |
| `ACP tool output is available …`, `a working chat …` full output test (tests_ui.zig), the tool-link test (tests_link_actions.zig), `a stray subagent ref …` (tests_ui_surfaces.zig) | Clicked the chip "Run" | Click the command text, which opens the row in either design |

## Breaker: mutation pass

65 mutants, one at a time in the worktree, against `-Dtest-filter="activity card"` (and the named filter where a rule lives elsewhere), restored after each: the rule functions in `activity_card.zig` (26), the views in `view_tool_tree.zig` (30), the image cache's reason, `copyPending`, larger copy and budget (6), the middle cut's plan (2) and the live plan held out of its group (1). Mutants that didn't compile (an unused parameter after the change) were rewritten to compile with the same effect.

- Before the breaker's tests: 54 killed, 11 survived. One of those (row height 36 instead of 38) is killed outside the filter by `file tool badges …` (rows 39 px apart), so 10 needed tests.
- Survivors, each now killed by its test: `now = live` (AC-B1); edit and patch dropped from the thumbnail rule (AC-B2); the reason's lines not joined, and its blanks not trimmed (AC-B3); `copyPending` = `shrinking` (AC-B4); the worker's larger copy never applied (AC-B5); `held` ignoring `large` (AC-B6); a linked name's badge after the name (AC-B13); an earlier plan's ring turning with the turn (AC-B14); `n >= ext` for `n >= ext + 3` (AC-B15).
- Equivalent: dropping `settleHeight`'s reduced-motion branch. Under reduced motion `Fold.height` returns the target and `Fold.animating` is false, so no drawn height changes; the mutant only asks for one extra frame.
- After: 64 of 64 non-equivalent mutants killed.

Attack pass defects, each a failing test first: AC-B3 (fixed), AC-B7 (fixed), AC-B9 (fixed), AC-B11 (fixed), AC-B10 (fixed by the implementer: an original drawn directly must be small in pixels as well as bytes, the worker makes copies for a picture large only in pixels, and reply pictures follow the same rule).

## Not covered, and why

- Pixel checks of glyph shapes (the filled check, the ring) are left to the
  scenes' pictures: the UI tree names the state (accessibility label) and the
  dashed edge, not the canvas strokes.
- The worker that makes the large-image copy (`sips`) is not run in tests;
  AC-F4, AC-F7 and AC-F8 stand in for it by setting the cache's
  `shrink_attempted` / `shrinking` flags by hand. AC-F8 stands for the
  non-macOS case on any platform: "tried, done, no copy".
- A restart: expansion keys live in `a.view.groups`, which this change does
  not touch; persistence across restart is whatever it is today.
- Windows and Linux: the tail group auto-opens there (`view_tool_tree.group`);
  AC-U14 opens it only if closed. Not run here.

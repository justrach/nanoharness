# Test plan: the Artifacts pane

A chat's hosted artifacts (`create_artifact`) and Graff's generated pages
(`render_html`) get one tab of their own in the right pane, the Artifacts
tab. It follows the chat live: it opens when something new is made, loads an
updated page in place, and never takes the pane from a tab the person picked.

- **A. Items.** A chat's items are its hosted artifacts (deduplicated by id,
  at the first place, with the latest title, format and visibility) and its
  generated HTML pages, in transcript order. An MCP app's saved result is not
  an item. A page is named by its `<title>`, else its first `<h1>`, else
  "Generated page N".
- **B. Live news.** Only a live frame (not a `reset`, and not the first frame
  a chat is ever read from) can open, switch or refresh the pane. A reset
  only records what exists. The behaviour table (`artifact_viewer.decide`):

  | Event | Pane | Result |
  |---|---|---|
  | new item | closed, or open with none of this chat's tabs active | open the pane on the Artifacts tab, showing it |
  | new item | Artifacts tab active, following | show it |
  | new item | Artifacts tab active, pinned to an older item | stay, mark unseen |
  | new item | another tab active (or Settings over the pane) | keep the tab behind it, mark unseen |
  | shown item updated | Artifacts tab active | load it again, once, after its new frame URL |
  | shown item updated | anything else | mark unseen, load when shown |
  | other item updated | Artifacts tab active, following | show it |
  | other item updated | anything else | mark unseen |

  An update is a changed title, format, visibility or link, or a finished,
  successful `update_artifact` tool call for the item (the doc does not change
  when only the content does).
- **C. Following.** Following is the default. Picking an older item pins the
  pane to it; picking the newest, the pill or the shortcut follows again. A
  refused open (Settings open, the chat not in the focused pane) marks the
  item unseen and loses nothing. Closing the tab is not undone by an update;
  a new item brings it back.
- **D. The pane.** A 38 px header: the item switcher (title, a quiet-list
  popup, newest first, unseen dots), a caption ("HTML · Private", "SVG ·
  Public", "Generated page · On this computer"), Reload, and for hosted items
  Share or Make private, Copy link and Open on web. The web view fills the
  body; without one the body says why ("Opening…", the engine's error, "The
  artifact viewer is available on macOS.").
- **E. The pill and the key.** A pill in the composer footer's trailing group
  names the only item or counts several ("3 artifacts"), carries a dot while
  anything is unseen, and opens the newest. It needs 260 px of footer. The
  shortcut (default Cmd+Opt+A, `showArtifacts`) does the same, or says "This
  chat has no artifacts yet."

## API (the stubs the tests were written against)

`artifact_viewer.zig` (pure): `Item`, `Kind`, `TitleCache.get`, `collect(arena,
gpa, cache, entries, with_updates)`, `extractTitle`, `fallbackTitle`,
`updateTarget`, `hostedSig`, `classify`, `decide`, `pillLabel`, `pillShown`,
`caption`, `formatLabel`. `app_artifact_viewer.zig` (effects):
`onTranscriptFrame`, `showKey`, `showLatest`, `refreshInPlace`,
`frameMinted`, `onShown`, `markSeen`, `items`, `tabIndex`, `currentKey`,
`isFollowing`, `isUnseen`, `anyUnseen`. `app_artifacts.frameReady` delivers a
minted frame URL (the engine's reply, and the tests' stand-in). `Browser.loads`
counts the loads asked of a view, `Browser.loadFrame` asks for one.

## Tests

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AV-1 | Reads a transcript with an artifact, a page, an MCP app result and a second artifact | Three items in order; the app result is left out; formats and visibility read | rule | `artifact viewer: items are hosted artifacts and generated pages in transcript order, MCP apps left out` |
| AV-2 | An artifact id appears twice | One item, at the first place, with the later title and visibility | rule | `artifact viewer: a repeated artifact keeps its first place and its latest metadata` |
| AV-3 | An artifact part carries a bad id | It is no item | rule | `artifact viewer: an artifact part with a bad id is no item` |
| AV-4 | A page has no title; another has an `<h1>` | "Generated page 1" by place among pages; the heading names the other | rule | `artifact viewer: a page with no title is named by its place among the pages` |
| AV-5 | An `update_artifact` call is unfinished, failed, for another artifact, or finished | Only the finished one for this artifact changes its signature; the composer's reading ignores them | rule | `artifact viewer: a finished update call changes the item's signature, an unfinished or failed one does not` |
| AV-6 | Asks which artifact a tool part updated | Only a finished, successful MCP `update_artifact` part answers | rule | `artifact viewer: only a finished MCP update_artifact call names an artifact it updated` |
| AV-7 | A page's html has a title element, a heading, both, or neither | Title first, else heading, else none | rule | `artifact viewer: a page is titled by its title element, else its first heading` |
| AV-8 | The title holds entities, tags, whitespace, quotes, an unclosed element, JSON escapes | Plain text on one line; an unclosed title falls to the heading, else none | rule | `artifact viewer: a page title is plain text on one line` |
| AV-9 | A title of 250 two-byte characters | Cut at 200 characters, valid UTF-8 | rule | `artifact viewer: a page title is cut at 200 characters, not 200 bytes` |
| AV-10 | A title after 70 KiB of page; a 2 MiB page with a title in its head | The late one is not read; the early one is | rule (bound) | `artifact viewer: a page's title is read from its first 64 KiB only` |
| AV-11 | Asks for a page's title twice with different calls | The first answer is kept; a page without one stays without | rule | `artifact viewer: a page's title is read once per view` |
| AV-12 | A frame's item is new, the same, or changed; shown or not | created, nothing, updated_shown, updated_other | rule | `artifact viewer: a frame reads an item as new, updated, or nothing` |
| AV-13 | Every row of the behaviour table | The listed action | rule | `artifact viewer: the behaviour table` |
| AV-14 | One item, several items, none | The title, "N artifacts", nothing | rule | `artifact viewer: the pill names one item and counts several` |
| AV-15 | Footer 259 and 260 px; no items | Hidden below 260 or with none | rule | `artifact viewer: the pill needs an item and a footer wide enough` |
| AV-16 | Hosted private, hosted public, a page | The three captions; the format labels | rule | `artifact viewer: the caption says the format and who can see the item` |
| AV-17 | Reads the shortcut table | `showArtifacts`, Cmd+Opt+A, no other default is the same, and it is bindable (not fixed or reserved) | rule (refusal) | `artifact viewer: the shortcut is bound, and its default avoids every fixed and reserved chord` |
| AV-18 | A reset frame, then the same item live | No tab, pane closed, nothing unseen; the item is listed and is not new live | state | `artifact viewer: a reset frame records the items and opens nothing` |
| AV-19 | A chat's first frame is not a reset | Records only; the next new item is news | state | `artifact viewer: the first frame for a chat only records, even when it is not a reset` |
| AV-20 | A new item, pane closed | Pane open on the Artifacts tab (active), the item shown, following, seen; a browser view with the artifact id and title, no web view | state | `artifact viewer: a new item with the pane closed opens the pane on the Artifacts tab` |
| AV-21 | A third item, following | Same tab, new view, old view retired until the frame ends | state | `artifact viewer: following, a new item replaces the shown one in the same tab` |
| AV-22 | Pinned to an older item, a new one arrives; then the pill | Stays on the older, the new is unseen; the pill follows again and clears it | state | `artifact viewer: pinned to an older item, a new item waits unseen and the tab stays` |
| AV-23 | Picks the newest, an older one, the newest, an unknown key | Following, pinned, following; unknown changes nothing | state | `artifact viewer: picking the newest item resumes following, an older one pins` |
| AV-24 | Another tab is the active one | The pane and tab are unchanged; the Artifacts tab waits behind it, unseen; coming to it clears the mark | state | `artifact viewer: another tab the person picked keeps the pane, the new item waits behind it` |
| AV-25 | The shown item's title and visibility change | Title refreshed, stale frame URL dropped, no load before the new URL, exactly one after | state | `artifact viewer: an update to the shown item loads it once, after its new frame URL` |
| AV-26 | `update_artifact` runs with the same metadata: unfinished, failed, finished | Only the finished call refreshes, once | state | `artifact viewer: a finished update_artifact call refreshes the shown item though its metadata did not change` |
| AV-27 | An update lands while another tab is active | Unseen; nothing loads; showing the tab drops the URL and loads once | state | `artifact viewer: an update while another tab is active waits unseen and loads when the tab comes forward` |
| AV-28 | A reconnect's reset finds the shown item changed | It loads again, once, and is not marked unseen | state | `artifact viewer: a reset that finds the shown item changed loads it again when it is on screen` |
| AV-29 | An item other than the shown one is updated | Shown when following; unseen when pinned | state | `artifact viewer: another item's update is shown when following and waits when pinned` |
| AV-30 | A new item while Settings is open | No tab, pane closed, item unseen; after Settings closes the pill shows it | refusal | `artifact viewer: a refused open keeps the item unseen and loses nothing` |
| AV-31 | Closes the tab; an update; a new item | Update leaves it closed, unseen; the new item reopens it | state | `artifact viewer: closing the tab is not undone by an update, a new item brings it back` |
| AV-32 | Opens a generated page and an MCP app result | The page lands in the Artifacts tab (saved view, `graff-view://` link, its title); the app result keeps its browser tab | state | `artifact viewer: a generated page shows in the Artifacts tab, an MCP app's result stays a browser tab` |
| AV-33 | Switches hosted, page, hosted, page | One tab; each swap retires the old view; the list drains at the frame's end | state | `artifact viewer: switching between a hosted item and a page retires the old view each time` |
| AV-34 | Opens another chat, then returns | The other chat has no tab, items, mark or key of this one; its own tab is separate and named Artifacts; returning keeps this chat's state | state | `artifact viewer: another chat never sees this chat's items, tab or unseen mark` |
| AV-35 | Draws a hosted item | Title, "HTML · Private", Share, the preview label (macOS) | UI tree | `artifact viewer: the header names the item, its format and who can see it` |
| AV-36 | Draws a public item | "SVG · Public", Make private, no Share | UI tree | `artifact viewer: a public item offers to go private and says it is public` |
| AV-37 | Clicks Share with the engine down | "Engine not connected" is drawn; nothing else changes | failure | `artifact viewer: with the engine down, Share says so and changes nothing` |
| AV-38 | Opens an item with the engine down | The pane says "Engine not connected"; the tab exists | failure | `artifact viewer: with the engine down the pane says so and the item stays openable` |
| AV-39 | Draws a generated page | Its title, "Generated page · On this computer", no Share, no engine error | UI tree | `artifact viewer: a generated page's header says it is on this computer and offers no sharing` |
| AV-40 | Opens the switcher, picks the older item | Rows newest first; picking pins and closes the popup | UI tree | `artifact viewer: the switcher lists the chat's items newest first, and picking one pins it` |
| AV-41 | Clicks Open on the chat card | The Artifacts tab, not a browser tab | UI tree | `artifact viewer: the chat card's Open lands in the Artifacts tab` |
| AV-42 | Two items in the chat; clicks the pill | "2 artifacts" shows; the click opens the newest | UI tree | `artifact viewer: the pill counts the chat's items and opens the newest` |
| AV-43 | A 520 px window | No pill | UI tree | `artifact viewer: a narrow footer leaves the pill out` |
| AV-44 | Presses Cmd+Opt+A with and without items | The notice "This chat has no artifacts yet."; else the newest opens | UI tree | `artifact viewer: the shortcut opens the newest item, or says there is none` |
| AV-45 | Opens the empty pane before and after an item exists | "Artifacts" is offered only with an item, and opens it | UI tree | `artifact viewer: the empty pane offers Artifacts only when the chat has items` |
| AV-46 | Reads the tab's title and glyph | "Artifacts", the file glyph | UI tree | `artifact viewer: the tab is titled Artifacts and wears the file glyph` |
| AV-47 | The synthetic scene | Pill, pane header, fullscreen all draw and say what they should | end to end | `zig build snap -- scenes/artifact-viewer.json <out>` (`expect` steps) |

## Existing tests restated, not weakened

- `update_artifact live transcript frame refreshes open artifact tab title and
  invalidates stale frame URL` (`tests_ui_previews.zig`): the tab it seeds is
  now the Artifacts tab the pane itself opens; its two assertions (the open
  tab's title is "Draft v2"; the cached frame URL is gone) are unchanged.
- `historical reset marks artifacts seen without opening; fresh frame url
  check respects expiry` (`app_artifacts.zig`): "seen" is now the pane's
  record of the item; it still opens nothing and loads nothing.
- `only a saved MCP App shows the offline browser notice`
  (`tests_ui_surfaces.zig`): the generated page it opens from its tool row now
  lands in the Artifacts tab, so the line that read the Browser tab's address
  now reads the tab's own caption, "Generated page · On this computer". The
  assertion that the page shows no offline notice, and everything about the
  MCP app's tab, is unchanged.
- `the native Browser delivers input to a saved generated page without an
  engine` (`tests_browser_native.zig`) is unchanged: a page its chat's
  transcript does not list still opens as a browser tab (`openSaved` falls
  back), which is the path that test drives.
- The shortcut table's count (`shortcuts.zig`) is 18 + 9.

## Design rules

Checked against DESIGN.md's "What every control and surface owes the user":
every enabled control does something (Reload, Share, Copy link, Open on web,
the switcher, the pill); labels follow the state (Share becomes Make private;
the caption says Private or Public; the body says why no page shows);
failures name what failed ("Engine not connected"); the pane's state stays
with its chat across chat, tab and pane switches; a window and fullscreen draw
the same pane. The footer pill is 20 px tall like the jump control beside it,
because the footer slot is 24 px and clipped; its width is at least 32 px.

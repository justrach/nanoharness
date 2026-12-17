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
| AV-48 | A second reset (a reconnect) carries a new item | Nothing opens, nothing is marked; the item is listed | state | `artifact viewer: a second reset that brings a new item opens nothing and marks nothing` |
| AV-49 | Chat A has an unseen item; opens chat B and comes back | B shows no mark; A's mark is still there | state | `artifact viewer: an unseen mark stays with its chat` |
| AV-50 | Two chats each show an artifact; one frame URL is minted | Only the tab showing that artifact loads it | state | `artifact viewer: a minted address loads only the tabs that show that artifact` |
| AV-51 | A page is made live in a chat on another computer | It is not opened or marked; an explicit open says it is on another computer | refusal | `artifact viewer: a page made in a chat on another computer is not opened on its own, and says so when asked` |
| AV-52 | Pinned, an item is updated (unseen); the newest is picked; the item updates again | It is shown, and its mark is cleared | state | `artifact viewer: a shown update clears the mark it earned while the pane was pinned` |
| AV-53 | Pinned, the tab is closed, a new item arrives | The tab is back on the new item, following again | state | `artifact viewer: a new item after the tab was closed follows again, whatever the pane was pinned to` |
| AV-54 | An address minted long ago is cached; the item is opened | The expired address is not loaded; the engine is asked, and its absence is said | failure | `artifact viewer: an expired address is asked for again, not loaded` |
| AV-55 | A new item arrives in an archived chat | The pane stays shut; the item waits unseen | refusal | `artifact viewer: an archived chat's new item waits unseen, the pane stays shut` |
| AV-56 | The chat is deleted while its Artifacts tab is open | The tab closes through the retired list, with no leak | attack | `artifact viewer: a chat deleted while its Artifacts tab is open takes the tab with it` |
| AV-57 | An Artifacts tab with no view, for this chat and for another | It draws and names itself; the other chat's is not the active tab | attack | `artifact viewer: an Artifacts tab with no view still draws, and is only its own chat's` |
| AV-58 | The shown item updates while Settings covers the pane | Unseen, nothing loads; drawn again it is seen and loads once | state | `artifact viewer: an update while Settings covers the pane waits, and loads when the pane is drawn again` |
| AV-59 | An `update_artifact` call carries 2 MiB before its id; another has an id that is no id | The first still names its artifact; the second names none | attack (bound) | `artifact viewer: an update call with megabytes of content is still read, an id that is no id is not` |
| AV-60 | A title or heading element has a `>` inside a quoted attribute | The title is the element's text | attack | `artifact viewer: a title element's attributes may hold a closing bracket` |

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

## Mutation result

The breaker mutated `artifact_viewer.zig`, `app_artifact_viewer.zig`,
`app_artifacts.zig` and `app_browser.zig` one change at a time and ran
`zig build test -Dtest-filter="artifact viewer:"` for each, restoring the file
from a copy after every run (`R` rules, `E` effects, `A` frame minting, `B`
browser). 36 of 36 mutants were killed. Mutants that first failed to compile
(an unused variable) were rewritten to keep it used. The first pass left
E10, E11, E12, E13 and E15 alive, and found no test for a `>` inside a quoted
attribute; AV-48 to AV-60 are the tests it added, each shown to fail on its
mutant.

| Mutant | What it changes | Killed by |
|---|---|---|
| A1 | an update keeps the stale address | `a finished update_artifact call refreshes the shown item though its...`, `a reset that finds the shown item changed loads it again when it is...` (+2) |
| A2 | an expired address counts as fresh | `an expired address is asked for again, not loaded` |
| A3 | the engine's error is not kept | `with the engine down the pane says so and the item stays openable` |
| B1 | loadFrame does not count its load | `a finished update_artifact call refreshes the shown item though its...`, `a reset that finds the shown item changed loads it again when it is...` (+2) |
| B2 | a generated page of another pane's chat enters the viewer | equivalent: `isItem` already refuses a key the selected chat does not list |
| E1 | the first frame of a chat acts on a live-looking frame | `the first frame for a chat only records, even when it is not a reset` |
| E2 | a reset frame acts on new items | `a second reset that brings a new item opens nothing and marks nothing` |
| E3 | a closed pane is read as open | `a refused open keeps the item unseen and loses nothing` |
| E4 | the refused-open check is skipped | `a refused open keeps the item unseen and loses nothing` |
| E5 | a reload before the new address | `a finished update_artifact call refreshes the shown item though its...`, `a reset that finds the shown item changed loads it again when it is...` (+2) |
| E6 | an older item does not pin | `a new item after the tab was closed follows again, whatever the pan...`, `a shown update clears the mark it earned while the pane was pinned` (+4) |
| E7 | every item counts as the newest | `a new item after the tab was closed follows again, whatever the pan...`, `a shown update clears the mark it earned while the pane was pinned` (+4) |
| E8 | coming forward leaves the unseen mark | `an update while another tab is active waits unseen and loads when t...` |
| E9 | an update out of sight is not remembered | `an update while another tab is active waits unseen and loads when t...` |
| E10 | any chat's unseen mark lights the pill | `an unseen mark stays with its chat` |
| E11 | a minted address loads into every Artifacts tab | `a minted address loads only the tabs that show that artifact` |
| E12 | a remote chat's pages open on their own | `a page made in a chat on another computer is not opened on its own,...` |
| E13 | a shown update is not seen | `a shown update clears the mark it earned while the pane was pinned` |
| E14 | a following background tab keeps the old item | `another tab the person picked keeps the pane, the new item waits be...` |
| E15 | a new item with the pane closed does not follow again | `a new item after the tab was closed follows again, whatever the pan...` |
| E16 | nothing is ever marked unseen | `a refused open keeps the item unseen and loses nothing`, `an update while another tab is active waits unseen and loads when t...` (+4) |
| E17 | an explicit open does not clear the mark | equivalent: `showTab` runs `onShown`, which clears the same mark |
| R1 | shown update refreshes even when the tab is not on screen | `an update while another tab is active waits unseen and loads when t...`, `closing the tab is not undone by an update, a new item brings it back` (+1) |
| R2 | a pinned pane still switches on a new item | `pinned to an older item, a new item waits unseen and the tab stays`, `the behaviour table` |
| R3 | an unchanged signature still counts as an update | `a finished update_artifact call refreshes the shown item though its...`, `a frame reads an item as new, updated, or nothing` (+5) |
| R4 | no dedupe of a repeated artifact | `a repeated artifact keeps its first place and its latest metadata` |
| R5 | MCP app results count as items | `a generated page shows in the Artifacts tab, an MCP app's result st...`, `items are hosted artifacts and generated pages in transcript order,...` |
| R6 | an unfinished or failed update call counts | `a finished update call changes the item's signature, an unfinished ...`, `a finished update_artifact call refreshes the shown item though its...` (+1) |
| R7 | the pill shows with no items | `a chat deleted while its Artifacts tab is open takes the tab with it`, `a finished update_artifact call refreshes the shown item though its...` (+39) |
| R8 | the pill ignores the count | `a narrow footer leaves the pill out`, `the pill counts the chat's items and opens the newest` (+1) |
| R9 | a page's title is searched past 64 KiB | `a page's title is read from its first 64 KiB only` |
| R10 | the title cap counts bytes | `a page title is cut at 200 characters, not 200 bytes` |
| R11 | &amp; decodes to the wrong character | `a page title is plain text on one line` |
| R12 | the page caption drops where it lives | `a generated page's header says it is on this computer and offers no...`, `the caption says the format and who can see the item` |
| R13 | finished update calls leave the signature | `a finished update call changes the item's signature, an unfinished ...`, `a finished update_artifact call refreshes the shown item though its...` |
| R14 | a closed pane counts as the viewer for a new item | `a new item with the pane closed opens the pane on the Artifacts tab`, `a refused open keeps the item unseen and loses nothing` (+2) |
| R15 | an update reopens a closed pane | `closing the tab is not undone by an update, a new item brings it back`, `the behaviour table` |
| R16 | a closing bracket inside an attribute ends the tag | `a title element's attributes may hold a closing bracket` |

Two mutants are equivalent, not survivors: E17 (an explicit open's own
clearing of the mark is repeated by `showTab` and `onShown`) and B2 (routing a
generated page by the selected chat is already guarded by `isItem`).

## Attack pass

Run against the finished code: a chat deleted while its tab is open (AV-56);
rapid switching between a hosted item and a page (AV-33); an item arriving
while Settings is open (AV-30, AV-58); an expired address (AV-54); a 2 MiB
page and a 2 MiB update call (AV-10, AV-59); titles with tags, entities, JSON
escapes, unclosed markup and quoted brackets (AV-8, AV-60: **one defect found
and fixed**, a `>` inside an attribute cut the title wrong); an invalid
artifact id (AV-3, AV-23, AV-59); two chats with artifacts and chat switches
between them (AV-34, AV-49, AV-50); an Artifacts tab with no view (AV-57).
Read, not run: every use of the native web view is behind
`comptime builtin.os.tag == .macos` (`Browser.loadFrame`, `retire`), so
other platforms compile it out; frames for a chat in a non-focused pane reach
`a.peers`, not the pane, and the pane catches up from the next frame once
that chat is focused.

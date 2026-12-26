# Desktop context usage and local app preview

All prompts, chats and service snapshots are synthetic. The desktop clock supplies elapsed seconds. The preview request belongs to this window and its selected chat and lasts less than 90 seconds. It is never persisted.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CP-1 | Pins the context meter at 47,800 of 200,000, then usage updates | The popover shows 24% used, a Context used breakdown, exact totals and remaining tokens. A second nonzero report shows Recent usage. Zero is a real measurement. Escape dismisses the popover. | UI tree | `context preview shows rounded usage and exact counts` |
| CP-2 | Pins the meter before a usage report, then loses the window limit | The capacity and Usage unavailable appear without an invented percentage, breakdown or free count. No meter remains without a limit. | UI tree | `context preview distinguishes unavailable usage from zero` |
| CP-3 | Opens the usage popover or local preview, with and without reduced motion | Both reveals progress continuously toward their final state and settle immediately with reduced motion. | rule | `context preview reveal respects reduced motion` |
| CP-4 | Writes a standalone request to open, show or preview an app or website | Recognize polite variants, casing, apostrophes and punctuation. Ignore negation, quoted code, links and incidental mentions. | rule | `context preview recognizes explicit requests only` |
| CP-5 | Sends “let's open the app” while a local service is present, then repeats | The original prompt reaches the engine. Only a successful acknowledgment opens the selected chat’s embedded preview, once per URL. | send and UI tree | `context preview accepted send opens one embedded browser beside chat` |
| CP-6 | Sends before the service starts, closes it, then another snapshot arrives | The first local service before expiry opens once. Closing it sticks. | watch and UI tree | `context preview discovers a late service only once` |
| CP-7 | Sends with multiple candidates, remote or nonlocal results, or a discovery error | None open automatically. An explicit new request with one local service still works. | refusal | `context preview refuses unsafe or ambiguous discovery` |
| CP-8 | Sends a negated prompt or gets a failed, withdrawn, remote or wrong-chat reply | Only a fresh accepted local request opens a preview. | failure | `context preview ignores failed and unrelated sends` |
| CP-9 | Waits exactly 90 seconds, disconnects or switches away and back before discovery | Neither stale nor replacement watch results resurrect an old request. A new request works. | state | `context preview expires and cancels pending discovery` |
| CP-10 | Opens the context popover in a synthetic project | The usage breakdown and counts appear. The popover can be dismissed and reopened in fullscreen. | snap | `scenes/context-preview.json` |
| CP-11 | Receives duplicate and changing usage reports, then clears the transcript | Keep the last 24 distinct consecutive readings in order and clear them with the transcript. | rule | `context preview recent series keeps distinct reports in order and clears with a chat` |
| CP-12 | Receives an empty or uneven context breakdown | Areas are proportional to used context, within the chart bounds and disjoint. | rule | `context preview map divides used tokens proportionally without overlaps` |
| CP-13 | Opens the native macOS preview | The WKWebView actually fades and its frame stays fixed. | WebKit | `context preview fades the actual WebKit view without resizing it` |
| CP-14 | Receives a remote or withdrawn acknowledgment with one local service ready | Each reply leaves both the panel and pending browser closed. A new local request opens the service. | refusal | `context preview ignores remote and withdrawn replies with a service already available` |
| CP-15 | Switches away and back before the original acknowledgment arrives | The old reply leaves the new subscription alone. A fresh request opens the preview. | state | `context preview ignores late acknowledgments after returning to the same chat` |
| CP-16 | Includes a 4 KiB suffix, bidirectional text or an embedded NUL in a prompt | Only a standalone request qualifies. | rule | `context preview ignores large and right-to-left additions to a request` |

From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -Dtest-filter="context preview"` and `../../scripts/heavy-build.sh zig build snap -- scenes/context-preview.json /tmp/context-preview`. Repeat the scene with dark mode enabled for visual inspection. The UI tree tests use an open synthetic stream to exercise late service arrival and read the embedded browser state without loading a page.

## Design checks

1. Hover opens the meter, click pins it, and Escape closes it immediately. The existing preview picker still works.
2. The rail uses reported capacity. Tile areas are estimates within the used portion. Cache counts and percentages use the same period.
3. The existing meter and browser tab remain the entry points. A second request reuses the preview.
4. Existing send and WebKit errors remain visible. Multiple services direct the user to the palette.
5. A pending request is temporary and scoped to the selected chat. The usage series lives in its transcript.
6. The normal send path keeps the user's text intact. No change to selection or copying.
7. There is no new Markdown or math rendering.
8. The unknown state has no fabricated counts. The preview responds to acknowledged sends and discovered services.
9. Windowed and fullscreen layouts use the same compact card, with scrolling in short windows.
10. The scenes and hidden WebKit tests use synthetic data.

## Mutation results

On the first implementation, three of four changes failed the original tests. Removing the
remote-send check survived because CP-8 sent a negated prompt before discovery.
That prompt cleared the stray request. CP-14 checks immediately with a service
ready and caught the unexpected pending browser on the rerun. All four changes
are now detected, with zero survivors.

| Temporary change | Result |
|---|---|
| Expire after 90 seconds instead of at 90 seconds | CP-9 failed at the boundary. |
| Return zero progress with reduced motion | CP-3 expected one. |
| Ignore the remote flag in a discovery snapshot | CP-7 saw the panel open. |
| Accept a remote send acknowledgment | CP-8 passed. CP-14 failed on the first reply. |

The extra cases also covered returning to the original chat before an
acknowledgment and malformed or oversized prompts. With the implementation
restored, the 22 filtered tests passed 20 consecutive runs. Run these cases from
`apps/nano` with `../../scripts/heavy-build.sh zig build test -Dtest-filter="context preview ignores"`.

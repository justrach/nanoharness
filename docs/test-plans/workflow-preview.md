# Web preview selections and service suggestions

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| WP-1 | Inspects two elements, hovers each chip and leaves | Both chips sit in the composer. Only the matching page marker highlights, then neither does. | UI tree, marker state | `workflow preview hover links each composer chip to only its own element` |
| WP-2 | Revises two notes, removes the first selection, sends offline and retries connected | Editing keeps the draft. Removing clears that marker and its note. Offline keeps the other selection. Sending includes it once and clears the remaining link. | UI tree, failure, send | `workflow preview edits notes independently and sends only remaining selections` |
| WP-3 | Switches chats, returns and navigates away during Inspect | Only the owning chat sees the links, and a late pick cannot attach to the next page. | State, refusal | `workflow preview chat switch restores links and navigation retires stale picks` |
| WP-4 | Types part of a name or a colon and digits | Name matching ignores case. Port prefixes use the service port. Unrelated addresses and malformed prefixes miss. | Rule | `workflow preview matches a running service name or port prefix` |
| WP-5 | Types in the address bar on an external page, opens a local service and filters again | The list excludes nonlocal and unmatched sites. Opening uses the discovered URL. A removed service disappears without navigation. | UI tree, refusal | `workflow preview address offers only matching live local services from any page` |
| WP-6 | Uses Inspect twice on the phone layout and edits a note | The numbered chips and draft remain visible through a fullscreen change. | Scene | `workflow-preview.json`, `workflow-preview-dark.json` |
| WP-7 | Picks a synthetic loopback button in WebKit, paints it alongside a selector containing quotes, then clears | The numbered highlight matches the button's live geometry, a missing target stays hidden, and clearing removes the layer. | Native | `preview source: the native DOM inspector rejects saved views and captures a clicked element on loopback` |
| WP-8 | Sends a draft with an element note and receives a rejected run reply | The pending run hides its outline. Rejection restores all draft bytes, the matching chip and editable note. | Failure, send | `workflow preview rejected send restores both draft and editable link` |
| WP-9 | Picks an element and removes it from a draft with indented Hebrew text and trailing blank lines | The original draft returns byte for byte. | UI tree, state | `workflow preview removing an element restores indented draft bytes` |
| WP-10 | Reloads while picking a second element and receives the old page's callback | The draft keeps the first selection as text. No new passage, chips or markers appear. | UI tree, refusal | `workflow preview reload retires picks before the next page callback` |

Run from `apps/nano` on macOS with synthetic callbacks and no network.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="workflow preview"
../../scripts/heavy-build.sh zig build snap -- scenes/workflow-preview.json /tmp/preview-light
../../scripts/heavy-build.sh zig build snap -- scenes/workflow-preview-dark.json /tmp/preview-dark
```

The tester delivers WebKit's pick callback and checks the requested marker state. Confirm the actual outline over a local synthetic page separately. Re-run the existing annotation capture and preview source tests to check screenshot staging and source navigation.

## Breaker results

Two mutations tried, two killed, none surviving.

| Mutation | Tests that caught it |
|---|---|
| Hovering one chip highlights every marker | WP-1 |
| Filtering by port requires all digits | WP-4 and WP-5 |

Two separate failures reproduced before the fixes. WP-9 lost the original indentation and trailing blank lines when the chip was removed. WP-10 appended a second element from the previous page after Reload.

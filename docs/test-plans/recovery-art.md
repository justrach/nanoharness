# Desktop recovery illustrations

Use the synthetic chats from `tests_ui_reauth.zig`. Keep sign-in, clipboard
and account actions native. Decorative art must work without a network.

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| RA-1 | Move from a lost connection to a rejected key, restart, update and back in both themes | Three distinct small pictures have independent atlas entries. Returning restores the original picture. An update uses the restart picture. The title, message and Copy remain legible. | UI tree | `recovery art: connection, key and restart have distinct pictures across chat changes` |
| RA-2 | Open a sign-in offer at 1160 and 390 pt, then widen it again | One key illustration at full width. Compact mode can use a glyph. Copy and the native sign-in button stay clear and Copy returns the diagnostic. | UI and pointer | `recovery art: sign-in controls stay clear of the illustration through resize` |
| RA-3 | Switch between synthetic chats and enter fullscreen | Compare the illustrations and recovery actions in Codegraff Light and Dark with the sidebar docked and hidden. | Scene | `apps/nano/scenes/chat-feedback.json` |
| RA-4 | Open the ChatGPT sign-in offer and copy its details | A single Reconnect ChatGPT heading, computer name, account help and action suffice. Copy still returns the original diagnostic. | UI and pointer | `the reconnect card: Offer, a start with no engine, Starting and Cancel, Waiting and its poll` |
| RA-5 | Receive a custom sign-in diagnostic | Keep the full explanation visible and copyable even if it starts with the standard message. | UI and pointer | `the reconnect card: a specific provider explanation remains visible and copyable` |

Run each gate separately from `apps/nano`. The existing chat feedback and reconnect tests cover routing, status and cancellation.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="recovery art:"
../../scripts/heavy-build.sh zig build test -Dtest-filter="the reconnect card:"
../../scripts/heavy-build.sh zig build snap -- scenes/chat-feedback.json /tmp/recovery-art
```

## Baseline

Both filtered builds compiled before implementation. RA-1 and RA-2 failed
with missing illustrations (16 passed, 2 failed). RA-4 found the redundant
ChatGPT sign-in required heading (18 passed, 1 failed). RA-5 passed and
guards the existing behavior for a more specific diagnostic.

## Breaker results

One mutation tried, one detected, zero surviving. In an isolated source
copy, mapping the connection notice to the key illustration made RA-1
fail on the image cache key. The restored source matched the original.

An extended RA-2 probe resized the synthetic sign-in chat through 1160,
300, 339, 348, 390, 435, 479 and 1160 pt. At every width up to 390 pt,
clicking Copy returned the original diagnostic. The illustration or
compact glyph left the account action clear. All 22 focused checks passed
on 20 consecutive runs, including the offline and device-code flows.

In 300 × 790 pt native captures the compact sign-in offer kept Copy and
Continue with ChatGPT visible in Light and Dark. Appending Arabic,
Chinese and an emoji to the original message, or appending 96 unbroken
Greek letters, wrapped the provider text above the action. These checks
used the desktop renderer before the separate font change.

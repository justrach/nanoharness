# Ready screen shortcut hints

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| RS-1 | Finishes the notification question with the desktop shortcuts at their defaults | No hints appear on the question; Ready lists Command palette, New chat, and Split chat right once each below both starter prompts. Each is paired with its platform's default keys | UI tree | `Ready shortcut hints show the three platform defaults underneath both starter prompts` |
| RS-2 | Changes the New chat and Split chat right shortcuts in the settings store while Ready is open, then goes back and returns | Both action names display the corresponding new keys immediately and on return. The old bindings disappear and Command palette keeps its fixed key | UI tree, state | `Ready shortcut hints follow both live remaps and keep the fixed command palette key` |
| RS-3 | Clears New chat while Split chat right is remapped, then clears Split chat right | New chat shows the fixed fallback (⌘N on macOS, Ctrl+N elsewhere). Split chat right keeps its remap until it is cleared, then keeps its action name without a key badge | UI tree, unbound state | `Ready shortcut hints show the New chat fallback and remove stale keys when bindings are cleared` |
| RS-4 | Finishes the notification question, reviews Ready, selects a starter, and continues | The hints are visible on Ready, and the existing starter still arrives in the composer | Snap scene | `apps/nano/scenes/onboarding-shortcut-hints.json` |
| RS-5 | Assigns a New chat chord with the minus key, finishes setup, and presses it | Ready includes the minus in the badge, and the chord opens a new chat tab in the workspace | UI tree, dispatch | `Ready shortcut hints include the minus key in a remap that opens a new chat` |
| RS-6 | Has Cmd/Ctrl+N saved for Split chat right and clears the New chat binding | Cmd/Ctrl+N opens a new chat tab without splitting. Ready shows that key for New chat and draws the Split chat right action name without a key badge | UI tree, dispatch | `Ready shortcut hints omit a Split chat right chord that dispatches to New chat` |
| RS-7 | Scrolls a minimum-size window to the hints, then switches to a fullscreen layout | All three labels and badges fit in the visible window in both layouts, including a remap with several modifiers | UI tree, layout | `Ready shortcut hints stay readable in a narrow window and fullscreen` |
| RS-8 | Formats a shortcut with the minus key on macOS, Windows, or Linux | The keycap includes the literal minus after the modifiers | Rule | `key-caps preserve a literal minus on every desktop platform` |

The existing shortcut registry, settings store, and platform badge formatter provide the rules for defaults, remaps, and key names. Their shared rule tests stay in `shortcuts.zig` and `tests_ui_menu_craft.zig`.

Run the focused UI-tree tests and the synthetic scene from `apps/nano`.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="Ready shortcut hints"
../../scripts/heavy-build.sh zig build test -Dtest-filter="key-caps"
../../scripts/heavy-build.sh zig build snap -- scenes/onboarding-shortcut-hints.json /tmp/ready-hints
```

Use either value of `dark` for Codegraff Light and Dark. To capture fullscreen, toggle fullscreen in Settings › Agents before clicking **Replay setup** and continuing to Ready. The scene saves the Ready frame before checking the shortcut labels so the same steps capture the before state.

## Mutation results

| Mutation | Result |
|---|---|
| Always use the default New chat binding | Killed by RS-2 and RS-3 |
| Swap the New chat and Split chat right action labels | Killed by RS-1, RS-2 and RS-3 |
| Hide the hints on Ready | Killed by RS-1, RS-2 and RS-3 |
| Remove the New chat fallback | Killed by RS-3 |
| Draw a placeholder key badge for an unbound action | Survived the original assertions. Killed by RS-3 after checking the entire unbound hint group for extra text |

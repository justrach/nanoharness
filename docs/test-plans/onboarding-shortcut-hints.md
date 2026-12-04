# Ready screen shortcut hints

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| RS-1 | Finishes the notification question with the desktop shortcuts at their defaults | No hints appear on the question; Ready lists Command palette, New chat, and Split chat right once each below both starter prompts. Each is paired with its platform's default keys | UI tree | `Ready shortcut hints show the three platform defaults underneath both starter prompts` |
| RS-2 | Changes the New chat and Split chat right shortcuts in the settings store while Ready is open, then goes back and returns | Both action names display the corresponding new keys immediately and on return. The old bindings disappear and Command palette keeps its fixed key | UI tree, state | `Ready shortcut hints follow both live remaps and keep the fixed command palette key` |
| RS-3 | Clears New chat while Split chat right is remapped, then clears Split chat right | New chat shows the fixed fallback (⌘N on macOS, Ctrl+N elsewhere). Split chat right keeps its remap until it is cleared, then keeps its action name without a key badge | UI tree, unbound state | `Ready shortcut hints show the New chat fallback and remove stale keys when bindings are cleared` |
| RS-4 | Finishes the notification question, reviews Ready, selects a starter, and continues | The hints are visible on Ready, and the existing starter still arrives in the composer | Snap scene | `apps/nano/scenes/onboarding-shortcut-hints.json` |

The existing shortcut registry, settings store, and platform badge formatter provide the rules for defaults, remaps, and key names. Their shared rule tests stay in `shortcuts.zig` and `tests_ui_menu_craft.zig`.

Run the focused UI-tree tests and the synthetic scene from `apps/nano`.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="Ready shortcut hints"
../../scripts/heavy-build.sh zig build snap -- scenes/onboarding-shortcut-hints.json /tmp/ready-hints
```

Use either value of `dark` for Codegraff Light and Dark. To capture fullscreen, toggle fullscreen in Settings › Agents before clicking **Replay setup** and continuing to Ready. The scene saves the Ready frame before checking the shortcut labels so the same steps capture the before state.

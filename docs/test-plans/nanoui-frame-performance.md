# Desktop renderer and switch motion

Exercise the vendored nanoui package with the real desktop view, synthetic
content and a simulated clock. Keep the three app motion schemes and the
existing path for app-owned command buffers.

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| NF-1 | Draw repeated plain, glass and grouped frames | Eligible devices use Metal 4 for plain frames. Glass falls back and releases cached inputs. All pixels match the reference queue, including alpha. | GPU | `harness render selects Metal 4 for plain frames, falls back for glass and matches original pixels` |
| NF-2 | Hold every slot with unsubmitted commands, take a snapshot, then commit | The snapshot completes before submission and matches a later readback. | GPU | `encodeInto refuses a target it can't draw and a ring the app never let go` |
| NF-3 | Change shaping inputs, text, ink and seed separately | Only ink can change without changing the layout key. | Text | `harness render text layout keys distinguish shaping inputs, text and seed` |
| NF-4 | Reverse a moving switch in Standard, Expressive and Crisp | The thumb widens around the original spring center, stays inside its 32 × 18 track and settles. | UI tree | `kit switch motion stretches around the spatial spring through a reversal` |
| NF-5 | Enable Reduce Motion during the transition | The thumb reaches its target immediately, returns to 14 points and requests no more frames. | UI tree | `kit switch motion removes stretch immediately when Reduce Motion turns on` |
| NF-6 | Split, edit and close a synthetic chat | Both builds keep identical chat, split, draft and empty-pane pixels. Check the greeting the blank session actually renders. | Desktop | `scenes/split-loaded-chat.json` |
| NF-7 | Reuse a ring slot with an extra quad after a gradient and emoji | Stop addresses follow each change in instance count. Pixels match the original queue. | GPU | `harness render updates gradient address when a ring slot sees a new instance count` |
| NF-8 | Select different weights, widths and scoped font families | Font keys have no padding. The layout and font keys agree on the scoped-family marker. | Text | `harness render font keys have no padding and retain the full weight range` and `harness render scoped font eviction uses the same marker for fonts and layouts` |
| NF-9 | Turn off Task completed in Notifications | The middle frames show the stretch. Both end states match the original switch. | Desktop | `scenes/notification-switch.json` |

## Reproduction

Run the commands below from `apps/nano`. For the motion captures, also
set `dark` to true in a copy of the scene. Repeat both appearances at
1480 × 960 with `{"fullScreen": true}` as the first step. The filmstrips
show the switch at rest, two and three frames after the click and settled.
For the split comparison use an opaque copy of the scene.

```sh
out=$(mktemp -d)
../../scripts/heavy-build.sh zig build snap -- scenes/notification-switch.json "$out/switch"
../../scripts/heavy-build.sh zig build test -Dtest-filter="kit switch motion"
(
    cd nanoui
    MTL_DEBUG_LAYER=1 ../../../scripts/heavy-build.sh zig build test-harness-render
    ../../../scripts/heavy-build.sh zig build test-harness-render -Dportable=true
    ../../../scripts/heavy-build.sh zig build test-scroll-fade
)
```

Run the compiled renderer test binary directly with `NANOUI_METAL4=0`
to avoid a cached test run. On unmodified `03f30052`, the NF-1 and NF-7
probes report `MissingMetal4Renderer`. Both switch tests fail on the
constant-width thumb. The old NF-6 caption expected a sidebar tooltip
instead of the empty-session prompt.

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

## Mutation checks

The renderer and switch test binaries each passed 20 consecutive runs on
macOS. Each of the following mutations was applied separately, detected and
reverted. All three were killed, with no survivors.

| Mutation | Detected by | Evidence |
|---|---|---|
| Keep a stale gradient offset when the input buffers are reused | NF-7 | The first pixel mismatch was at byte 2448. |
| Wait on queue drain but retain the old inputs | NF-1 | A slot still held a non-null input after glass fallback. |
| Subtract one third of the stretch from the left inset | NF-4 | The thumb center missed the expected spring position by 0.50 points. |

## Streaming replay

The comparison uses `03f30052` with just the profiler changes as the baseline.
The reference checkout leaves the new Metal 4 frame counter at zero.
Each round compares main, the updated build with the original queue forced
and the updated build with automatic selection. The order rotates through
all six permutations of these three configurations.
Each surface has six runs of each configuration on an Apple M4 Pro with
Zig 0.17.0 ReleaseFast. Each cell is the median of six run averages
in microseconds per frame. The sum is calculated within each run first.

| Surface | Build | UI build | Encode | Build + encode | GPU |
|---|---|---:|---:|---:|---:|
| Frosted | Main | 516.27 | 26.27 | 542.77 | 942.71 |
| Frosted | PR, original Metal | 514.97 | 27.40 | 542.09 | 947.97 |
| Frosted | PR, Metal 4 | 508.98 | 26.44 | 535.42 | 939.94 |
| Opaque | Main | 530.62 | 27.91 | 558.36 | 442.20 |
| Opaque | PR, original Metal | 518.42 | 27.06 | 545.65 | 439.72 |
| Opaque | PR, Metal 4 | 519.55 | 27.51 | 547.06 | 437.34 |

The automatic path's CPU-side build and encode median was 1.4% lower
on frosted chat and 2.0% lower on opaque chat. The ranges overlap and
the original queue on the PR was marginally faster on opaque chat.
These measurements cover a synthetic transcript at 1320 × 880 points
at 2×. They exclude transcript ingestion, GPU waits and presentation.
The GPU column uses command timestamps. They do not measure screen
refresh rate or energy use.

All 36 replays processed 885 updates and 2,600,395 instances. All automatic
runs used Metal 4 for all 885 draws. The final PNG was byte-identical in
all 18 runs per surface. The frosted palette uses transparency in this
scene. Actual multi-pass glass still requires the original queue.

From `apps/nano`, run the following for each surface. Change `frosted` to
`opaque` for the second run. Omit `NANO_PROFILE_FIXED` to watch the idle
period at the end of real-time replay.

```sh
out=$(mktemp -d)
mkdir -p "$out/home" "$out/data"
python3 bench/make_replay.py > "$out/replay.json"
../../scripts/heavy-build.sh zig build profile-build -Doptimize=ReleaseFast -j2 --prefix "$out/build"
(
    export HOME="$out/home" HARNESS_DATA_DIR="$out/data" HARNESS_IPC_PORT=27996
    export NANO_PROFILE_FIXED=1 HARNESS_NANO_SURFACE=frosted
    unset NANOUI_METAL4
    "$out/build/bin/harness-nano-profile" "$out/replay.json" "$out/auto"
    NANOUI_METAL4=0 "$out/build/bin/harness-nano-profile" "$out/replay.json" "$out/original"
    cmp "$out/auto/complete.png" "$out/original/complete.png"
    cat "$out"/*/nano-stats.json
)
```

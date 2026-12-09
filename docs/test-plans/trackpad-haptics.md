# Trackpad haptics: a click when a drag lands

The request: when something dragged snaps into place, the trackpad clicks, as
it does in native Mac apps. The click comes once per landing, never on every
frame. It never plays for clicks, hovers, scrolling or drags with nothing to
land on. A setting turns it off. The iOS app gets the same rule for its own
drags.

The rule is nanoui's `haptics.Detents`, `Steps` and `Zones`
(justrach/nanoui#461), vendored in `apps/nano/nanoui/src/basics/`. The app's
numbers and per-drag state are in `apps/nano/src/haptic_drags.zig`. The cases
both clients share are in `apps/parity/vectors/haptic-landings.json`.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| HP-1 | Drags a split divider from 40% toward the half | One alignment click as it comes within 3%. The divider stays on 50% while within 4%; leaving past that and reaching ⅔ clicks again | rule | `haptic divider: entering a third or the half clicks once and sits on it` |
| HP-2 | Drags a divider to its minimum, wobbles, leaves, comes back, goes to the other end | One generic click per arrival; a wobble within the band is quiet | rule | `haptic divider: its clamp is an end that clicks once, generic, not a stop` |
| HP-3 | Presses a divider already on the half, then moves it by keys or a double-click | Nothing plays | rule | `haptic divider: keys, a double-click and a drag's first frame never click` |
| HP-4 | Drags, lets go, presses again | The new drag's first frame is not a landing | rule | `haptic divider: a new press forgets the last drag` |
| HP-5 | Drags the conversation width slider through its 16-pt steps to 560 and 1200, then uses VoiceOver | One generic click at each end, none for the steps or VoiceOver | rule | `haptic width: the slider's ends click once each, its steps never` |
| HP-6 | Drags a session over "Open to the right", along its edge, onto "Open below", then off | One alignment per target. Within 6 pt of the edge counts as still on it | rule | `haptic split targets: entering one clicks once; its edge holds; the other clicks` |
| HP-7 | Hovers on the line between two pin slots | The slot shown stays put until the pointer is 4 pt inside the next one | rule | `haptic sidebar slots: held within the band, taken once the pointer is clearly in another` |
| HP-8 | Drags across pin slots and sections | One level-change tick per new slot: not for the first, not while resting, not for input that isn't a drag | rule | `haptic sidebar slots: a level change per new slot, not the first, not while resting` |
| HP-9 | Plays with the setting on, then off | It is logged under test, never sent to the trackpad; nothing plays while off | rule | `haptic play: logged under test, nothing when the setting is off` |
| HP-10 | Runs every case in the shared vector | Each frame's click and position match, the same file `ParityTests` runs on iOS | vector | `haptic-landings.json: every case, frame by frame, against nanoui's rule` |
| HP-11 | Drags a real split's divider away from the half and back | One alignment. The pill reads "50% · 50%" while it is near; release leaves exactly 50% | UI tree | `haptic: dragging a split's divider onto the half clicks once, sits there, and stays there on release` |
| HP-12 | Drags a real divider far past its end | One generic click | UI tree | `haptic: a divider dragged to its end clicks once, generic; past it, nothing more` |
| HP-13 | Turns Haptic feedback off, then drags a divider through stops and to its end | Nothing plays | UI tree, state | `haptic: with Haptic feedback off, a divider landing plays nothing` |
| HP-14 | Drags a sidebar session over both split targets | One alignment per target, none while moving inside one | UI tree | `haptic: a session dragged onto a split target clicks once per target, not while moving inside it` |
| HP-15 | Drags a session from Sessions into the pins, below a pin, then back | Three ticks; none at the start | UI tree | `haptic: a session dragged into the pins ticks once per slot it takes` |
| HP-16 | Clicks a session row, hovers the divider, drags a row and lets go nowhere | Nothing plays | refusal | `haptic: a click, a hover and a drag that lands nowhere play nothing` |
| HP-17 | Opens Settings › Appearance › Motion on a Mac | "Haptic feedback" is there and on. A click turns it off and on, saved as `hapticsEnabled` | UI tree, state | `haptic setting: Motion offers Haptic feedback on the Mac, on by default; a click turns it off and on` |
| HP-18 | Opens the same page where nothing could play it (Windows, Linux) | No row promises it | UI tree | `haptic setting: no Haptic feedback row where nothing could play it` |
| HP-19 | Drags the real width slider through its steps to its end and past, then clicks the other end | One generic click; a click is no landing | UI tree | `haptic width: dragging the conversation width to its end clicks once; the steps on the way don't` |
| HP-20 | Opens Settings › Appearance in Light and Dark, windowed and fullscreen | The Motion card shows the switch | snap | `scenes/haptics-setting.json` |
| HP-21 | Drags a divider to just short of either end (breaker) | Nothing plays; only the clamp itself clicks | rule | `haptic divider: near its end is not at its end; only the clamp clicks` |
| HP-22 | Ends a divider or session drag on a target, then presses again on another (breaker) | The new press's first frame doesn't click for the old drag's target | rule | `haptic: a new press starting where another target is doesn't click for the last drag's` |
| HP-23 | Ends a width drag at one end, then starts a new one at the other (breaker) | No click | rule | `haptic width: a new drag starting at the other end doesn't click for the last one` |
| HP-24 | Plays from an offscreen scene (`zig build snap`) with the setting on, then off (breaker) | Logged while on, nothing while off; never sent to the hardware | rule | `haptic fire: an offscreen scene logs only what the setting allows` |
| HP-25 | Drags a divider onto the half, then 3.6% away (past release-snapping's 3%, within the 4% hold), and lets go (breaker) | The pill reads 50% · 50% and the divider stays at exactly 50% | UI tree | `haptic: let go within the band but past the radius, the divider stays on the stop it showed` |
| HP-26 | Drags a divider onto a third, lets go, presses ⌃⌘=, presses the divider again (breaker) | No click for the old drag's stop | UI tree | `haptic: a new divider press doesn't click for where the last drag ended` |
| HP-27 | Drags a session into the pins and lets go just past the first pin's middle, within the band (breaker) | It lands before that pin, where the held slot showed | UI tree | `haptic: a session let go just past a pin's middle drops where the held slot showed` |
| HP-28 | Drags a session onto "Open to the right", then 3 pt outside its edge, and lets go (breaker) | The split opens: the target held | UI tree | `haptic: a session let go a few points outside a split target it was on opens there` |

The iOS app's rows (HP-I1 to HP-I21) are in the pull request. Its runner for
the shared vector is `ParityTests.testHapticLandingsMatchTheSharedVector`.

Not testable here: whether the trackpad physically clicks. The tests stop at
the call into nanoui. nanoui's own tests check that the running macOS has
`NSHapticFeedbackManager`, its performer and the perform method, and that the
iOS Simulator's UIKit has the generators.

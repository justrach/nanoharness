# Finding Computer Use in a Graff conversation

The new route opens the existing Mac controls. Opening it must never arm a turn, trigger a permission request, or replace a draft.

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| CD-1 | Click the far side of the Computer Use row in Zen, Developer or Design, then press Escape. | One named sidebar button opens the controls. The selected chat, follow-up and grants survive both transitions. | Native UI | `cua discovery: the sidebar opens local Graff settings and preserves a follow-up` |
| CD-2 | Switch between a remote chat, another harness, an unknown device and local and remote drafts. | The entry follows the local Graff context only. | Native UI, refusal | `cua discovery: the sidebar follows the selected computer and the draft` |
| CD-3 | Open the controls from a conversation in a window, fullscreen or at 390 points wide. Click the switch. | The whole row fits above optional capture and external access. The description names the one-turn limit, multiple actions across apps, and any Graff chat. Only the turn grant is armed. | Native UI, state | `cua discovery: one-turn clicking and typing is visible before optional capture and other clients` |
| CD-4 | Open the controls from a synthetic reading-list chat with an unsent follow-up, then return. | The click-and-type label, scope and connection test appear before granting access. Returning restores the chat. | Scene | `apps/nano/scenes/computer-use-discovery.json` |
| CD-5 | Arm input or stop Computer Use while a local draft or chat is open. | The named sidebar route stays. The starter and idle composer shortcut disappear when the status chip takes their place. | Native UI | `cua onboarding: only idle local Graff offers a starter`, `cua onboarding: stopped chip reveals Resume and blocks the example`, `cua session shortcut: active and stopped controls take its place` |
| CD-6 | Search Settings for “Allow clicking and typing” or “click and type”. | Both searches lead directly to Computer Use without granting input or replacing the draft. | Native UI | `cua onboarding: search takes the user directly to the controls` |
| CD-7 | Use ⌘B twice while composing and repeat on an idle draft. | A single shortcut moves between the docked sidebar and chat. The draft and host stay unchanged. | Native UI | `cua discovery: Cmd+B moves the idle shortcut between sidebar and composer`, `cua onboarding: only idle local Graff offers a starter` |

The existing Computer Use tests still exercise refusal of simulated grants, Stop and Resume, permission polling, connection checks and the compact composer. Their switch and next-step copy follows the new label.

Run from `apps/nano` with made-up data only.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="cua discovery"
../../scripts/heavy-build.sh zig build test -Dtest-filter="cua "
../../scripts/heavy-build.sh zig build snap -- scenes/computer-use-discovery.json /tmp/nano-cua-discovery
```

## Control review

| DESIGN.md rule | How to verify |
|---|---|
| 1. Function | Use the entire sidebar row, including its chevron. CD-1 opens the existing controls. CD-3 arms only the one-turn switch. |
| 2. Truthful wording | CD-2 hides local controls for remote, unknown and non-Graff targets. CD-3 keeps the one-turn limit and cross-app scope visible with the switch. |
| 3. One action | With the sidebar visible, use its single Computer Use entry. With it hidden, use the draft starter or composer shortcut. Active status and emergency Stop remain available independently. |
| 4. Helpful failures | The destination retains the connection test, macOS permission guidance and the message explaining why a simulated click was ignored. |
| 5. State | CD-1 and CD-4 preserve the selected chat and unsent follow-up when leaving Settings. |
| 6. Native text | The new row is a named, focusable button. The draft editor and transcript selection paths are unchanged. |
| 7. Markdown and math | The labels use plain text. Message rendering is unchanged. |
| 8. Honest status | CD-3 and CD-5 distinguish a one-turn grant from ongoing input. Opening Settings does not arm a turn. |
| 9. Window and fullscreen | Compare CD-4 in Light and Dark, then use CD-1 with the sidebar docked in fullscreen. CD-3 additionally checks a 390-point window. |
| 10. Evidence | The reading-list scene, test chat and permission probes are synthetic. |

## Breaker results

The unmodified Computer Use suite passed 74 of 74 checks. A temporary
change to `localGraffSession` accepted any two known device IDs without
checking that they matched. CD-2 caught the sidebar button appearing in a
remote Graff chat. The other 19 focused checks passed. The original file
was restored and its SHA-256 verified before releasing the build queue.

The resize check used CD-4 with a draft containing emoji, accented Latin
text, Chinese and Arabic. With Settings open, the window changed from
760 × 480 to 390 × 684, back to 760 × 480, then to 960 × 684 and
1440 × 960, ending at 390 × 684. Both themes kept the one-turn switch,
its full scope and the connection test above the optional permissions.
Input stayed off. Escape returned to the original chat with the exact draft.

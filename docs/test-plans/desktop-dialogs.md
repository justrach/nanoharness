# Desktop dialogs

These tests use the native NanoUI view, a synthetic project and in-memory settings.

| Id | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| DD-1 | Start a task group, narrow the window to 320 points, then cancel | The panel keeps 12-point outer gutters. Both buttons fit and have at least 32-point targets. Cancel leaves the group list unchanged. | UI tree | `desktop dialog task group fits a narrow window and both actions remain reachable` |
| DD-2 | Show a long error at 320 points, correct the name and press Return | The message wraps above the actions. The named field keeps focus and Return saves the new group. | UI tree | `desktop dialog task error wraps above the actions and Return saves the corrected name` |
| DD-3 | Start renaming a project, then press Escape | The focused field has a visible edge and an accessible name. Escape closes the dialog. | UI tree | `desktop dialog project rename gives the focused field a name and Escape cancels` |
| DD-4 | Focus the primary button from the keyboard | The edge contrasts with the button by at least 3 to 1. | UI tree | `desktop dialog a focused primary action has a contrasting keyboard edge` |
| DD-5 | Focus Archive it in the first close dialog and press Return | The focused action takes precedence over the default close action. | UI and preferences | `desktop dialog Return respects the focused close choice` |
| DD-6 | Submit a blank group name and type a valid one | The validation warning clears. Edits stay in the form until submitted. | UI and preferences | `desktop dialog editing a rejected group name clears validation without saving` |
| DD-7 | Navigate the appearance picker in a 190-point-high window | The picker scrolls to reveal Reset as the cursor reaches it. | UI tree | `desktop dialog a short project picker reveals Reset for keyboard navigation` |
| DD-8 | Open Drafts with an empty or multiline composer in a wide or narrow window | The popover leaves a gap above the entire composer and maintains the draft. | UI tree | `workflow composer Drafts popup clears the entire writing surface` |

DD-1 through DD-3 and DD-8 reproduced on the original desktop code at `ffc71d1f`. The first visual revision failed DD-4 through DD-7. The appearance, snooze, group, narrow dialog and fullscreen states can be replayed in `apps/nano/scenes/workflow-dialogs.json`. The Drafts and guide fixtures are `workflow-composer.json` and `whats-new.json`.

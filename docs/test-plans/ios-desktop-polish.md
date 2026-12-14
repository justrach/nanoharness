# Desktop artwork and session controls on iOS

Use the app-hosted `DesktopPolishTests` and `NanosansFontTests` suites. Run
`DesktopPolishUITests` on a simulator with demo data. The UI suite saves its
screenshots in the test result for comparing the original and updated layouts.
Use an iPhone in portrait and an iPad in a wide window. Check both Codegraff
Light and Dark. The illustrations are decorative and should stay silent in
VoiceOver.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IP-1 | Loads the nine images named in `apps/nano/src/art` from the installed iOS app | Each image decodes, preserves its original dimensions and alpha, and has distinct content | Bundle | `testDesktopArtworkShipsAtNativeResolution` |
| IP-2 | Opens the six setup steps with `-setup-flow -setup-step 0` through `5` | The primary action remains visible and tappable on every step. Inspect the crane, fox, bridge, bell, key and boat in sequence | UI and screenshots | `testEverySetupStepKeepsItsPrimaryActionInReach` |
| IP-3 | Opens Home with no computer, then with an agent ready and no sessions | Copy and Share are available for setup. A ready user sees how to start a session. Inspect the welcome illustration and check that it leaves the instructions readable | UI and screenshots | `testWelcomeDistinguishesComputerSetupFromFirstChat` |
| IP-4 | Sees a closed connection, a provider problem, or incidental words about connections | A dropped response says “Connection closed”. A provider problem retains its label. Unrelated failures keep the generic heading | View model | `testRecoveryHeadingsPreserveProviderAndPlainErrorMeaning` |
| IP-5 | Opens the synthetic `chat:chat-tabs` transcript with `-errors` | Both provider headings and their two device hints remain available. Inspect wrapping and alignment of the recovery cards | UI and screenshot | `testRecoveryCardsKeepProviderGuidance` |
| IP-6 | Reads interface and terminal text | Bundled Nanosans uses desktop version 0.0.4 and Mono stays on 0.0.3 | Bundle | `testBundledNanosansAndNanosansMonoMatchDesktopVersions` |
| IP-7 | Opens a live terminal, then sees it exit without a code, by signal, successfully, or with status 17 | Input controls are available while live. An exited session reports only the known outcome and hides input controls | View model | `testTerminalAfterExitShowsRealStatusAndHidesInput` |
| IP-8 | Opens a session from Home and moves to the next one using the header | The current position updates in place. Going back once returns to the list. The retired switcher stays hidden | Existing UI regression | `SessionSwitcherUITests.testHeaderArrowsJumpBetweenSessionsInPlace` |
| IP-9 | Steps through setup, then opens a blank session | Each step maps to its own named picture in order. The plane belongs to the empty state | View model | `testSetupStepsUseTheirOwnDesktopIllustrations` |
| IP-10 | Reads the same diagnostic on a phone and desktop | Both apps recognize direct closure reports and reject incidental mentions, including a quoted diagnostic and right-to-left text | Shared `run-errors.json` cases | `ParityTests.testRunErrorsReadTheSameAsTheDesktop`, `run errors: the shared parity vector` |
| IP-11 | Opens five demo terminals, types `exit`, taps the output, switches tabs and closes the fifth | The active tab stays in reach. Exit dismisses the keyboard and leaves Copy available. A live tab restores the controls | UI and screenshots | `TerminalTabsUITests.testExitedTabKeepsOutputAndReleasesKeyboard` |

Check the terminal in the demo app as well. After exit, copying output should
still work and tapping the terminal should leave the keyboard dismissed.
For the visual review, check that no illustration clips a title, pushes the
primary action below the safe area, or displays an opaque rectangle.

## Mutation results

The breaker extracted the Swift rules and corresponding assertions into a
temporary Swift program, leaving app sources untouched during simulator
testing. Each variant ran 20 times. The unchanged rules passed all 20 runs.
One of 19 mutations initially survived. The new shared case
`Log entry missing: Connection closed` catches matching the phrase anywhere
in a diagnostic. All 19 mutations failed on every repeat after that addition.

| Area | Changes exercised separately | Killed |
|---|---|---|
| Artwork | Swap effort and autonomy, substitute the ready picture, rename the plane | 3/3 |
| Terminal | Reverse the input gate or exit guard, invent code zero, drop a signal with or without a code, show an empty signal | 6/6 |
| Card heading | Ignore the notice gate, typed provider or provider problem | 3/3 |
| Connection reports | Accept any suffix, omit a separator, drop the passive form or colon, ignore case folding, shorten the prefix, accept an embedded mention | 7/7 |

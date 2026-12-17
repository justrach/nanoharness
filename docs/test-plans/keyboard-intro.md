# iOS keyboard introduction: test plan

`HarnessTests/KeyboardNudgeKindTests.swift` uses synthetic booleans and timestamps: zero means not seen, and `1` stands for prior use with no recency requirement. No device settings, shared defaults, permissions, or clock are read.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| KI-1 | Has never enabled or used the keyboard, including with app microphone permission already granted | Show the introduction | Rule | `testNewcomerSeesIntroduction` |
| KI-2 | Has enabled the keyboard without a recorded use and still needs Full Access or microphone permission (or both) | Show the existing setup prompt | Rule | `testEnabledKeyboardWithMissingPermissionsResumesSetup` |
| KI-3 | Used the keyboard before but has since disabled it, even if both permissions remain | Show the existing setup prompt, not the introduction | Rule | `testPreviouslyUsedButDisabledKeyboardResumesSetup` |
| KI-4 | Opens a demo or has already dismissed the nudge, before or after starting setup | Show neither card | Rule | `testDemoAndDismissalHideBothCardKinds` |
| KI-5 | Has enabled the keyboard, with observed Full Access and microphone permission | Show neither card, regardless of whether a usage timestamp was recorded; speech preparation does not gate this Home card | Rule | `testFullyConfiguredKeyboardHidesNudgeEvenWithoutUsageHistory` |

## Automated test results

- Before the fix, KI-1 failed: the rule returned `resumeSetup` instead of showing the introduction.
- After the fix, all five rule tests passed.
- KI-3 killed the `lastSeenAt >= 0` mutant.

## Manual integration checks — pending

- Verify that the Home screen shows at most one card, as selected by the rule, and that the introduction's **Try the keyboard** and the existing **Finish Setup** both open `KeyboardSetupSheet` through `model.showKeyboardSetup`.
- Verify that dismissal uses the shared `kb.setupNudgeDismissed.v1` key and persists across relaunch.
- In an isolated simulator, check the SwiftUI/Metal animation (static with Reduce Motion), VoiceOver, and fit in Light and Dark on a regular iPhone and the Duo's cover and unfolded layouts.
- Capture before/after screenshots with synthetic data.

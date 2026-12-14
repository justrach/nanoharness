# Nanosans in desktop Harness

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| NF-1 | Build without any installed Nano fonts | The app embeds a distinct font for each regular, medium, semibold and bold face, upright and italic, in both families. | Bundle | `Nanosans: both families ship all four weights with their own italics` |
| NF-2 | Open a synthetic chat in Light and Dark at 12, 16 and 20 pt | The UI selects Nanosans and code selects Nanosans Mono. Zoom follows the chosen size. Narrow and wide letters occupy different widths in the UI and equal cells in code. | UI | `Nanosans: interface and code stay distinct across themes and text sizes` |

From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -Dtest-filter="Nanosans:"`.

Before implementation the filtered suite compiled and ran. NF-1 failed because the bundle lacked the faces. NF-2 got the macOS system default for the UI family. The remaining 16 tests passed.

## Breaker results

Setting the code family to proportional Nanosans in an isolated source copy
failed NF-2. All 28 combined font and sidebar checks passed on 20 consecutive
runs of the unmodified build. Synthetic Light and Dark captures at 1× and 2×
showed `Il1 O0` and punctuation in prose and inline code, alongside Vietnamese,
Cyrillic, Japanese, Arabic and emoji.

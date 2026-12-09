# Test plan: Nanosans 0.0.3 and Nanosans Mono

Nanosans 0.0.3 (looser kerning, wider word space, serifed capital I) and the
new Nanosans Mono come from `justrach/nanofont` at commit `8117a5cc1`. Each
platform states one role table (role to family, monospace and tabular
figures): `theme.face` on the desktop, `Theme.face(_:)` on iOS.

| Role | Desktop | iOS and Watch | Landing |
|---|---|---|---|
| Interface text | Nanosans, or the person's Interface font choice (Geist, System) | Nanosans | Nanosans (`--sans`) |
| Code, terminal, diffs, tool output, inline code | Nanosans Mono (`TextStyle.mono`) | Nanosans Mono (`Theme.mono`, `Theme.monoUI`) | Nanosans Mono (`--mono`) |
| Numbers that change or line up | Nanosans, `tnum` (`TextStyle.tabular`) | Nanosans, `monospacedDigit()` (`Theme.numeric`, `WatchTheme.numeric`) | unchanged |
| Math | STIX Two Math (native math engine) | Unicode text in the surrounding face | none |

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| `NM-1` | Reads the name table of every bundled `Nanosans-*` and `NanosansMono-*` face on the desktop | All 16 are present by PostScript name and read `Version 0.0.3`; no `GeistMono-*` face is bundled; `Geist-Regular` still is | fonts | `font: bundled Nanosans and Nanosans Mono are version 0.0.3, Geist Mono is gone` (fails on `main`) |
| `NM-2` | Calls `theme.ui(false)` and `theme.ui(true)` | `mono_font == "Nanosans Mono"` | rule | `font: Nanosans Mono is the default face for code and terminal text` (fails on `main`) |
| `NM-3` | Calls `theme.face` for each role and `theme.roleStyle` on a style | Interface is Nanosans; code is Nanosans Mono with `mono`; numeric is the interface family with `tabular` and never `mono`; math is STIX Two Math; `theme.ui` reads both families from the table; `roleStyle` sets only `mono` and `tabular` | rule | `font: one role table decides interface, code, numeric and math faces` (does not compile on `main`) |
| `NM-4` | Resolves `mono` text at Regular, Medium, SemiBold and Bold, upright and italic, and measures an 80-character mixed row at 12 px | Every style resolves to `Nanosans Mono`; the row is 576 px (0.6 em a character), and ten `i` are as wide as ten `M`, so terminal output, diffs and code line up | fonts / layout | `font: Nanosans Mono resolves every weight and italic, 0.6 em to a character` (fails on `main`) |
| `NM-5` | Measures `1111` and `0000` in Nanosans at 13 px, with and without `tabular` | Proportional by default (a 1 is narrower), equal widths with `tabular`, and the face stays Nanosans: nanoui applies `tnum`, so numbers are not faked with mono | fonts | `font: interface numbers that change use Nanosans tabular figures` (passes on `main`: evidence that `tnum` works) |
| `NM-6` | Opens Settings → Appearance | The caption under Typography reads "Code and terminal use Nanosans Mono.", taken from the role table | UI tree | `interface font picker renders accessible Nanosans, Geist, and System choices`; `appearance: Typography is the page's first section and holds the font, size and width` (both fail on `main`) |
| `NM-7` | Asks iOS for `Theme.monoUI` and `Theme.sansUI` | `NanosansMono-Regular`, family `Nanosans Mono`; `fontSansName == "Nanosans"` | iOS unit | `NanosansFontTests.testDefaultInterfaceFamilyIsNanosansAndMonoIsNanosansMono` |
| `NM-8` | Calls iOS `Theme.face` for each role | Same table as the desktop, less math | iOS unit | `NanosansFontTests.testRoleTableSetsInterfaceCodeAndNumbers` |
| `NM-9` | Reads `kCTFontVersionNameKey` of bundled faces on iOS and looks for `GeistMono-Regular` | `Version 0.0.3`; Geist Mono is not bundled | iOS unit | `NanosansFontTests.testBundledNanosansAndNanosansMonoAreVersion003` |
| `NM-10` | Resolves `Theme.monoUI` at each weight and the four italic PostScript names | Each is its own `NanosansMono-*` cut in family `Nanosans Mono`; italics carry the italic trait | iOS unit | `NanosansFontTests.testMonoResolvesEveryBundledNanosansMonoCut` |
| `NM-11` | Builds `TerminalMetrics` and measures `W` and `i` at 10, 12.5 and 15 pt | Both are 0.6 em; the grid cell is that advance rounded up (8 pt at 12.5); regular and bold are `NanosansMono-Regular` and `NanosansMono-Bold` | iOS unit | `NanosansFontTests.testTerminalCellIsTheMonoAdvance` |
| `NM-12` | Renders every role at once: sidebar, prose with bold and italic, inline code, a code block, a diff block, tool rows, the "Worked for 17m 31s" line and the turn's diff stats; and Settings → Appearance | Window and fullscreen, Codegraff Light and Dark | end to end | `scenes/type-roles.json`, `type-roles-light.json`, `type-roles-settings.json`, `type-roles-settings-light.json` |

## Decided by looking

- **Serifed capital I.** Nanosans 0.0.3 draws the capital I with serifs by
  default; `ss05` restores the plain I. Rendered at the sidebar's 15 px, the
  transcript's 15 px body and its bold headings, in Light and Dark, the serifed
  I reads cleanly and separates `Il1`; it stays the default and `ss05` is not
  applied.
- **`case`.** Nanosans's `case` feature only substitutes three combining
  overlay marks (U+0335, U+0337, U+0338). None of the desktop's all-caps labels
  ("PROJECT ACTIONS", "WHAT'S NEW", "REASONING"…) holds one, so `case` would
  change nothing and is not applied; nanoui exposes only `tnum`.

## Known gap

Nanosans Mono covers Latin, box drawing and block elements but not Cyrillic,
Greek, or most arrows and math operators that Geist Mono had. Those characters
fall back to the system's monospaced face.

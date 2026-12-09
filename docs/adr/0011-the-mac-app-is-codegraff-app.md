# ADR 0011: The Mac app is CodeGraff.app; the updater tarball keeps Harness.app

- Status: Accepted
- Date: 2026-12-07

## Context

The shipped app has been called CodeGraff since #359, but its bundle folder
stayed `Harness.app`, so Finder, Launchpad and Spotlight still showed Harness.

The in-app updaters already installed (0.2.262, 0.2.266, 0.2.267) run the
on-disk `harness update`. It downloads `harness-<v>-macos-arm64-app.tar.gz`,
stages only a top-level `Harness.app` (or `Harnesser.app`) holding
`Contents/MacOS/harness-nano`, and swaps it in under the installed bundle's
own path. After the swap the old app reads the version at that same path and
relaunches it. A tarball holding `CodeGraff.app` would fail every one of them
("app tarball ... did not contain Harness.app"), and no old updater can ever
produce a bundle named anything but what is installed.

## Decision

- The DMG ships `CodeGraff.app`. The updater tarball keeps the same signed,
  stapled bundle as `Harness.app`, under the same asset name.
  `scripts/check_update_feed.py` fails a release whose tarball holds anything
  but one top-level `Harness.app` with `harness-nano`, bundle ID
  `harness.codegraff.app` and CFBundleExecutable `harness-nano`. No waiver
  applies. `release.yml` and the candidate and stable scripts check both
  layouts.
- On its first launch, the app renames an installed `Harness.app` to
  `CodeGraff.app` and relaunches once (`apps/nano/src/bundle_rename.zig`).
  Only a production bundle (`harness.codegraff.app`) named `Harness.app` in a
  folder named `Applications` qualifies. Nothing may be at `CodeGraff.app`:
  an occupant there, whatever its bundle ID, is never renamed onto or touched,
  and the app stays `Harness.app`. The rename is no-replace
  (`renamex_np(RENAME_EXCL)`). A marker (`bundle-rename-v1` in the data
  folder) is written before the rename, so it is tried once and can't loop.
  `HARNESS_NO_BUNDLE_RENAME` opts out. Scripted launches (any arguments)
  are skipped, and the relaunch carries the launch route, `HOME`, data
  folder and engine port over. `harness update` never renames: an old app may
  be waiting to read the version at the old path.
- A hidden `Harness.app -> CodeGraff.app` link stays for Dock tiles, login
  items, scripts, and anything else that kept the old path. The engine
  LaunchAgent and the `~/.local/bin/harness` link move to the new path.
- Updates after the rename swap in place under `CodeGraff.app`. Bundles moved
  aside under either name (`.Harness.app.old-*`, `.CodeGraff.app.old-*`) are
  cleaned up.
- Unchanged: the bundle ID, CFBundleExecutable, `~/.harness`, the `harness`
  CLI, `HARNESS_*`, preferences, URL scheme and update feeds. TCC grants
  follow the bundle ID and signature, not the path.

## Consequences

Every updater in the wild keeps working, and installs end up as
`CodeGraff.app` one launch after updating. On case-insensitive APFS,
`CodeGraff.app` is the same path as the separate codegraff desktop app's
`Codegraff.app`; where that app is installed, this one stays `Harness.app`.
The tarball's inner folder name can only change once no supported updater
needs it.

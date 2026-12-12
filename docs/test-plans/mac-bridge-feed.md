# Stable macOS bridge feed

Every stable version offers two distinct updater archives. Shipped clients
use the unsuffixed archive, which must support macOS 12.0. Bridge-aware clients
on macOS 15+ can use the `-min15` archive at their next update; clients on
macOS 12–14 or on an unknown OS version keep using the bridge. The default DMG
remains the macOS 15.0 build.

| Id | Caller | Then | Layer | Test |
|---|---|---|---|---|
| MBF-1 | Enumerates stable assets for one release version | Both updater archive names appear with the same version | Release manifest contract | `test_every_platform_the_updaters_download_is_a_release_asset` |
| MBF-2 | Checks a signed feed with both archive names and distinct matching digests | Feed passes without errors or warnings | Feed gate | `test_good_feed_passes` |
| MBF-3 | Checks a signed feed omitting either of the two updater archives | Feed rejects the missing manifest entry, naming the omitted archive | Feed gate, refusal | `test_missing_macos_update_asset_fails` |
| MBF-4 | Checks a signed feed with the same archive bytes under both names, without local layout validation | Feed rejects the identical digests, identifying both archives | Feed gate, refusal | `test_identical_macos_update_archives_fail` |
| MBF-5 | Checks a well-formed local app archive whose plist declares `15.0` using the default validator | Native layout passes | Tarball layout | `test_harness_app_layout_passes` |
| MBF-6 | Checks a well-formed local app archive whose plist declares `12.0` with `minimum="12.0"` | Bridge layout passes | Tarball layout | `test_legacy_archive_accepts_macos_12` |
| MBF-7 | Checks a bridge archive as native, or a native archive as bridge | The validator reports `LSMinimumSystemVersion` | Tarball layout, refusal | `test_archive_rejects_the_other_tracks_minimum` |
| MBF-8 | Checks an archive with no `LSMinimumSystemVersion` as either variant | The validator reports the missing key | Tarball layout, refusal | `test_archive_rejects_missing_minimum` |

Run from the repo root:

```sh
python3 -B -m unittest discover -s scripts -p 'test_check_update_feed.py' -v
python3 -B -m unittest discover -s scripts -p 'test_stable_macos_release.py' -v
```

## Breaker mutation results

The unmodified feed suite passed all 26 tests. Each mutation was applied
individually to `scripts/check_update_feed.py`, tested with
`python3 -B scripts/test_check_update_feed.py`, then reversed exactly:

- Removing the identical bridge/native digest rejection was killed by
  `test_identical_macos_update_archives_fail` (one failure).
- Removing the plist minimum-version check was killed by
  `test_archive_rejects_the_other_tracks_minimum` and
  `test_archive_rejects_missing_minimum` (four failing subtests).

These offline tests use temporary synthetic tarballs and a test signing key.
They preserve coverage for the existing bundle layout, CLI update messages,
signature and hash checks, and base release/development plist floors. They do
not verify executable deployment targets, signing or installation of an actual
bundle, OS-based selection by the updater, or candidate releases.

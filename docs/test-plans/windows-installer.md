# Windows installer and Settings updates

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| WI-1 | Packages the desktop app | The versioned EXE is built from a setup recipe, distinct from the CLI launcher | Build | `test_package_builds_setup_instead_of_renaming_the_launcher` |
| WI-2 | Installs as the current user | The app goes to the single folder Settings can update, with uninstall files outside it | Rule | `test_per_user_install_matches_settings_update_path` |
| WI-3 | Publishes a release | Both stable downloads are copies of their versioned artifacts before manifest signing | Release | `test_stable_installer_and_zip_aliases_precede_manifest` |
| WI-4 | Runs a Windows package or release job | Each runs the installer test before upload | CI | `test_native_setup_smoke_runs_before_upload` |
| WI-5 | Runs only the downloaded EXE on a fresh Windows runner | The package hashes match, the Start menu launches the installed app, all four binaries and the official feed are present, and Windows has a per-user uninstall entry | Native | `test-windows-installer.ps1` |
| WI-6 | Replaces the entire install with the updater ZIP and uninstalls | The shortcut still resolves, the layout and feed still match, and uninstall removes binaries, shortcut and registration | Native | `test-windows-installer.ps1` |
| WI-7 | Checks the application listed by Windows | Setup names CodeGraff, uses the staged package and supports uninstall | Rule | `test_codegraff_setup_uses_staged_payload_and_can_be_uninstalled` |
| WI-8 | Opens CodeGraff after setup or from Start | Both use the launcher with a working directory outside the replaceable folder. Silent setup skips launch | Rule | `test_shortcut_and_finish_launch_without_locking_the_app_folder` |
| WI-9 | Reviews a release candidate | The job saves the verified installer for a separate clean Windows check | CI | `test_release_candidate_retains_the_tested_setup` |
| WI-10 | Installs twice, swaps the ZIP, then uninstalls | One registration remains after repair. Unrelated synthetic files survive repair and uninstall. The icon and licenses match both payloads, and the launcher fits the updater's 32 MiB limit | Native | `test-windows-installer.ps1` |
| WI-11 | Opens the launcher from a directory containing spaces and Japanese characters | It locates the sibling desktop program and returns its successful exit code | Native | `test-windows-installer.ps1` |

Run `python3 -B scripts/test_windows_installer.py` on any host. Only a fresh
GitHub-hosted Windows runner may run `./scripts/test-windows-installer.ps1 -PortablePath <staging-directory>`.
The smoke test uses local build artifacts. It simulates the updater's directory
swap without fetching a release, opening a chat, or changing update verification.

The Windows attack pass reproduced WI-11 with the published 0.2.281 launcher.
Even with a working stand-in named `harness-nano.exe` beside it, the launcher
exited with code 1 in `CodeGraff 日本語`. The native smoke test checks this
path with the newly installed launcher and discards the stand-in's output.

## Mutation results

The portable suite caught 15 of 15 changes and passed 20 consecutive runs.
Each change was injected separately into the source read by the tests, leaving
the uncommitted packaging files intact. These are checks of the build rules.
The Windows jobs exercise the compiled installer separately.

| Mutations | Initially caught | Caught after additions |
|---|---:|---:|
| Replace the download with the launcher, require elevation, change the install root, reuse the previous folder, move uninstall files inside the app | 5 | 5 |
| Remove the EXE alias or omit the smoke test from either Windows job | 3 | 3 |
| Restore legacy branding, disable uninstall, use the wrong staging folder | 0 | 3 |
| Lock the app folder as the working directory, open the app during silent setup, point Start at a missing launcher | 0 | 3 |
| Drop the named installer artifact from the release candidate | 0 | 1 |

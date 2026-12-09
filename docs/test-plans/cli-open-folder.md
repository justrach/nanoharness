# Test plan: `codegraff FOLDER` opens the folder in the app, running or not

On macOS, with the app already running, `codegraff ./` prints

```text
Application /Applications/CodeGraff.app was already running and so the additional environment variables could not be set.
```

and nothing opens. `cli_main.runHeaded` started the bundle with
`open -a <bundle> --env HARNESS_OPEN_ROUTE=<link> <link>`. An environment
can't reach a process that is already running, so `open` prints that
warning; it still delivers the link (checked against a synthetic running
app). The link is where it fails: the app's URL handler
(`app_external_navigation.State.openURL`) only knew conversation links, so
`harness://open/folder?path=…` was dropped as "Not a valid CodeGraff
conversation link", and the app never read `HARNESS_OPEN_ROUTE` either. The
folder didn't open on a cold start either; the warning only appears when the
app is already running.

The fix:

- **Command** (`cli_open.zig`, used by `cli_main.runHeaded`): resolve the
  argument to the folder's absolute real path; refuse a missing path or a file
  in the terminal (exit 2, the app is not touched); no argument only brings the
  app forward. On macOS hand the link to LaunchServices with
  `open -a <bundle> <link>`, never `--env`: the same call reaches a running
  app (`application:openURLs:`) and launches one that is not. Stop waiting
  after 20 seconds and say so.
- **App** (`app_open_folder.zig`): the link is untrusted input from another
  process. Accept exactly one `path` parameter naming an absolute, normalized,
  UTF-8 path without control characters, that is an existing folder named by
  its real path. A known project on this computer opens in a new tab; a new
  folder opens the New project form filled in (folder, and its name as the
  project name) and nothing is created until the person confirms. Before the
  engine has said which computer this is and listed the sidebar, the link
  waits; the latest one wins and it is used once. The same handler reads
  `HARNESS_OPEN_ROUTE` at startup, which is how Linux and Windows (and
  `scripts/run-macos-dev.sh`) pass it.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CO-1 | Runs `codegraff .`, `./`, `..`, `../src/..`, a folder name, a symlink to a folder, an absolute path | Each hands over the same absolute real path, which the app's parser and check accept | rule | `cli open resolves relative folders to the absolute real path the app accepts` |
| CO-2 | Runs `codegraff "Synthetic café 東京"` | The link is printable ASCII, and the app decodes the exact path | rule | `cli open encodes spaces and non-ASCII so the app decodes the same path` |
| CO-3 | Runs `codegraff "No such folder"` or names a file | Refused with `codegraff: …` naming the argument, what is wrong, and "Pass a folder that exists"; nothing is handed over | failure | `cli open refuses a missing path or a file with a message that names it and the remedy` |
| CO-4 | Runs `codegraff` with no argument, or with a `harness://` link | Only `open -a <bundle>`; a link passes through unchanged | rule | `cli open with no argument only brings the app forward and passes links through` |
| CO-5 | Runs `codegraff FOLDER` on macOS | `open -a <bundle> <link>` with no `--env` and no `HARNESS_` variable | rule | `cli open hands the folder link to LaunchServices without --env` |
| CO-6 | The app (here `sleep 30`) does not answer | The wait ends at the deadline, the process is killed and reaped; quick exits report their codes | failure | `cli open stops waiting for an app that does not answer` |
| OF-1 | Another process opens a folder link, well formed or hostile | Exactly one absolute, normalized `path`; rejects other links, extra or repeated parameters, fragments, bad escapes, invalid UTF-8, relative paths, `.`/`..`/empty components, trailing `/`, NUL and control characters, over-long paths | refusal | `open folder link parse accepts only one absolute normalized path` |
| OF-2 | The path is missing, a file, or a symlink | `missing`, `not_directory`, `not_canonical`; a real folder (also non-ASCII) is `directory` | refusal | `open folder check tells a folder from a missing path, a file and a symlink` |
| OF-3 | Opens the folder of a known project on this computer | That project in a new tab; no form, nothing created, no notice | UI tree | `open folder link selects the known project in a new tab without creating anything` |
| OF-4 | Opens a folder that is not a project yet (ASCII and non-ASCII names) | The New project form at its details step with the folder and its name; no `Mutate` or `ListFolders`; Enter then sends one `createSpace` for exactly that path on this computer | UI tree | `open folder link prefills the new project form and creates only on confirm` |
| OF-5 | Opens a missing folder, a file, a symlink, `..`, a trailing `/`, a relative path, `%00`, an extra `&run=1`, bad escapes, an empty path | No form, no tab, selection unchanged, no frame sent; the sidebar notice says what failed about the folder | refusal | `open folder link refuses a missing folder, a file, a symlink and hostile links and changes nothing` |
| OF-6 | Opens two links before the engine has named this computer or listed the sidebar | Nothing until both are known; then the latest opens once; dismissed, it stays dismissed | state | `open folder link waits for the engine then opens once, the latest link winning` |
| OF-7 | macOS delivers the link through the real `application:openURLs:` delegate | A window is shown with the folder's project form | end to end (native) | `external navigation real native URL delegate opens a folder link as a new project form` |
| OF-8 | The command starts the app itself with `HARNESS_OPEN_ROUTE` (Linux, Windows, a developer binary) | The startup route takes the same way in and opens the folder's form | state | `external navigation startup route opens a folder link like a delivered URL` (added by the breaker: mutant M16 survived without it) |
| OF-9 | A scene opens a link to a folder that doesn't exist, through `zig build snap` | The notice "No folder at /synthetic/Synthetic notebook" is drawn and no form | end to end (scene) | `apps/nano/scenes/open-folder-link-missing.json` (`openURL` step) |

Not tested here: Linux and Windows have no running-instance handoff (each
`codegraff FOLDER` starts another app process, which now opens the folder
from `HARNESS_OPEN_ROUTE`); adding one is a separate change.

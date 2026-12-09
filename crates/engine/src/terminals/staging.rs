//! How a terminal's initial command reaches its shell. The command is written
//! to a private script file and the shell is told to run that file, instead of
//! the command being typed into the PTY, where a long or multi-line command
//! meets line-buffer limits (cmd.exe reads at most 8191 characters a line),
//! races shell startup and mixes with the user's own keystrokes.
//!
//! The rule is pure so every platform's tests run it: [`plan_initial_command`]
//! decides the script's suffix, its bytes (encoding and line endings) and how
//! the shell runs it. The script's path never appears in anything the shell
//! parses: the shell finds it through [`SCRIPT_ENV`].

use std::path::Path;

/// Environment variable that holds the staged script's path.
pub(crate) const SCRIPT_ENV: &str = "HARNESS_ACTION_SCRIPT";

/// Windows stages each script in its own private directory, named
/// `<prefix><engine pid>-<random>`, so a later engine can remove the ones a
/// dead engine left behind (see [`sweep_stale_script_dirs`]).
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) const SCRIPT_DIR_PREFIX: &str = "harness-actions-";

/// cmd.exe's console code page for UTF-8.
const UTF8_CODE_PAGE: u32 = 65001;

/// The shells a command can be staged for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ScriptShell {
    /// sh, bash, zsh and other POSIX shells: `. "$HARNESS_ACTION_SCRIPT"`.
    Posix,
    Fish,
    /// cmd.exe: the script is a batch file.
    Cmd,
    /// Windows PowerShell and PowerShell 7.
    PowerShell,
}

impl ScriptShell {
    /// The shell family of an executable file name (`zsh`, `cmd.exe`, ...).
    /// On Windows only cmd.exe and PowerShell are known; another shell gets
    /// `None` and its command is typed into the PTY as before.
    pub(crate) fn detect(shell_name: &str, windows: bool) -> Option<Self> {
        if !windows {
            return Some(if shell_name == "fish" {
                Self::Fish
            } else {
                Self::Posix
            });
        }
        let name = shell_name.to_ascii_lowercase();
        match name.strip_suffix(".exe").unwrap_or(&name) {
            "cmd" => Some(Self::Cmd),
            "powershell" | "pwsh" => Some(Self::PowerShell),
            _ => None,
        }
    }
}

/// How the shell is told to run the staged script.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Launch {
    /// Typed into the PTY (Unix: an interactive login shell cannot be told to
    /// source a file and stay interactive from its command line).
    Typed(&'static str),
    /// Appended, as is, to the shell's Windows command line after the quoted
    /// executable. The shell runs the script, then stays interactive.
    Arguments(&'static str),
}

/// What [`plan_initial_command`] decided.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum InitialCommand {
    /// Write `contents` to a private file ending in `suffix`, export its path
    /// as [`SCRIPT_ENV`], then start it with `launch`.
    Script {
        suffix: &'static str,
        contents: Vec<u8>,
        launch: Launch,
    },
    /// A Windows shell this module does not know: type the command and Enter.
    Typed(String),
}

/// cmd.exe: `/s` strips the outer quotes, leaving `"%HARNESS_ACTION_SCRIPT%"`,
/// which cmd expands once and runs as a batch file in this same shell (so `cd`
/// and `set` persist, as sourcing does on Unix). `/k` keeps the shell open.
pub(crate) const CMD_ARGUMENTS: &str = r#"/s /k ""%HARNESS_ACTION_SCRIPT%"""#;

/// PowerShell: read the script, delete it, and dot-source its text in the
/// global scope (so variables and `Set-Location` persist). A script block is
/// not subject to the execution policy, which blocks `.ps1` files by default.
/// The inner `& { }` keeps its helper variable out of the user's scope.
pub(crate) const POWERSHELL_ARGUMENTS: &str = "-NoExit -Command \". ([ScriptBlock]::Create([string](& { $p = $env:HARNESS_ACTION_SCRIPT; Get-Content -LiteralPath $p -Raw -Encoding UTF8; Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue })))\"";

/// Decide how `command` reaches a shell named `shell_name`. `console_code_page`
/// is the code page a new Windows console starts in (`GetOEMCP`); cmd.exe
/// reads a batch file in it, so a non-ASCII command switches to UTF-8 for the
/// script and back afterwards. It is not used for other shells.
pub(crate) fn plan_initial_command(
    shell_name: &str,
    windows: bool,
    command: &str,
    console_code_page: u32,
) -> InitialCommand {
    let Some(shell) = ScriptShell::detect(shell_name, windows) else {
        return InitialCommand::Typed(format!("{command}\r"));
    };
    let (suffix, contents, launch) = match shell {
        ScriptShell::Posix => (
            ".sh",
            command.as_bytes().to_vec(),
            Launch::Typed(". \"$HARNESS_ACTION_SCRIPT\"\r"),
        ),
        ScriptShell::Fish => (
            ".fish",
            command.as_bytes().to_vec(),
            Launch::Typed("source \"$HARNESS_ACTION_SCRIPT\"\r"),
        ),
        ScriptShell::Cmd => (
            ".cmd",
            batch_file(command, console_code_page),
            Launch::Arguments(CMD_ARGUMENTS),
        ),
        ScriptShell::PowerShell => (
            ".ps1",
            command.as_bytes().to_vec(),
            Launch::Arguments(POWERSHELL_ARGUMENTS),
        ),
    };
    InitialCommand::Script {
        suffix,
        contents,
        launch,
    }
}

/// A batch file that runs `command` line by line. Line endings become CRLF
/// (cmd.exe misparses labels and blocks in LF-only files, and a lone CR was
/// Enter when the command was typed). The text is otherwise kept as written:
/// it runs with batch-file rules, as GitHub Actions' `shell: cmd` does, so a
/// literal percent sign is `%%` and a `for` variable is `%%i`. A command with
/// non-ASCII text is UTF-8 between `chcp` lines (`@` keeps them from echoing);
/// a blank line before the last one ends a trailing `^` continuation.
fn batch_file(command: &str, console_code_page: u32) -> Vec<u8> {
    let mut body = String::with_capacity(command.len() + command.len() / 16 + 2);
    let mut chars = command.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\r' => {
                chars.next_if_eq(&'\n');
                body.push_str("\r\n");
            }
            '\n' => body.push_str("\r\n"),
            c => body.push(c),
        }
    }
    if !body.is_empty() && !body.ends_with("\r\n") {
        body.push_str("\r\n");
    }
    if command.is_ascii() || console_code_page == UTF8_CODE_PAGE {
        return body.into_bytes();
    }
    format!("@chcp {UTF8_CODE_PAGE}>nul\r\n{body}\r\n@chcp {console_code_page}>nul\r\n")
        .into_bytes()
}

/// The engine pid in a staging directory's name, if it is one.
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn script_dir_owner(name: &str) -> Option<u32> {
    let (pid, rest) = name.strip_prefix(SCRIPT_DIR_PREFIX)?.split_once('-')?;
    if rest.is_empty() || pid.is_empty() || !pid.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    pid.parse().ok()
}

/// Remove staging directories under `root` left by engines that are no longer
/// running (a crash skips the cleanup on terminal exit or close). A directory
/// of this engine, or of any process `is_alive` reports, is kept: a reused pid
/// only delays the removal. Symlinks and files are never followed or removed.
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn sweep_stale_script_dirs(
    root: &Path,
    current_pid: u32,
    is_alive: impl Fn(u32) -> bool,
) -> usize {
    let Ok(entries) = std::fs::read_dir(root) else {
        return 0;
    };
    let mut removed = 0;
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(pid) = name.to_str().and_then(script_dir_owner) else {
            continue;
        };
        if pid == current_pid || is_alive(pid) {
            continue;
        }
        let path = entry.path();
        let is_dir = std::fs::symlink_metadata(&path)
            .map(|meta| meta.file_type().is_dir())
            .unwrap_or(false);
        if is_dir && std::fs::remove_dir_all(&path).is_ok() {
            removed += 1;
        }
    }
    removed
}

#[cfg(test)]
mod tests {
    use super::*;

    const OEM: u32 = 850;

    fn script(shell: &str, windows: bool, command: &str) -> (&'static str, Vec<u8>, Launch) {
        match plan_initial_command(shell, windows, command, OEM) {
            InitialCommand::Script {
                suffix,
                contents,
                launch,
            } => (suffix, contents, launch),
            InitialCommand::Typed(typed) => {
                panic!("{shell} typed {} bytes into the PTY", typed.len())
            }
        }
    }

    /// Commands that typing into an interactive prompt mangles or truncates.
    fn table() -> Vec<(&'static str, String)> {
        vec![
            ("metacharacters", "echo a&b|c<d>e^f && dir || ver".into()),
            ("quotes", r#"git commit -m "say ""hi"" 'there'""#.into()),
            ("percent and bang", "echo 100%% done! %PATH% !x!".into()),
            ("forty thousand", "x".repeat(40_000)),
            (
                "newlines",
                "echo one\necho two\r\necho three\recho four".into(),
            ),
            ("unicode", "echo 雪☃ café > ünï.txt".into()),
            ("empty", String::new()),
        ]
    }

    #[test]
    fn windows_shells_type_nothing_into_the_pty() {
        let mut typed = Vec::new();
        for shell in ["cmd.exe", "powershell.exe"] {
            for (case, command) in table() {
                if let InitialCommand::Typed(input) =
                    plan_initial_command(shell, true, &command, OEM)
                {
                    let mut why = Vec::new();
                    if input.chars().count() > 8191 {
                        why.push("over cmd.exe's 8191-character line limit");
                    }
                    if input.trim_end_matches('\r').contains(['\r', '\n']) {
                        why.push("line breaks inside the typed input");
                    }
                    if !input.is_ascii() {
                        why.push("non-ASCII keystrokes");
                    }
                    typed.push(format!(
                        "{shell} {case}: {} bytes typed into the PTY {why:?}",
                        input.len()
                    ));
                }
            }
        }
        assert!(typed.is_empty(), "\n{}", typed.join("\n"));
    }

    #[test]
    fn windows_shells_stage_every_command() {
        for shell in ["cmd.exe", "C:\\Windows\\System32\\CMD.EXE", "cmd"] {
            let shell = shell.rsplit('\\').next().unwrap();
            for (case, command) in table() {
                let (suffix, contents, launch) = script(shell, true, &command);
                assert_eq!(suffix, ".cmd", "{case}");
                assert_eq!(launch, Launch::Arguments(CMD_ARGUMENTS), "{case}");
                let text = String::from_utf8(contents).unwrap();
                let body = text
                    .strip_prefix("@chcp 65001>nul\r\n")
                    .and_then(|body| body.strip_suffix("\r\n@chcp 850>nul\r\n"))
                    .unwrap_or(&text);
                assert_eq!(
                    body,
                    expected_batch(&command),
                    "{case}: the batch file must keep the command's text"
                );
            }
        }
        for shell in ["powershell.exe", "PowerShell.exe", "pwsh.exe", "pwsh"] {
            for (case, command) in table() {
                let (suffix, contents, launch) = script(shell, true, &command);
                assert_eq!(suffix, ".ps1", "{case}");
                assert_eq!(launch, Launch::Arguments(POWERSHELL_ARGUMENTS), "{case}");
                assert_eq!(contents, command.as_bytes(), "{case}: UTF-8, verbatim");
            }
        }
    }

    fn expected_batch(command: &str) -> String {
        let mut text = command
            .replace("\r\n", "\n")
            .replace('\r', "\n")
            .replace('\n', "\r\n");
        if !text.is_empty() {
            text.push_str("\r\n");
        }
        text
    }

    #[test]
    fn the_shell_command_line_never_carries_the_command_or_its_path() {
        for arguments in [CMD_ARGUMENTS, POWERSHELL_ARGUMENTS] {
            // Fixed text, far below cmd.exe's 8191-character line limit, that
            // reaches the script only through the environment variable.
            assert!(arguments.len() < 300, "{arguments}");
            assert!(arguments.contains(SCRIPT_ENV), "{arguments}");
            assert!(!arguments.contains(['\r', '\n', '\0']), "{arguments}");
        }
        // CreateProcessW's command line: the two outer quotes are the only
        // ones PowerShell's argument parser sees, so -Command gets one argument.
        let inner = POWERSHELL_ARGUMENTS
            .strip_prefix("-NoExit -Command \"")
            .and_then(|rest| rest.strip_suffix('"'))
            .unwrap();
        assert!(!inner.contains(['"', '\\']), "{inner}");
        assert_eq!(CMD_ARGUMENTS, r#"/s /k ""%HARNESS_ACTION_SCRIPT%"""#);
    }

    #[test]
    fn batch_files_switch_to_utf8_only_for_non_ascii_text() {
        let ascii = batch_file("echo plain", OEM);
        assert_eq!(ascii, b"echo plain\r\n");
        let unicode = String::from_utf8(batch_file("echo 雪\necho ☃", OEM)).unwrap();
        assert_eq!(
            unicode,
            "@chcp 65001>nul\r\necho 雪\r\necho ☃\r\n\r\n@chcp 850>nul\r\n"
        );
        // A console already in UTF-8 needs no switch.
        assert_eq!(
            batch_file("echo 雪", UTF8_CODE_PAGE),
            "echo 雪\r\n".as_bytes()
        );
        // A trailing caret cannot swallow the restoring line.
        let caret = String::from_utf8(batch_file("echo 雪 ^", 437)).unwrap();
        assert!(
            caret.ends_with("echo 雪 ^\r\n\r\n@chcp 437>nul\r\n"),
            "{caret}"
        );
        assert_eq!(batch_file("", OEM), b"");
    }

    #[test]
    fn unix_staging_is_unchanged() {
        for (case, command) in table() {
            let (suffix, contents, launch) = script("zsh", false, &command);
            assert_eq!(
                (suffix, launch),
                (".sh", Launch::Typed(". \"$HARNESS_ACTION_SCRIPT\"\r")),
                "{case}"
            );
            assert_eq!(contents, command.as_bytes(), "{case}");
            let (suffix, contents, launch) = script("fish", false, &command);
            assert_eq!(
                (suffix, launch),
                (
                    ".fish",
                    Launch::Typed("source \"$HARNESS_ACTION_SCRIPT\"\r")
                ),
                "{case}"
            );
            assert_eq!(contents, command.as_bytes(), "{case}");
        }
        for shell in ["sh", "bash", "cmd.exe", "powershell.exe"] {
            assert_eq!(ScriptShell::detect(shell, false), Some(ScriptShell::Posix));
        }
    }

    #[test]
    fn an_unknown_windows_shell_keeps_the_typed_command() {
        for shell in ["bash.exe", "nu.exe", "tcc.exe", "zsh"] {
            assert_eq!(ScriptShell::detect(shell, true), None, "{shell}");
            assert_eq!(
                plan_initial_command(shell, true, "echo hi", OEM),
                InitialCommand::Typed("echo hi\r".into())
            );
        }
    }

    #[test]
    fn staging_directory_names_carry_their_engine_pid() {
        assert_eq!(script_dir_owner("harness-actions-4242-0f3a"), Some(4242));
        for name in [
            "harness-actions-4242-",
            "harness-actions--0f3a",
            "harness-actions-42a-0f3a",
            "harness-actions-4242",
            "harness-action-Ab12Cd.sh",
            "harness-actions-99999999999-x",
            "unrelated",
        ] {
            assert_eq!(script_dir_owner(name), None, "{name}");
        }
    }

    #[test]
    fn sweep_removes_only_directories_of_engines_that_are_gone() {
        let root = tempfile::tempdir().unwrap();
        let make = |name: &str| {
            let dir = root.path().join(name);
            std::fs::create_dir(&dir).unwrap();
            std::fs::write(dir.join("action.cmd"), "echo synthetic").unwrap();
            dir
        };
        let dead = make("harness-actions-11-a");
        let alive = make("harness-actions-22-b");
        let ours = make("harness-actions-33-c");
        let unrelated = make("harness-actions-x");
        let file = root.path().join("harness-actions-11-file");
        std::fs::write(&file, "synthetic").unwrap();
        let removed = sweep_stale_script_dirs(root.path(), 33, |pid| pid == 22);
        assert_eq!(removed, 1);
        assert!(!dead.exists());
        assert!(alive.exists() && ours.exists() && unrelated.exists() && file.exists());
        assert_eq!(
            sweep_stale_script_dirs(&root.path().join("missing"), 33, |_| false),
            0
        );
    }
}

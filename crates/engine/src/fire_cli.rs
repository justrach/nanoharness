//! Host for cli.fire. Tokenization is context-free: only Fire selects the
//! next state, captures an opt-in, or authorizes starting a service.

use std::ffi::{OsStr, OsString};
use std::io::{self, Write};
use std::path::Path;

#[cfg(not(fire_native))]
#[allow(dead_code)]
#[path = "fire_program.rs"]
mod generated;
#[cfg(not(fire_native))]
use generated::CLI;

#[cfg(fire_native)]
#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_cli(state: u64, token: u64) -> u64;
}

pub(super) struct Cli {
    pub(super) command: Command,
}

pub(super) enum Command {
    Headless { opt_in: Vec<String> },
    ExoAcp,
}

#[derive(Debug)]
pub(super) enum Exit {
    Print(String),
    Error(String),
}

#[repr(u8)]
enum Token {
    End = 0,
    Headless = 1,
    ExoAcp = 2,
    Help = 3,
    Word = 4,
    HelpFlag = 5,
    VersionFlag = 6,
    OptIn = 7,
    OptInValue = 8,
    Separator = 9,
    OtherFlag = 10,
    HelpValue = 11,
    VersionValue = 12,
}

fn classify(arg: &str) -> Token {
    match arg {
        "headless" => Token::Headless,
        "exo-acp" => Token::ExoAcp,
        "help" => Token::Help,
        "--opt-in" => Token::OptIn,
        "--" => Token::Separator,
        _ if arg == "--help" || arg.starts_with("-h") => Token::HelpFlag,
        _ if arg == "--version" || arg.starts_with("-V") => Token::VersionFlag,
        _ if arg.starts_with("--opt-in=") => Token::OptInValue,
        _ if arg.starts_with("--help=") => Token::HelpValue,
        _ if arg.starts_with("--version=") => Token::VersionValue,
        _ if arg.starts_with('-') && arg != "-" => Token::OtherFlag,
        _ => Token::Word,
    }
}

fn step(state: u8, token: Token) -> u8 {
    #[cfg(fire_native)]
    // SAFETY: cli.fire is total over two scalar u64s and proves result <= 49.
    unsafe {
        nanoharness_cli(state.into(), token as u64) as u8
    }
    #[cfg(not(fire_native))]
    {
        CLI[state as usize][token as usize]
    }
}

impl Cli {
    pub(super) fn parse() -> Self {
        match Self::try_parse_from(std::env::args_os()) {
            Ok(cli) => cli,
            Err(Exit::Print(message)) => {
                let _ = writeln!(io::stdout().lock(), "{message}");
                std::process::exit(0);
            }
            Err(Exit::Error(message)) => {
                let _ = writeln!(io::stderr().lock(), "{message}");
                std::process::exit(2);
            }
        }
    }

    pub(super) fn try_parse_from(
        args: impl IntoIterator<Item = impl Into<OsString>>,
    ) -> Result<Self, Exit> {
        let mut args = args.into_iter().map(Into::into);
        let program = args.next().unwrap_or_default();
        let bin = Path::new(&program)
            .file_name()
            .and_then(OsStr::to_str)
            .unwrap_or("harness-engine");
        let mut state = 0;
        let mut opt_in = Vec::new();
        let mut help_usage_has_opt_in = false;
        loop {
            let arg = args.next();
            let text = arg.as_deref().map(OsStr::to_string_lossy);
            let token = text.as_deref().map_or(Token::End, classify);
            state = step(state, token);
            match state {
                5 => {
                    // Lossy text is fine for diagnostics but never for stored IDs.
                    let Some(value) = arg.as_deref().and_then(OsStr::to_str) else {
                        return Err(Exit::Error(format!(
                            "error: invalid UTF-8 was detected in one or more arguments\n\nUsage: {bin} headless [OPTIONS]{HINT}"
                        )));
                    };
                    let inline = value.strip_prefix("--opt-in=");
                    // In a malformed --help=... diagnostic, Clap omitted the
                    // immediately preceding separate value from the usage line.
                    help_usage_has_opt_in = !opt_in.is_empty() || inline.is_some();
                    opt_in.push(inline.unwrap_or(value).to_owned());
                }
                0..=15 => help_usage_has_opt_in = !opt_in.is_empty(),
                16 => {
                    return Ok(Self {
                        command: Command::Headless { opt_in },
                    });
                }
                17 => {
                    return Ok(Self {
                        command: Command::ExoAcp,
                    });
                }
                18..=22 => return Err(Exit::Print(help(state, bin))),
                48 => return Err(Exit::Error(help(18, bin))),
                _ => {
                    return Err(diagnostic(
                        state,
                        bin,
                        text.as_deref().unwrap_or_default(),
                        if state == 45 {
                            help_usage_has_opt_in
                        } else {
                            !opt_in.is_empty()
                        },
                    ));
                }
            }
        }
    }
}

fn help(action: u8, bin: &str) -> String {
    match action {
        18 => format!("Headless session engine and Exo ACP bridge for CodeGraff

Usage: {bin} <COMMAND>

Commands:
  headless  Run the engine without a UI (local-only unless a saved session enables sync)
  exo-acp   Serve Exo over ACP on stdin/stdout, bridging to Exo's agent-cli socket
  help      Print this message or the help of the given subcommand(s)

Options:
  -h, --help     Print help
  -V, --version  Print version"),
        19 => format!("Run the engine without a UI (local-only unless a saved session enables sync)

Usage: {bin} headless [OPTIONS]

Options:
      --opt-in <HARNESS>  Off-by-default agents to offer, kebab-case (`antigravity`, `cursor`). Repeatable. Also read from `HARNESS_OPTED_IN` (comma-separated)
  -h, --help              Print help"),
        20 => format!("Serve Exo over ACP on stdin/stdout, bridging to Exo's agent-cli socket

Usage: {bin} exo-acp

Options:
  -h, --help  Print help"),
        21 => format!("Print this message or the help of the given subcommand(s)

Usage: {bin} help [COMMAND]...

Arguments:
  [COMMAND]...  Print help for the subcommand(s)"),
        22 => concat!("harness-engine ", env!("CARGO_PKG_VERSION")).into(),
        _ => unreachable!("unknown Fire help action"),
    }
}

const HINT: &str = "\n\nFor more information, try '--help'.";

fn diagnostic(action: u8, bin: &str, arg: &str, opted_in: bool) -> Exit {
    // The low bits of each diagnostic group identify the usage context.
    let mut usage = match action % 4 {
        0 => "<COMMAND>",
        1 => "headless [OPTIONS]",
        2 => "exo-acp",
        _ => "help [COMMAND]...",
    };
    let detail = match action {
        32..=35 => format!("unrecognized subcommand '{arg}'"),
        36..=38 => {
            let name = if arg.starts_with("--") {
                if action == 37 && opted_in {
                    usage = "headless --opt-in <HARNESS>";
                }
                arg.split_once('=').map_or(arg, |(name, _)| name)
            } else if let Some(short) = arg.strip_prefix('-').and_then(|s| s.chars().next()) {
                &arg[..1 + short.len_utf8()]
            } else {
                arg
            };
            format!("unexpected argument '{name}' found")
        }
        40 => format!(
            "unexpected argument '{arg}' found\n\n  tip: subcommand '{arg}' exists; to use it, remove the '--' before it"
        ),
        41 | 42 => format!("unexpected argument '{arg}' found"),
        44..=46 => {
            let (name, value) = arg.split_once('=').unwrap_or((arg, ""));
            usage = match action {
                44 if name == "--version" => "--version <COMMAND>",
                44 => "--help <COMMAND>",
                45 if opted_in => "headless --help <--opt-in <HARNESS>>",
                45 => "headless --help",
                _ => "exo-acp --help",
            };
            format!("unexpected value '{value}' for '{name}' found; no more were expected")
        }
        49 => {
            return Exit::Error(format!(
                "error: a value is required for '--opt-in <HARNESS>' but none was supplied{HINT}"
            ));
        }
        _ => return Exit::Error("error: invalid argument".into()),
    };
    let hint = if action == 35 { "" } else { HINT };
    Exit::Error(format!("error: {detail}\n\nUsage: {bin} {usage}{hint}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn separator_preserves_service_and_opt_ins_never_select_one() {
        for args in [
            &["--"][..],
            &["exo-acp", "--opt-in", "demo"],
            &["bogus", "demo"],
            &["headless", "--opt-in=x", "--opt-in", "--help"],
        ] {
            let argv = std::iter::once("demo").chain(args.iter().copied());
            assert!(matches!(Cli::try_parse_from(argv), Err(Exit::Error(_))));
        }
        let cli = Cli::try_parse_from(["demo", "exo-acp", "--"]).unwrap();
        assert!(matches!(cli.command, Command::ExoAcp));
        let cli = Cli::try_parse_from(["demo", "headless", "--opt-in", "exo-acp", "--"]).unwrap();
        assert!(matches!(cli.command, Command::Headless { opt_in } if opt_in == ["exo-acp"]));
    }
}

//! Keep the engine's CLI contract independent of the parser implementation.
use std::process::Stdio;
use std::time::Duration;
use tokio::process::Command;
use tokio::time::timeout;

async fn cli(args: &[&str], code: i32, required: &[&str]) -> String {
    let home = tempfile::tempdir().unwrap();
    let output = timeout(
        Duration::from_secs(5),
        Command::new(env!("CARGO_BIN_EXE_harness-engine"))
            .args(args)
            .env_clear()
            .env("HOME", home.path())
            .env("USERPROFILE", home.path())
            .env("HARNESS_DATA_DIR", home.path().join("data"))
            .current_dir(home.path())
            .stdin(Stdio::null())
            .kill_on_drop(true)
            .output(),
    )
    .await
    .unwrap_or_else(|_| panic!("{args:?} timed out"))
    .unwrap();
    assert_eq!(output.status.code(), Some(code), "{args:?}: {output:?}");
    assert!(
        home.path().read_dir().unwrap().next().is_none(),
        "{args:?} wrote state"
    );
    let message = if code == 0 {
        assert!(output.stderr.is_empty(), "{args:?}: {output:?}");
        output.stdout
    } else {
        assert!(output.stdout.is_empty(), "{args:?}: {output:?}");
        output.stderr
    };
    let message = String::from_utf8(message).unwrap();
    for item in required {
        assert!(message.contains(item), "{args:?} missing {item}: {message}");
    }
    message
}

#[tokio::test]
async fn root_help_lists_commands_and_options() {
    for flag in ["--help", "-h", "help"] {
        cli(&[flag], 0, &["headless", "exo-acp", "--help", "--version"]).await;
    }
}

#[tokio::test]
async fn version_reports_the_engine_package() {
    for flag in ["--version", "-V"] {
        let version = cli(&[flag], 0, &[]).await;
        assert_eq!(
            version.trim(),
            concat!("harness-engine ", env!("CARGO_PKG_VERSION"))
        );
    }
}

#[tokio::test]
async fn subcommand_help_scopes_opt_in_to_headless() {
    for command in ["headless", "exo-acp"] {
        for args in [[command, "--help"], [command, "-h"], ["help", command]] {
            let help = cli(&args, 0, &[command, "--help"]).await;
            assert_eq!(
                help.contains("--opt-in"),
                command == "headless",
                "{args:?}: {help}"
            );
        }
    }
}

#[tokio::test]
async fn headless_accepts_attached_and_repeated_opt_ins_before_help() {
    for args in [
        &["headless", "--opt-in=id", "--help"][..],
        &["headless", "--opt-in", "first", "--opt-in", "second", "-h"],
    ] {
        cli(args, 0, &["headless", "--opt-in", "--help"]).await;
    }
}

#[tokio::test]
async fn missing_command_prints_usage_as_an_error() {
    cli(&[], 2, &["headless", "exo-acp"]).await;
}

#[tokio::test]
async fn opt_in_requires_a_value_even_before_help() {
    for args in [
        &["headless", "--opt-in"][..],
        &["headless", "--opt-in", "--help"],
        &["headless", "--opt-in=id", "--opt-in"],
    ] {
        cli(args, 2, &["--opt-in"]).await;
    }
}

#[tokio::test]
async fn invalid_arguments_name_the_rejected_input() {
    for (args, rejected) in [
        (&["bogus"][..], "bogus"),
        (&["help", "bogus"], "bogus"),
        (&["--opt-in=id"], "--opt-in"),
        (&["--unknown"], "--unknown"),
        (&["headless", "--unknown"], "--unknown"),
        (&["headless", "extra"], "extra"),
        (&["exo-acp", "extra"], "extra"),
        (&["exo-acp", "--opt-in=id"], "--opt-in"),
        (&["headless", "--version"], "--version"),
    ] {
        cli(args, 2, &[rejected]).await;
    }
}

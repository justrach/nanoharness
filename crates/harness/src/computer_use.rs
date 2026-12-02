//! Computer use on macOS: which agents Harness offers its own `nanocua` MCP
//! server to (`harness mcp computer`, apps/nano/src/mcp/computer.zig).
//!
//! The server is named `nanocua`, the name graff gives the one it ships, so an
//! MCP client that already has a `nanocua` keeps one. And an agent that already
//! gets nanocua by its own route isn't offered Harness's at all: two sets of
//! the same tools would compete for the same app.

use std::path::Path;

use harness_proto::HarnessId;
use serde_json::{Value, json};

/// The MCP server name, the same one graff's shipped entry uses.
pub const SERVER_NAME: &str = "nanocua";

/// What an agent's run gets.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Offer {
    /// Not macOS, or the user turned computer use off: no tools at all.
    Off,
    /// The agent already has nanocua by its own route; Harness adds nothing.
    AgentOwn,
    /// This agent can't be handed an MCP server by Harness.
    NotTaken,
    /// Harness's `nanocua` server joins the run.
    Harness,
}

/// The rule, apart from how each input is found.
pub fn offer(macos: bool, enabled: bool, takes_servers: bool, agent_has_own: bool) -> Offer {
    if !macos || !enabled {
        Offer::Off
    } else if agent_has_own {
        Offer::AgentOwn
    } else if !takes_servers {
        Offer::NotTaken
    } else {
        Offer::Harness
    }
}

/// Agents Harness can hand an MCP server to: graff over ACP `mcpServers`, and
/// Claude Code with `--mcp-config`.
pub fn takes_harness_servers(harness: HarnessId) -> bool {
    matches!(harness, HarnessId::Graff | HarnessId::ClaudeCode)
}

/// Whether one MCP config entry is nanocua: named `nanocua`, or running a
/// `nanocua` program's `mcp`.
pub fn is_nanocua_server(name: &str, entry: &Value) -> bool {
    if name.trim().eq_ignore_ascii_case(SERVER_NAME) {
        return true;
    }
    let Some(command) = entry.get("command").and_then(Value::as_str) else {
        return false;
    };
    let program = Path::new(command.trim())
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default();
    let first = entry
        .get("args")
        .and_then(Value::as_array)
        .and_then(|args| args.first())
        .and_then(Value::as_str);
    program == SERVER_NAME && first == Some("mcp")
}

/// Whether `{"mcpServers": {...}}` has a nanocua entry.
pub fn config_has_nanocua(config: &Value) -> bool {
    config
        .get("mcpServers")
        .and_then(Value::as_object)
        .is_some_and(|servers| {
            servers
                .iter()
                .any(|(name, entry)| is_nanocua_server(name, entry))
        })
}

/// Claude Code's own nanocua: in its user config (top level, or the project
/// entry for `cwd`), or in the project's `.mcp.json`.
pub fn claude_has_own(
    user_config: Option<&Value>,
    project_mcp: Option<&Value>,
    cwd: &Path,
) -> bool {
    let in_user = user_config.is_some_and(|config| {
        config_has_nanocua(config)
            || config
                .get("projects")
                .and_then(|projects| projects.get(cwd.to_string_lossy().as_ref()))
                .is_some_and(config_has_nanocua)
    });
    in_user || project_mcp.is_some_and(config_has_nanocua)
}

/// graff adds its own `nanocua` whenever the app is in `~/Applications` or
/// `/Applications` (codegraff ADR 0314), so then graff has its own route.
pub fn graff_has_own(home: &Path, system_applications: &Path) -> bool {
    const EXE: &str = "nanocua.app/Contents/MacOS/nanocua";
    home.join("Applications").join(EXE).is_file() || system_applications.join(EXE).is_file()
}

/// The ACP stdio entry for `harness mcp computer`, speaking for `chat_id`.
pub fn acp_entry(
    program: &Path,
    chat_id: &str,
    ipc_port: Option<&str>,
    ipc_token: Option<&str>,
) -> Value {
    let mut env = vec![
        json!({ "name": "HARNESS_CHAT_ID", "value": chat_id }),
        json!({ "name": "HARNESS_COMPUTER_USE", "value": "1" }),
    ];
    if let Some(port) = ipc_port {
        env.push(json!({ "name": "HARNESS_IPC_PORT", "value": port }));
    }
    if let Some(token) = ipc_token {
        env.push(json!({ "name": "HARNESS_IPC_TOKEN", "value": token }));
    }
    json!({
        "name": SERVER_NAME,
        "command": program.to_string_lossy(),
        "args": ["mcp", "computer"],
        "env": env,
    })
}

/// `--mcp-config` JSON for Claude Code. No token: `harness mcp` reads the
/// scoped one from the engine's data directory, and argv is visible to `ps`.
pub fn claude_mcp_config(program: &Path, chat_id: &str, ipc_port: Option<&str>) -> String {
    let mut env = serde_json::Map::new();
    env.insert("HARNESS_CHAT_ID".into(), chat_id.into());
    env.insert("HARNESS_COMPUTER_USE".into(), "1".into());
    if let Some(port) = ipc_port {
        env.insert("HARNESS_IPC_PORT".into(), port.into());
    }
    json!({
        "mcpServers": {
            SERVER_NAME: {
                "command": program.to_string_lossy(),
                "args": ["mcp", "computer"],
                "env": env,
            }
        }
    })
    .to_string()
}

/// For tests of what the drivers find in the process environment (`HOME`,
/// `CLAUDE_CONFIG_DIR`, their own program name): a test runs one of its
/// `#[ignore]`d children again in a new process with its own variables, as a
/// program named `harness` (a hard link to this test binary), which is how a
/// driver finds Harness's own CLI (`acp::mcp_bridge_program`). This process's
/// environment is never changed.
#[cfg(test)]
pub(crate) mod rerun {
    use std::ffi::OsStr;
    use std::path::Path;

    /// Set in the child, so its `#[ignore]`d test does its work only there.
    pub const CHILD: &str = "HARNESS_TEST_RERUN_CHILD";

    pub fn in_child() -> bool {
        std::env::var_os(CHILD).is_some()
    }

    /// Runs `test` (its full path) in a new process named `<dir>/harness` with
    /// `env`, and returns what it printed. It must pass.
    pub fn as_harness(dir: &Path, test: &str, env: &[(&str, &OsStr)]) -> String {
        let link = dir.join("harness");
        if !link.exists() {
            let exe = std::env::current_exe().unwrap();
            if std::fs::hard_link(&exe, &link).is_err() {
                std::fs::copy(&exe, &link).unwrap();
            }
        }
        let mut cmd = std::process::Command::new(&link);
        cmd.args([
            "--exact",
            test,
            "--ignored",
            "--nocapture",
            "--test-threads",
            "1",
        ])
        .env(CHILD, "1");
        for (key, value) in env {
            cmd.env(key, value);
        }
        let out = cmd.output().unwrap();
        let stdout = String::from_utf8_lossy(&out.stdout).into_owned();
        assert!(
            out.status.success(),
            "{test} failed in its own process:\n{stdout}\n{}",
            String::from_utf8_lossy(&out.stderr)
        );
        assert!(stdout.contains("1 passed"), "{test} didn't run:\n{stdout}");
        stdout
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_macos_with_computer_use_on_offers_anything() {
        assert_eq!(offer(false, true, true, false), Offer::Off, "not macOS");
        assert_eq!(offer(true, false, true, false), Offer::Off, "turned off");
        assert_eq!(offer(false, false, true, true), Offer::Off);
        assert_eq!(offer(true, true, true, false), Offer::Harness);
    }

    #[test]
    fn an_agent_with_its_own_nanocua_gets_no_second_set() {
        assert_eq!(offer(true, true, true, true), Offer::AgentOwn);
        assert_eq!(offer(true, true, false, true), Offer::AgentOwn);
        // Off wins over the agent's own: Harness never adds, whatever it has.
        assert_eq!(offer(true, false, true, true), Offer::Off);
        assert_eq!(offer(true, true, false, false), Offer::NotTaken);
    }

    #[test]
    fn graff_and_claude_take_harness_servers_and_nothing_else_does() {
        assert!(takes_harness_servers(HarnessId::Graff));
        assert!(takes_harness_servers(HarnessId::ClaudeCode));
        for other in [
            HarnessId::Codex,
            HarnessId::Cursor,
            HarnessId::Devin,
            HarnessId::Grok,
            HarnessId::Hermes,
            HarnessId::Pi,
            HarnessId::Opencode,
            HarnessId::Antigravity,
            HarnessId::Exo,
            HarnessId::Mock,
        ] {
            assert!(!takes_harness_servers(other), "{other:?}");
        }
    }

    #[test]
    fn nanocua_is_known_by_name_or_by_the_program_it_runs() {
        assert!(is_nanocua_server(
            "nanocua",
            &json!({"command": "anything"})
        ));
        assert!(is_nanocua_server("NanoCUA", &json!({})));
        assert!(is_nanocua_server(
            "computer",
            &json!({"command": "/Users/x/Applications/nanocua.app/Contents/MacOS/nanocua", "args": ["mcp"]})
        ));
        assert!(is_nanocua_server(
            "cua",
            &json!({"command": "nanocua", "args": ["mcp"]})
        ));
        assert!(!is_nanocua_server(
            "ctl",
            &json!({"command": "/Applications/nanocua.app/Contents/MacOS/nanocua", "args": ["ctl", "status"]})
        ));
        assert!(!is_nanocua_server(
            "files",
            &json!({"command": "/bin/notnanocua", "args": ["mcp"]})
        ));
        assert!(!is_nanocua_server(
            "web",
            &json!({"url": "https://example.test/nanocua"})
        ));
        assert!(!is_nanocua_server("", &json!(null)));
    }

    #[test]
    fn a_config_has_nanocua_only_in_its_servers() {
        assert!(config_has_nanocua(
            &json!({"mcpServers": {"nanocua": {"command": "x"}}})
        ));
        assert!(config_has_nanocua(
            &json!({"mcpServers": {"cu": {"command": "/a/nanocua.app/Contents/MacOS/nanocua", "args": ["mcp"]}}})
        ));
        assert!(!config_has_nanocua(&json!({"mcpServers": {}})));
        assert!(!config_has_nanocua(&json!({"nanocua": {"command": "x"}})));
        assert!(!config_has_nanocua(&json!({"mcpServers": ["nanocua"]})));
        assert!(!config_has_nanocua(&json!("nanocua")));
    }

    #[test]
    fn claude_has_its_own_from_user_project_or_mcp_json() {
        let cwd = Path::new("/work/synthetic-app");
        let user_top = json!({"mcpServers": {"nanocua": {"command": "x"}}});
        let user_project = json!({"projects": {"/work/synthetic-app": {"mcpServers": {"nanocua": {"command": "x"}}}}});
        let other_project =
            json!({"projects": {"/work/other": {"mcpServers": {"nanocua": {"command": "x"}}}}});
        let project_file = json!({"mcpServers": {"nanocua": {"command": "x"}}});
        assert!(claude_has_own(Some(&user_top), None, cwd));
        assert!(claude_has_own(Some(&user_project), None, cwd));
        assert!(!claude_has_own(Some(&other_project), None, cwd));
        assert!(claude_has_own(None, Some(&project_file), cwd));
        assert!(!claude_has_own(None, None, cwd));
        assert!(!claude_has_own(
            Some(&json!({"mcpServers": {"files": {"command": "f"}}})),
            None,
            cwd
        ));
    }

    #[test]
    fn graff_has_its_own_when_the_app_is_where_graff_looks() {
        let home = tempfile::tempdir().unwrap();
        let system = tempfile::tempdir().unwrap();
        assert!(!graff_has_own(home.path(), system.path()));
        let exe = |root: &Path| root.join("nanocua.app/Contents/MacOS/nanocua");
        let in_home = exe(&home.path().join("Applications"));
        std::fs::create_dir_all(in_home.parent().unwrap()).unwrap();
        std::fs::write(&in_home, b"").unwrap();
        assert!(graff_has_own(home.path(), system.path()));
        std::fs::remove_file(&in_home).unwrap();
        let in_system = exe(system.path());
        std::fs::create_dir_all(in_system.parent().unwrap()).unwrap();
        std::fs::write(&in_system, b"").unwrap();
        assert!(graff_has_own(home.path(), system.path()));
    }

    #[test]
    fn the_acp_entry_runs_harness_mcp_computer_for_the_chat() {
        let entry = acp_entry(
            Path::new("/opt/harness"),
            "chat-1",
            Some("27700"),
            Some("tok"),
        );
        assert_eq!(entry["name"], SERVER_NAME);
        assert_eq!(entry["command"], "/opt/harness");
        assert_eq!(entry["args"], json!(["mcp", "computer"]));
        let env = entry["env"].as_array().unwrap();
        let get = |k: &str| {
            env.iter()
                .find(|e| e["name"] == k)
                .map(|e| e["value"].as_str().unwrap().to_owned())
        };
        assert_eq!(get("HARNESS_CHAT_ID").as_deref(), Some("chat-1"));
        assert_eq!(get("HARNESS_IPC_PORT").as_deref(), Some("27700"));
        assert_eq!(get("HARNESS_IPC_TOKEN").as_deref(), Some("tok"));
        assert_eq!(get("HARNESS_COMPUTER_USE").as_deref(), Some("1"));
        let bare = acp_entry(Path::new("/opt/harness"), "chat-1", None, None);
        assert_eq!(bare["env"].as_array().unwrap().len(), 2, "{bare}");
    }

    #[test]
    fn claudes_config_names_nanocua_and_carries_no_token() {
        let text = claude_mcp_config(Path::new("/opt/harness"), "chat-2", Some("27700"));
        let v: Value = serde_json::from_str(&text).unwrap();
        let server = &v["mcpServers"][SERVER_NAME];
        assert_eq!(server["command"], "/opt/harness");
        assert_eq!(server["args"], json!(["mcp", "computer"]));
        assert_eq!(server["env"]["HARNESS_CHAT_ID"], "chat-2");
        assert_eq!(server["env"]["HARNESS_IPC_PORT"], "27700");
        assert_eq!(server["env"]["HARNESS_COMPUTER_USE"], "1");
        assert!(!text.contains("TOKEN"), "{text}");
        assert_eq!(v["mcpServers"].as_object().unwrap().len(), 1);
    }
}

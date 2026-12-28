//! Opt-in ACP agents on this computer. No real CLI, account, or home directory.
use harness_adapters::install::manual_command;
use harness_engine::registry::{default_on, parse_harness_id};
use harness_proto::HarnessId;

#[derive(serde::Deserialize)]
struct Agent<'a> {
    id: &'a str,
    name: &'a str,
    executable: &'a str,
    package: Option<&'a str>,
}

fn agents() -> [Agent<'static>; 3] {
    serde_json::from_str(include_str!(
        "../../../protocol/desktop/registry-agent.json"
    ))
    .unwrap()
}

fn agent(raw: &str) -> HarnessId {
    parse_harness_id(raw).unwrap_or_else(|| panic!("missing agent {raw}"))
}

#[test]
fn registry_agent_ids_and_installation() {
    for Agent {
        id: raw, package, ..
    } in agents()
    {
        let id = agent(raw);
        assert_eq!(serde_json::to_value(id).unwrap(), raw);
        assert!(!default_on(id), "{raw}");
        match package {
            Some(pin) => assert!(
                manual_command(id)
                    .unwrap()
                    .split_whitespace()
                    .any(|word| word == pin),
                "{raw}"
            ),
            None => assert!(manual_command(id).is_none()),
        }
    }
}

#[cfg(unix)]
mod launch {
    use super::*;
    use futures::TryStreamExt;
    use harness_adapters::{CancellationToken, RunControls};
    use harness_engine::registry::default_registry;
    use harness_proto::{AgentEvent, DoneStatus, RunRequest, SandboxLevel};
    use std::{
        env, fs, os::unix::fs::PermissionsExt, path::Path, process::Command, time::Duration,
    };
    use tokio::sync::{mpsc, oneshot};

    // Each case gets a fresh process. No global env edits or cross-case discovery caches.
    fn isolated(test: &str, case: &str, args: Option<&str>) {
        let temp = tempfile::tempdir().unwrap();
        let dir = temp.path();
        let cli = dir.join("Synthetic Agent");
        fs::copy(
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../harness/tests/fixtures/fake-acp.sh"),
            &cli,
        )
        .unwrap();
        fs::set_permissions(&cli, fs::Permissions::from_mode(0o755)).unwrap();
        fs::write(dir.join(".record-session"), "").unwrap();
        let mut child = Command::new(env::current_exe().unwrap());
        child
            .args(["--exact", &format!("launch::{test}"), "--nocapture"])
            .current_dir(dir)
            .env_clear()
            .env("HOME", dir)
            .env("HARNESS_NO_LOGIN_SHELL", "1")
            .env("HARNESS_DATA_DIR", dir)
            .env("PATH", "/usr/bin:/bin")
            .env("NANOHARNESS_TEST_REGISTRY_AGENT_CASE", case);
        for row in agents() {
            match (row.id, case) {
                ("local-acp", "absent") => {}
                ("local-acp", "relative") => {
                    child.env(row.executable, "./Synthetic Agent");
                }
                _ => {
                    child.env(row.executable, &cli);
                }
            }
        }
        if let Some(args) = args {
            child.env("CODEGRAFF_ACP_ARGS", args);
        }
        let output = child.output().unwrap();
        assert!(
            output.status.success() && dir.join(".checked").exists(),
            "{case}: {}\n{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
    }

    #[test]
    fn registry_agent_unavailable() {
        if env::var_os("NANOHARNESS_TEST_REGISTRY_AGENT_CASE").is_none() {
            for (case, args) in [
                ("absent", None),
                ("relative", None),
                ("string", Some(r#""--profile demo""#)),
                ("mixed", Some(r#"["--profile", 3]"#)),
                ("embedded-nul", Some(r#"["one\u0000two"]"#)),
                ("invalid", Some("[")),
            ] {
                isolated("registry_agent_unavailable", case, args);
            }
            return;
        }
        let id = agent("local-acp");
        let registry = default_registry();
        let row = registry
            .descriptors()
            .into_iter()
            .find(|row| row.id == id)
            .unwrap();
        assert!(!row.installed && !row.can_install);
        assert!(registry.set_enabled(id, true).is_err());
        assert!(!registry.enabled_set().contains(&id));
        assert!(!Path::new(".argv").exists());
        fs::write(".checked", "").unwrap();
    }

    fn turn(id: HarnessId, dir: &Path) -> (RunRequest, RunControls) {
        let request = RunRequest {
            turn_origin: Default::default(),
            prompt: "scenario:happy".into(),
            harness: Some(id),
            model: None,
            reasoning: None,
            model_options: Default::default(),
            cwd: dir.to_str().unwrap().into(),
            sandbox: SandboxLevel::WorkspaceWrite,
            auto_approve: false,
            attachments: vec![],
            worktree: None,
            resume: None,
            prompt_quotes: vec![],
        };
        let controls = RunControls {
            origin: None,
            request_input: Box::new(|_| {
                let (tx, rx) = oneshot::channel();
                let _ = tx.send(vec![]);
                rx
            }),
            steering: mpsc::channel(1).1,
            interrupt: CancellationToken::new(),
            mcp_servers: vec![],
        };
        (request, controls)
    }

    #[tokio::test]
    async fn registry_agent_requires_current_opt_in() {
        let Ok(case) = env::var("NANOHARNESS_TEST_REGISTRY_AGENT_CASE") else {
            isolated("registry_agent_requires_current_opt_in", "initial", None);
            isolated("registry_agent_requires_current_opt_in", "revoked", None);
            return;
        };
        let dir = env::current_dir().unwrap();
        let registry = default_registry();
        registry.load_prefs(&dir);
        for row in agents() {
            let id = agent(row.id);
            if case == "revoked" {
                // Keep a second agent active so Settings allows this one to be turned off.
                let other = agents()
                    .into_iter()
                    .find(|other| other.id != row.id)
                    .unwrap();
                registry.set_enabled(agent(other.id), true).unwrap();
                registry.set_enabled(id, true).unwrap();
            }
            let cached = registry.resolve(id).unwrap();
            if case == "revoked" {
                assert!(registry.enabled_set().contains(&id));
                registry.set_enabled(id, false).unwrap();
            }
            assert!(!registry.enabled_set().contains(&id));
            let (request, controls) = turn(id, &dir);
            tokio::time::timeout(Duration::from_secs(10), async {
                assert!(
                    cached.models().await.is_err(),
                    "{case} {} listed models",
                    row.name
                );
                assert!(
                    cached.commands().await.is_err(),
                    "{case} {} listed commands",
                    row.name
                );
                assert!(
                    cached.commands_for(&dir).await.is_err(),
                    "{case} {} listed workspace commands",
                    row.name
                );
                assert!(
                    !dir.join(".argv").exists(),
                    "{case} {} launched for discovery",
                    row.name
                );
                assert!(
                    cached.run(request, controls).await.is_err(),
                    "{case} {} accepted a run",
                    row.name
                );
                assert!(
                    !dir.join(".argv").exists(),
                    "{case} {} launched on send",
                    row.name
                );
            })
            .await
            .expect("a disabled adapter must refuse without waiting for a subprocess");
        }
        fs::write(".checked", "").unwrap();
    }

    #[tokio::test]
    async fn registry_agent_session() {
        let Ok(case) = env::var("NANOHARNESS_TEST_REGISTRY_AGENT_CASE") else {
            isolated(
                "registry_agent_session",
                "args",
                Some(r#"["--profile","Demo Notes","$HOME","*.note","a;b","café"]"#),
            );
            isolated("registry_agent_session", "defaults", None);
            return;
        };
        let dir = env::current_dir().unwrap();
        let registry = default_registry();
        registry.load_prefs(&dir);
        for Agent {
            id: raw,
            name,
            package: pin,
            ..
        } in agents()
        {
            if case == "defaults" && pin.is_some() {
                continue;
            }
            let id = agent(raw);
            let row = registry
                .descriptors()
                .into_iter()
                .find(|row| row.id == id)
                .unwrap();
            assert_eq!(row.name, name);
            assert!(row.installed, "{raw}");
            assert_eq!(row.enabled, Some(false));
            registry.set_enabled(id, true).unwrap();
            let reloaded = default_registry();
            reloaded.load_prefs(&dir);
            assert!(reloaded.enabled_set().contains(&id));
            assert!(!Path::new(".argv").exists(), "settings launched {raw}");
            let harness = reloaded.resolve(id).unwrap();
            assert_eq!(harness.id(), id);
            assert_eq!(harness.display_name(), name);
            let (request, controls) = turn(id, &dir);
            let events = tokio::time::timeout(Duration::from_secs(10), async {
                harness
                    .run(request, controls)
                    .await
                    .unwrap()
                    .try_collect::<Vec<_>>()
                    .await
                    .unwrap()
            })
            .await
            .expect("ACP turn completed in time");
            assert!(
                events.contains(&AgentEvent::TextDelta {
                    text: "Hello".into()
                }),
                "{raw}: {events:?}"
            );
            assert!(
                matches!(
                    events.last(),
                    Some(AgentEvent::Done {
                        status: DoneStatus::Completed,
                        ..
                    })
                ),
                "{raw}: {events:?}"
            );
            let argv = fs::read_to_string(".argv").unwrap();
            let expected: &[&str] = match (pin, case.as_str()) {
                (Some(_), _) => &["--acp"],
                (None, "args") => &["--profile", "Demo Notes", "$HOME", "*.note", "a;b", "café"],
                _ => &[],
            };
            assert_eq!(argv.lines().skip(1).collect::<Vec<_>>(), expected, "{raw}");
            fs::remove_file(".argv").unwrap();
        }
        fs::write(".checked", "").unwrap();
    }
}

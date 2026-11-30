//! Exercise the real adapter's child launches against Graff's two-part v2
//! gate: both initialize(version=2) and GRAFF_ACP_V2=1 are required.

use super::*;

const CASE: &str = "HARNESS_TEST_ACP_PREVIEW_ENV_CASE";

/// Isolate the parent's environment without changing the test runner's global
/// environment while other integration tests are running in parallel.
fn isolated(case: &str, parent_gate: Option<&str>) {
    let home = tempfile::tempdir().unwrap();
    let mut cmd = std::process::Command::new(std::env::current_exe().unwrap());
    cmd.arg("--exact")
        .arg("preview::environment::preview_env_scenario")
        .arg("--nocapture")
        .env(CASE, case)
        .env("HOME", home.path())
        .env("HARNESS_NO_LOGIN_SHELL", "1")
        .env("HARNESS_GRAFF_AUTO_UPDATE", "0")
        .env("HARNESS_CODEDB_AUTO_INSTALL", "0");
    match parent_gate {
        Some(value) => {
            cmd.env("GRAFF_ACP_V2", value);
        }
        None => {
            cmd.env_remove("GRAFF_ACP_V2");
        }
    }
    let output = cmd.output().unwrap();
    assert!(
        output.status.success(),
        "isolated scenario {case} failed:\n{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr),
    );
}

#[test]
fn preview_env_toggle_is_scoped_to_its_graff_child() {
    isolated("sequence", None);
}

#[test]
fn preview_env_explicit_opt_in_overrides_parent_zero() {
    isolated("selected", Some("0"));
}

#[test]
fn preview_env_parent_one_is_a_positive_control() {
    isolated("selected", Some("1"));
}

#[test]
fn preview_env_non_graff_adapters_ignore_the_graff_selector() {
    isolated("other-adapters", None);
}

#[test]
fn preview_env_downgrade_respawns_without_the_opt_in() {
    // Even an inherited 1 must not leak into the fresh v1 process.
    isolated("downgrade", Some("1"));
}

async fn completed(harness: &AcpHarness, request: RunRequest) {
    let (controls, steering, _) = controls();
    let mut stream = harness.run(request, controls).await.expect("run starts");
    let (status, error) = tokio::time::timeout(Duration::from_secs(10), async {
        while let Some(event) = stream.next().await {
            if let AgentEvent::Done { status, error, .. } = event.expect("stream event") {
                return (status, error);
            }
        }
        panic!("run ended without Done");
    })
    .await
    .expect("run finished in time");
    drop(steering);
    drop(stream);
    assert_eq!((status, error), (DoneStatus::Completed, None));
}

fn select_preview(request: &mut RunRequest) {
    request
        .model_options
        .insert("harnessAcpV2Preview".into(), serde_json::json!(true));
}

#[tokio::test]
async fn preview_env_scenario() {
    let Ok(case) = std::env::var(CASE) else {
        return;
    };
    let parent_gate = std::env::var_os("GRAFF_ACP_V2");
    match case.as_str() {
        "sequence" => {
            let (root, _, mut req) = fixture("env-graff", false);
            let harness = AcpHarness::graff().with_executable(root.path().join("agent.py"));
            assert!(harness.supports_steering_for(&req));
            completed(&harness, req.clone()).await;
            select_preview(&mut req);
            assert!(!harness.supports_steering_for(&req));
            completed(&harness, req.clone()).await;
            assert_eq!(std::env::var_os("GRAFF_ACP_V2"), parent_gate);
            req.model_options.clear();
            assert!(harness.supports_steering_for(&req));
            completed(&harness, req).await;
            assert_eq!(
                traffic(&root),
                concat!(
                    "child-env <unset>\ninitialize 1\nsession/new\nsession/prompt v1\n",
                    "child-env 1\ninitialize 2\nsession/new\nsession/prompt v2\n",
                    "child-env <unset>\ninitialize 1\nsession/new\nsession/prompt v1\n",
                ),
                "only the opted-in Graff child should get v2"
            );
        }
        "selected" => {
            let (root, _, mut req) = fixture("env-graff", false);
            let harness = AcpHarness::graff().with_executable(root.path().join("agent.py"));
            select_preview(&mut req);
            completed(&harness, req).await;
            assert_eq!(std::env::var_os("GRAFF_ACP_V2"), parent_gate);
            assert_eq!(
                traffic(&root),
                "child-env 1\ninitialize 2\nsession/new\nsession/prompt v2\n",
                "the selected Graff child must receive the gate"
            );
        }
        "other-adapters" => {
            for (name, adapter) in [
                ("Grok", AcpHarness::grok()),
                ("Devin", AcpHarness::devin()),
                ("Hermes", AcpHarness::hermes()),
                ("Antigravity", AcpHarness::antigravity()),
                ("Exo", AcpHarness::exo()),
            ] {
                let (root, _, mut req) = fixture("env-other", false);
                let harness = adapter.with_executable(root.path().join("agent.py"));
                select_preview(&mut req);
                assert!(harness.supports_steering_for(&req), "{name}");
                completed(&harness, req).await;
                assert_eq!(
                    traffic(&root),
                    "child-env <unset>\ninitialize 1\nsession/new\nsession/prompt v1\n",
                    "{name} must remain on v1"
                );
            }
            assert_eq!(std::env::var_os("GRAFF_ACP_V2"), parent_gate);
        }
        "downgrade" => {
            let (root, _, mut req) = fixture("env-legacy", false);
            let harness = AcpHarness::graff().with_executable(root.path().join("agent.py"));
            select_preview(&mut req);
            completed(&harness, req).await;
            assert_eq!(std::env::var_os("GRAFF_ACP_V2"), parent_gate);
            let actual = traffic(&root);
            let v1_without_flag = concat!(
                "child-env 1\ninitialize 2\n",
                "child-env <unset>\ninitialize 1\nsession/new\nsession/prompt v1\n"
            );
            let v1_with_gate_closed = concat!(
                "child-env 1\ninitialize 2\n",
                "child-env 0\ninitialize 1\nsession/new\nsession/prompt v1\n"
            );
            assert!(
                actual == v1_without_flag || actual == v1_with_gate_closed,
                "downgrade must start a fresh v1 child without the opt-in; got:\n{actual}"
            );
        }
        _ => panic!("unknown synthetic scenario"),
    }
}

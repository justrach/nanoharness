//! OS-env gates for product telemetry, crash uploads, and background network
//! (update checks, npm prewarm, catalog pings). Rules:
//! `protocol/privacy-killswitch.json`.

pub use harness_proto::privacy::{
    Decision, assert_protocol_vectors, background_network_from_os, blocked_message,
    blocked_message_from_os, decide, decide_from_os, flag_on,
};

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn killswitch_matches_protocol_vectors() {
        assert_protocol_vectors();
    }

    #[test]
    fn do_not_track_writes_no_telemetry_id_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("telemetry-id");
        write_telemetry_id_if_allowed(&path, true, |key| {
            (key == "DO_NOT_TRACK").then(|| "1".into())
        });
        assert!(
            !path.exists(),
            "this fails on main: DO_NOT_TRACK=1 must not create a telemetry ID file"
        );
        write_telemetry_id_if_allowed(&path, false, |_| None);
        assert!(
            !path.exists(),
            "opt-out must not create a telemetry ID file"
        );
    }

    /// Background network entry points and the killswitch each must consult:
    /// (file under `crates/`, where the entry starts, the token it must hold).
    /// The body runs to the next `fn` item or `methods::` match arm, so
    /// removing a gate fails `every_background_entry_point_consults_the_killswitch`.
    const GATED: &[(&str, &str, &str)] = &[
        (
            "engine/src/dictation.rs",
            // Every `start_download*` delegates here, the only place that spawns `run_download_task`.
            "pub async fn start_download_with_env_for(",
            "privacy::blocked_message",
        ),
        (
            "engine/src/lib.rs",
            // Both startup paths share the gate in the worker launcher.
            "pub fn start_background_services(",
            "self.start_background_services_with(",
        ),
        (
            "engine/src/lib.rs",
            "fn start_background_services_with(",
            "privacy::background_network_from_os()",
        ),
        (
            "engine/src/harness_updates.rs",
            "pub fn start(&self)",
            "privacy::background_network_from_os()",
        ),
        (
            "engine/src/harness_updates.rs",
            "pub fn recheck_changed_binaries_soon(",
            "privacy::background_network_from_os()",
        ),
        (
            "engine/src/repos.rs",
            "pub async fn history_avatar_urls(",
            "privacy::background_network_from_os()",
        ),
        (
            "engine/src/rpc.rs",
            "fn updater(&self)",
            "privacy::blocked_message_from_os(\"Update checks\")",
        ),
        (
            "engine/src/rpc.rs",
            "methods::CHECK_HARNESS_UPDATES => {",
            "privacy::blocked_message_from_os(\"Agent update checks\")",
        ),
        (
            "harness/src/acp/mod.rs",
            "pub fn prewarm_managed_adapters(",
            "privacy::background_network_from_os()",
        ),
        (
            "harness/src/codedb_bundle.rs",
            "pub fn maybe_check_soon(",
            "privacy::background_network_from_os()",
        ),
        (
            "harness/src/codedb_bundle.rs",
            "pub async fn keep_current(",
            "privacy::background_network_from_os()",
        ),
        (
            "harness/src/graff_bundle.rs",
            "pub fn maybe_check_soon(",
            "privacy::background_network_from_os()",
        ),
    ];

    /// Every other source file that builds an HTTP or WebSocket client, and why
    /// the killswitch leaves it alone (the PR's line: product network a person
    /// asked for or signed in to). A new file that builds one fails
    /// `every_http_client_is_classified` until it is gated or listed here.
    const PRODUCT: &[(&str, &str)] = &[
        (
            "engine/src/agent_accounts.rs",
            "agent sign-in and usage the accounts screen asks for",
        ),
        ("engine/src/auth.rs", "CodeGraff sign-in and token refresh"),
        (
            "engine/src/browse_link/mod.rs",
            "the paired local browser, at the user's request",
        ),
        ("engine/src/chat2_host.rs", "signed-in chat sync"),
        (
            "engine/src/codegraff_auth.rs",
            "signed-in account, sandboxes and artifacts",
        ),
        ("engine/src/diff_sync.rs", "signed-in diff sync"),
        ("engine/src/doc_host.rs", "signed-in session sync"),
        ("engine/src/flint.rs", "loopback model server"),
        (
            "engine/src/graff_usage.rs",
            "usage the accounts screen asks for",
        ),
        ("engine/src/http_error.rs", "error formatting helper"),
        ("engine/src/localhost_view/browser.rs", "loopback preview"),
        (
            "engine/src/mcp_apps.rs",
            "MCP servers the user configured, when they list or open an app",
        ),
        (
            "engine/src/model_download.rs",
            "model weights, only when the user starts a download",
        ),
        ("engine/src/simulators/mod.rs", "loopback simulator helper"),
        (
            "engine/src/workspace_host.rs",
            "signed-in workspace registry sync",
        ),
        (
            "harness/src/archive_install.rs",
            "agent install the user starts",
        ),
        (
            "harness/src/graff_beta.rs",
            "graff beta install the user starts",
        ),
        ("harness/src/opencode/mod.rs", "loopback agent server"),
        ("sync/src/dial.rs", "signed-in relay"),
    ];

    fn crates_dir() -> std::path::PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .expect("crates/")
            .to_path_buf()
    }

    fn entry_body<'a>(text: &'a str, start: &str) -> Option<&'a str> {
        let at = text.find(start)?;
        let rest = &text[at + start.len()..];
        let end = [
            "\n    pub fn ",
            "\n    fn ",
            "\n    pub async fn ",
            "\n    async fn ",
            "\npub fn ",
            "\nfn ",
            "\npub async fn ",
            "\nasync fn ",
            "\n            methods::",
        ]
        .iter()
        .filter_map(|marker| rest.find(marker))
        .min()
        .unwrap_or(rest.len());
        Some(&rest[..end])
    }

    #[test]
    fn every_background_entry_point_consults_the_killswitch() {
        let root = crates_dir();
        for (file, start, token) in GATED {
            let text =
                std::fs::read_to_string(root.join(file)).unwrap_or_else(|e| panic!("{file}: {e}"));
            let body = entry_body(&text, start)
                .unwrap_or_else(|| panic!("{file}: `{start}` moved; update GATED"));
            assert!(
                body.contains(token),
                "{file}: `{start}` no longer consults `{token}`"
            );
        }
    }

    fn rust_files(dir: &Path, out: &mut Vec<std::path::PathBuf>) {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_dir() {
                rust_files(&path, out);
            } else if path.extension().is_some_and(|ext| ext == "rs") {
                out.push(path);
            }
        }
    }

    #[test]
    fn every_http_client_is_classified() {
        let root = crates_dir();
        let mut files = Vec::new();
        for dir in ["engine/src", "harness/src", "sync/src"] {
            rust_files(&root.join(dir), &mut files);
        }
        assert!(files.len() > 50, "walked {} files", files.len());
        let mut unclassified = Vec::new();
        for path in files {
            let rel = path
                .strip_prefix(&root)
                .unwrap()
                .to_string_lossy()
                .replace('\\', "/");
            let name = path.file_name().unwrap().to_string_lossy();
            if name == "tests.rs" || name.ends_with("_tests.rs") || rel == "engine/src/privacy.rs" {
                continue;
            }
            let text = std::fs::read_to_string(&path).unwrap_or_default();
            if !(text.contains("reqwest::Client") || text.contains("connect_async")) {
                continue;
            }
            let gated = GATED.iter().any(|(file, _, _)| *file == rel);
            let product = PRODUCT.iter().any(|(file, _)| *file == rel);
            if !gated && !product {
                unclassified.push(rel);
            }
        }
        assert!(
            unclassified.is_empty(),
            "gate these HTTP/WebSocket clients with the privacy killswitch or list them in PRODUCT with a reason: {unclassified:?}"
        );
    }

    #[test]
    fn blocked_messages_name_the_variable() {
        assert_eq!(blocked_message("Update checks", |_| None), None);
        assert_eq!(
            blocked_message("Update checks", |key| (key == "HARNESS_OFFLINE")
                .then(|| "1".into()))
            .as_deref(),
            Some("Update checks are off because HARNESS_OFFLINE is on.")
        );
    }

    fn write_telemetry_id_if_allowed(
        path: &Path,
        consent: bool,
        get: impl FnMut(&str) -> Option<String>,
    ) {
        if !decide(consent, false, get).create_telemetry_id {
            return;
        }
        std::fs::write(path, "should-not-exist-under-dnt").unwrap();
    }
}

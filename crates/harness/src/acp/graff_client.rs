//! Graff uses `GRAFF_HOST_APP` for the gateway's `X-Codegraff-App` header.
//! A Graff process launched inside another agent inherits that agent's label.
//! Only a direct Graff launch also gets the device name configured in Harness.

use std::sync::RwLock;

use crate::{HarnessId, process::Command};

static DEVICE_NAME: RwLock<Option<String>> = RwLock::new(None);

/// The name this computer shows in Harness (boot, and after a local rename).
pub fn set_device_name(name: &str) {
    let name = name.trim();
    if let Ok(mut slot) = DEVICE_NAME.write() {
        *slot = (!name.is_empty()).then(|| name.to_string());
    }
}

fn tags_disabled(value: &str) -> bool {
    let value = value.trim();
    value == "0" || value.eq_ignore_ascii_case("off") || value.eq_ignore_ascii_case("false")
}

/// Fixed labels keep paths, prompts and session identifiers out of the tag.
fn env(launcher: HarnessId, title_only: bool) -> Vec<(&'static str, String)> {
    if std::env::var("GRAFF_CLIENT_TAGS").is_ok_and(|value| tags_disabled(&value)) {
        return Vec::new();
    }
    let label = match launcher {
        HarnessId::Graff if title_only => "graff title",
        HarnessId::Graff => "graff",
        HarnessId::ClaudeCode => "claude",
        HarnessId::Codex => "codex",
        HarnessId::Cursor => "cursor",
        HarnessId::Opencode => "opencode",
        HarnessId::Pi => "pi",
        HarnessId::Grok => "grok",
        HarnessId::Devin => "devin",
        HarnessId::Hermes => "hermes",
        HarnessId::Antigravity => "antigravity",
        HarnessId::Exo => "exo",
        HarnessId::Gemini => "gemini",
        HarnessId::GithubCopilotCli => "github-copilot-cli",
        HarnessId::LocalAcp => "local-acp",
        HarnessId::Mock => return Vec::new(),
    };
    let mut vars = vec![(
        "GRAFF_HOST_APP",
        format!("harness/{} {label}", env!("CARGO_PKG_VERSION")),
    )];
    if launcher == HarnessId::Graff
        && let Some(name) = DEVICE_NAME.read().ok().and_then(|slot| slot.clone())
    {
        vars.push(("GRAFF_DEVICE_NAME", name));
    }
    vars.retain(|(key, _)| std::env::var_os(key).is_none());
    vars
}

pub(crate) fn apply(cmd: &mut Command, launcher: HarnessId, title_only: bool) {
    for (key, value) in env(launcher, title_only) {
        cmd.env(key, value);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn client_tag_opt_out_values() {
        for value in ["off", " OFF ", "0", " false ", "FaLsE"] {
            assert!(tags_disabled(value), "{value:?}");
        }
        for value in ["", "on", "1", "true", "office"] {
            assert!(!tags_disabled(value), "{value:?}");
        }
    }

    #[test]
    fn graff_gets_the_harness_version_and_device_name() {
        set_device_name("  Work laptop ");
        let vars = env(HarnessId::Graff, false);
        if std::env::var("GRAFF_CLIENT_TAGS").is_ok_and(|v| tags_disabled(&v)) {
            set_device_name("");
            assert!(vars.is_empty());
            return;
        }
        if std::env::var_os("GRAFF_HOST_APP").is_none() {
            let app = vars.iter().find(|(k, _)| *k == "GRAFF_HOST_APP").unwrap();
            assert_eq!(
                app.1,
                concat!("harness/", env!("CARGO_PKG_VERSION"), " graff")
            );
        }
        if std::env::var_os("GRAFF_DEVICE_NAME").is_none() {
            let device = vars
                .iter()
                .find(|(k, _)| *k == "GRAFF_DEVICE_NAME")
                .unwrap();
            assert_eq!(device.1, "Work laptop");
        }
        set_device_name("");
        assert!(
            env(HarnessId::Graff, false)
                .iter()
                .all(|(k, _)| *k != "GRAFF_DEVICE_NAME")
        );
    }
}

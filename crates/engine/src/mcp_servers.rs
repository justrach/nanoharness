//! graff's MCP servers on this device, for the MCP servers settings page and
//! the TUI's `/mcp`: `graff mcp status|reconnect|enable|disable|login`, run
//! with the graff home this engine signs graff in under and in the project
//! folder whose `.mcp.json` counts. The page's Add server reads a paste
//! (`harness_proto::mcp_paste`), shows it, and on confirmation writes it
//! with `graff mcp add -`; Remove edits the one config file itself.
//!
//! Harness starts a new graff for every run, so nothing here holds an MCP
//! connection. A reconnect is a fresh handshake that refreshes the server's
//! cached tools, which is what the next turn starts from.

use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Duration;

use harness_proto::mcp_paste::{
    MASK, McpAddPreview, McpAddPreviewReply, McpPasteError, McpPasteErrorCode, McpServerDraft,
    McpServerScope, bad_name_error, parse_mcp_paste, preview_notes, valid_server_name,
};
use harness_proto::{McpServerList, McpServerRow, McpServerVerb};

use crate::EngineError;

const STATUS_TIMEOUT: Duration = Duration::from_secs(60);
/// Every server's handshake runs concurrently; `npx` servers can take a while
/// to download the first time.
const RECONNECT_TIMEOUT: Duration = Duration::from_secs(150);
/// A person finishing an OAuth page in the browser.
const LOGIN_TIMEOUT: Duration = Duration::from_secs(300);

/// Every configured server, from config and caches alone (nothing starts).
pub async fn list(
    graff_home: &Path,
    cwd: Option<&Path>,
    names: &[String],
) -> Result<Vec<McpServerRow>, EngineError> {
    let out = run("status", names, graff_home, cwd, STATUS_TIMEOUT).await?;
    parse(&out)
}

/// Apply `verb` and return the affected rows. `name` None is only valid for
/// a reconnect, which then checks every switched-on server.
pub async fn act(
    graff_home: &Path,
    cwd: Option<&Path>,
    verb: McpServerVerb,
    name: Option<String>,
) -> Result<Vec<McpServerRow>, EngineError> {
    let names: Vec<String> = name.into_iter().collect();
    if names.is_empty() && verb != McpServerVerb::Reconnect {
        return Err(EngineError::Other(format!(
            "Say which MCP server to {}.",
            verb.as_str()
        )));
    }
    match verb {
        McpServerVerb::Login => {
            run("login", &names, graff_home, cwd, LOGIN_TIMEOUT).await?;
            list(graff_home, cwd, &names).await
        }
        McpServerVerb::Reconnect => {
            parse(&run("reconnect", &names, graff_home, cwd, RECONNECT_TIMEOUT).await?)
        }
        McpServerVerb::Enable | McpServerVerb::Disable => {
            parse(&run(verb.as_str(), &names, graff_home, cwd, STATUS_TIMEOUT).await?)
        }
    }
}

async fn run(
    verb: &str,
    names: &[String],
    graff_home: &Path,
    cwd: Option<&Path>,
    timeout: Duration,
) -> Result<String, EngineError> {
    let cwd = cwd.filter(|dir| dir.is_dir());
    let mut command = harness_adapters::graff_mcp_command(verb, names, cwd)
        .await
        .map_err(resolve_failed)?;
    command
        .stdin(harness_adapters::process::Stdio::null())
        .kill_on_drop(true);
    // graff finds its MCP config, caches and sign-ins from HOME.
    #[cfg(unix)]
    command.env("HOME", graff_home);
    #[cfg(not(unix))]
    let _ = graff_home;
    let output = tokio::time::timeout(timeout, command.output())
        .await
        .map_err(|_| EngineError::Other(format!("graff mcp {verb} did not finish in time.")))?
        .map_err(|err| EngineError::Other(format!("Could not run graff mcp {verb}: {err}")))?;
    let stdout = String::from_utf8_lossy(&output.stdout).into_owned();
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        let last = stderr
            .lines()
            .chain(stdout.lines())
            .rev()
            .find(|l| !l.trim().is_empty())
            .unwrap_or("graff exited with an error");
        return Err(EngineError::Other(last.trim().to_string()));
    }
    Ok(stdout)
}

/// The rows from `--json` output. An older graff prints its usage text
/// instead, which is not JSON.
pub fn parse(stdout: &str) -> Result<Vec<McpServerRow>, EngineError> {
    let json = stdout.lines().find(|l| l.trim_start().starts_with('{'));
    json.and_then(|line| serde_json::from_str::<McpServerList>(line).ok())
        .map(|list| list.servers)
        .ok_or_else(|| {
            EngineError::Other(
                "This graff can't list MCP servers yet. Update graff to manage them here.".into(),
            )
        })
}

/// Previews the page has shown and not yet confirmed, by `previewId`: what
/// was shown is exactly what `add` writes, and the secrets never go back to
/// the desktop. In memory only (never synced or saved); single use; at most
/// [`PENDING_ADDS_KEPT`], oldest dropped first.
#[derive(Default)]
pub struct PendingAdds {
    kept: Mutex<VecDeque<PendingAdd>>,
}

/// One preview's drafts, where they go, and the folder graff runs in. No
/// `Debug`: the drafts hold the secrets.
struct PendingAdd {
    id: String,
    scope: McpServerScope,
    cwd: Option<PathBuf>,
    drafts: Vec<McpServerDraft>,
}

/// How many unconfirmed previews the engine keeps.
pub const PENDING_ADDS_KEPT: usize = 16;

impl PendingAdds {
    pub fn new() -> Self {
        Self::default()
    }

    fn keep(&self, add: PendingAdd) {
        let mut kept = self.kept.lock().unwrap_or_else(|e| e.into_inner());
        kept.push_back(add);
        while kept.len() > PENDING_ADDS_KEPT {
            kept.pop_front();
        }
    }

    /// The preview `id`, taken out: a second confirmation finds nothing.
    fn take(&self, id: &str) -> Option<PendingAdd> {
        let mut kept = self.kept.lock().unwrap_or_else(|e| e.into_inner());
        let at = kept.iter().position(|p| p.id == id)?;
        kept.remove(at)
    }
}

const EXPIRED: &str = "This preview has expired or was already added. Paste it again.";
const PICK_A_PROJECT: &str =
    "Pick a project first: a project-level server is saved in its .mcp.json.";
/// How a user-level config file is named to a person.
const USER_FILE: &str = "~/.codegraff/mcp.json";
/// `graff mcp add` saves, then connects to check the server.
const ADD_TIMEOUT: Duration = RECONNECT_TIMEOUT;

/// `PreviewMcpServer`: reads the paste, checks its names against what is
/// configured (graff's status, nothing starts), and keeps the drafts under a
/// new preview id. A paste that doesn't read is a `Problem`, not an error.
pub async fn preview_add(
    graff_home: &Path,
    cwd: Option<&Path>,
    text: &str,
    name: Option<&str>,
    scope: McpServerScope,
    pending: &PendingAdds,
) -> Result<McpAddPreviewReply, EngineError> {
    let saved_to = match (scope, cwd) {
        (McpServerScope::Project, None) => return Err(EngineError::Other(PICK_A_PROJECT.into())),
        (McpServerScope::Project, Some(dir)) => dir.join(".mcp.json").display().to_string(),
        (McpServerScope::User, _) => USER_FILE.to_string(),
    };
    let drafts = match parse_mcp_paste(text, name) {
        Ok(drafts) => drafts,
        Err(problem) => return Ok(McpAddPreviewReply::Problem { problem }),
    };
    let configured = list(graff_home, cwd, &[]).await?;
    if let Some(problem) = name_taken(&drafts, &configured) {
        return Ok(McpAddPreviewReply::Problem { problem });
    }
    let preview = McpAddPreview {
        preview_id: format!("p-{}", crate::new_id()),
        scope,
        saved_to,
        servers: drafts.iter().map(McpServerDraft::preview).collect(),
        notes: preview_notes(&drafts, scope),
    };
    pending.keep(PendingAdd {
        id: preview.preview_id.clone(),
        scope,
        cwd: cwd.map(Path::to_path_buf),
        drafts,
    });
    Ok(McpAddPreviewReply::Preview(preview))
}

/// The first draft whose name is already configured, at any level (D7):
/// graff's `add` would replace it without a word.
fn name_taken(drafts: &[McpServerDraft], configured: &[McpServerRow]) -> Option<McpPasteError> {
    drafts.iter().find_map(|d| {
        let row = configured.iter().find(|r| r.name == d.name)?;
        let (place, remedy) = match row.source.as_str() {
            "global" => (
                "user level",
                "Remove it first, or give this one another name.",
            ),
            "project" => (
                "this project",
                "Remove it first, or give this one another name.",
            ),
            "imported" => ("imported from another app", "Give this one another name."),
            "session" => ("this session", "Give this one another name."),
            _ => ("already configured", "Give this one another name."),
        };
        Some(McpPasteError::new(
            McpPasteErrorCode::NameTaken,
            format!(
                "There's already a server named {} ({place}). {remedy}",
                d.name
            ),
        ))
    })
}

/// `AddMcpServer`: writes the previewed servers through graff, then returns
/// their rows. The preview id is used up. A refusal or a failed write keeps
/// it, so the page's Add can be pressed again.
pub async fn add(
    graff_home: &Path,
    preview_id: &str,
    pending: &PendingAdds,
) -> Result<Vec<McpServerRow>, EngineError> {
    let entry = pending
        .take(preview_id)
        .ok_or_else(|| EngineError::Other(EXPIRED.into()))?;
    match write_through_graff(graff_home, &entry).await {
        Ok(()) => {}
        Err(err) => {
            pending.keep(entry);
            return Err(err);
        }
    }
    let names: Vec<String> = entry.drafts.iter().map(|d| d.name.clone()).collect();
    // graff saved them (it exits 0 even when a server then didn't connect):
    // the rows say how each one is doing now.
    let rows = list(graff_home, entry.cwd.as_deref(), &names)
        .await
        .unwrap_or_default();
    Ok(entry
        .drafts
        .iter()
        .map(|d| {
            rows.iter()
                .find(|r| r.name == d.name)
                .cloned()
                .unwrap_or_else(|| unchecked_row(d, entry.scope))
        })
        .collect())
}

/// A row for a server graff saved but didn't report: not checked yet.
fn unchecked_row(draft: &McpServerDraft, scope: McpServerScope) -> McpServerRow {
    let preview = draft.preview();
    McpServerRow {
        name: draft.name.clone(),
        source: match scope {
            McpServerScope::Project => "project",
            McpServerScope::User => "global",
        }
        .into(),
        transport: preview.transport,
        origin: preview.command.unwrap_or_default(),
        enabled: true,
        state: harness_proto::McpServerState::Unknown,
        error: None,
        error_code: None,
        detail: None,
        auth: String::new(),
        tool_count: 0,
        tools: Vec::new(),
    }
}

/// Checks the names again (something may have been added since the
/// preview), then runs `graff mcp add - [--everywhere]` with the servers on
/// stdin.
async fn write_through_graff(graff_home: &Path, entry: &PendingAdd) -> Result<(), EngineError> {
    let cwd = entry.cwd.as_deref().filter(|dir| dir.is_dir());
    if entry.scope == McpServerScope::Project && cwd.is_none() {
        return Err(EngineError::Other(
            "This project's folder isn't there any more, so nothing was added.".into(),
        ));
    }
    let configured = list(graff_home, cwd, &[]).await?;
    if let Some(problem) = name_taken(&entry.drafts, &configured) {
        return Err(EngineError::Other(problem.message));
    }
    let servers: serde_json::Map<String, serde_json::Value> = entry
        .drafts
        .iter()
        .map(|d| (d.name.clone(), d.config_entry()))
        .collect();
    let stdin = serde_json::json!({ "mcpServers": servers }).to_string();
    let mut command =
        harness_adapters::graff_mcp_add_command(entry.scope == McpServerScope::User, cwd)
            .await
            .map_err(resolve_failed)?;
    command
        .stdin(harness_adapters::process::Stdio::piped())
        .stdout(harness_adapters::process::Stdio::piped())
        .stderr(harness_adapters::process::Stdio::piped())
        .kill_on_drop(true);
    #[cfg(unix)]
    command.env("HOME", graff_home);
    #[cfg(not(unix))]
    let _ = graff_home;
    let mut child = command
        .spawn()
        .map_err(|err| EngineError::Other(format!("Could not run graff mcp add: {err}")))?;
    if let Some(mut pipe) = child.stdin.take() {
        use tokio::io::AsyncWriteExt;
        pipe.write_all(stdin.as_bytes())
            .await
            .map_err(|err| EngineError::Other(format!("Could not run graff mcp add: {err}")))?;
        // Closed, so graff sees the end of its input.
        drop(pipe);
    }
    let output = tokio::time::timeout(ADD_TIMEOUT, child.wait_with_output())
        .await
        .map_err(|_| EngineError::Other("graff mcp add did not finish in time.".into()))?
        .map_err(|err| EngineError::Other(format!("Could not run graff mcp add: {err}")))?;
    if output.status.success() {
        return Ok(());
    }
    let stderr = String::from_utf8_lossy(&output.stderr);
    let stdout = String::from_utf8_lossy(&output.stdout);
    let last = stderr
        .lines()
        .chain(stdout.lines())
        .rev()
        .find(|l| !l.trim().is_empty())
        .unwrap_or("graff exited with an error");
    let names: Vec<&str> = entry.drafts.iter().map(|d| d.name.as_str()).collect();
    Err(EngineError::Other(format!(
        "Couldn't add {}: {}",
        names.join(", "),
        mask_secrets(last.trim(), &entry.drafts)
    )))
}

/// `text` with every secret value of `drafts` (and each long word of one,
/// in case only part of it is echoed) replaced by the mask.
fn mask_secrets(text: &str, drafts: &[McpServerDraft]) -> String {
    let mut secrets: Vec<&str> = Vec::new();
    for value in drafts.iter().flat_map(McpServerDraft::secret_values) {
        secrets.push(value);
        secrets.extend(value.split_whitespace().filter(|w| w.len() >= 6));
    }
    secrets.sort_by_key(|s| std::cmp::Reverse(s.len()));
    secrets.dedup();
    let mut out = text.to_string();
    for secret in secrets {
        out = out.replace(secret, MASK);
    }
    out
}

/// `RemoveMcpServer`: deletes `name` from the scope's config file (the
/// project's `.mcp.json`, or graff's user config), leaving everything else
/// in it as it was, and returns the list after.
pub async fn remove(
    graff_home: &Path,
    cwd: Option<&Path>,
    name: &str,
    scope: McpServerScope,
) -> Result<Vec<McpServerRow>, EngineError> {
    if !valid_server_name(name) {
        return Err(EngineError::Other(bad_name_error(name).message));
    }
    let file = match (scope, cwd) {
        (McpServerScope::Project, None) => return Err(EngineError::Other(PICK_A_PROJECT.into())),
        (McpServerScope::Project, Some(dir)) => ConfigFile {
            path: dir.join(".mcp.json"),
            scope,
        },
        (McpServerScope::User, _) => ConfigFile {
            path: graff_home.join(".codegraff").join("mcp.json"),
            scope,
        },
    };
    remove_from_config(&file, name)?;
    list(graff_home, cwd, &[]).await.map_err(|err| {
        EngineError::Other(format!(
            "Removed {name}, but the list couldn't be read again: {err}"
        ))
    })
}

/// A config file Remove edits, and how it is named to a person.
struct ConfigFile {
    path: PathBuf,
    scope: McpServerScope,
}

impl ConfigFile {
    fn not_in(&self, name: &str) -> EngineError {
        EngineError::Other(match self.scope {
            McpServerScope::Project => format!("{name} isn't in this project's .mcp.json."),
            McpServerScope::User => {
                format!("{name} isn't in your user-level servers ({USER_FILE}).")
            }
        })
    }

    fn unreadable(&self) -> EngineError {
        EngineError::Other(match self.scope {
            McpServerScope::Project => {
                "This project's .mcp.json couldn't be read, so nothing was removed.".into()
            }
            McpServerScope::User => format!(
                "Your user-level servers ({USER_FILE}) couldn't be read, so nothing was removed."
            ),
        })
    }
}

/// A JSON object's members in the file's own order, each value as its own
/// text: what Remove keeps is written back as it was.
struct OrderedObject(Vec<(String, Box<serde_json::value::RawValue>)>);

impl<'de> serde::Deserialize<'de> for OrderedObject {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        struct Members;
        impl<'de> serde::de::Visitor<'de> for Members {
            type Value = OrderedObject;
            fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
                f.write_str("a JSON object")
            }
            fn visit_map<A: serde::de::MapAccess<'de>>(
                self,
                mut map: A,
            ) -> Result<OrderedObject, A::Error> {
                let mut members = Vec::new();
                while let Some(member) = map.next_entry()? {
                    members.push(member);
                }
                Ok(OrderedObject(members))
            }
        }
        d.deserialize_map(Members)
    }
}

/// Deletes `name` from `file`'s `mcpServers` and writes the file back whole:
/// a temporary file beside it, with its permissions, renamed over it. Every
/// other member keeps its place and its own text. A file that doesn't parse
/// is never rewritten. The one place Remove touches a file, so a future
/// `graff mcp remove` (which could also drop the server's cached tools and
/// sign-in, which this leaves behind) can take its place.
fn remove_from_config(file: &ConfigFile, name: &str) -> Result<(), EngineError> {
    // A linked config (dotfiles) is edited where it lives, not replaced by
    // a plain file.
    let path = std::fs::canonicalize(&file.path).unwrap_or_else(|_| file.path.clone());
    let text = match std::fs::read_to_string(&path) {
        Ok(text) => text,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Err(file.not_in(name)),
        Err(_) => return Err(file.unreadable()),
    };
    let OrderedObject(top) = serde_json::from_str(&text).map_err(|_| file.unreadable())?;
    let Some((_, block)) = top.iter().find(|(k, _)| k == "mcpServers") else {
        return Err(file.not_in(name));
    };
    let Ok(OrderedObject(mut servers)) = serde_json::from_str::<OrderedObject>(block.get()) else {
        return Err(file.not_in(name));
    };
    let before = servers.len();
    servers.retain(|(k, _)| k != name);
    if servers.len() == before {
        return Err(file.not_in(name));
    }
    let key = |k: &str| serde_json::to_string(k).unwrap_or_default();
    let block = if servers.is_empty() {
        "{}".to_string()
    } else {
        let lines: Vec<String> = servers
            .iter()
            .map(|(k, v)| format!("    {}: {}", key(k), v.get()))
            .collect();
        format!("{{\n{}\n  }}", lines.join(",\n"))
    };
    let lines: Vec<String> = top
        .iter()
        .map(|(k, v)| {
            let value = if k == "mcpServers" {
                block.as_str()
            } else {
                v.get()
            };
            format!("  {}: {}", key(k), value)
        })
        .collect();
    let out = format!("{{\n{}\n}}\n", lines.join(",\n"));
    write_whole(&path, out.as_bytes()).map_err(|err| {
        EngineError::Other(format!(
            "Couldn't write {}, so nothing was removed: {err}",
            match file.scope {
                McpServerScope::Project => "this project's .mcp.json",
                McpServerScope::User => USER_FILE,
            }
        ))
    })
}

/// Writes `bytes` to a new file beside `path` with `path`'s permissions,
/// then renames it over `path`: a reader sees the old file or the new one,
/// never half of one.
fn write_whole(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    let dir = path.parent().unwrap_or_else(|| Path::new("."));
    let file_name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "config".into());
    let tmp = dir.join(format!(".{file_name}.{}.tmp", crate::new_id()));
    let permissions = std::fs::metadata(path)?.permissions();
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
        // Never more open than the file it replaces, even for a moment.
        options.mode(permissions.mode() & 0o777);
    }
    let result = (|| {
        let mut out = options.open(&tmp)?;
        out.write_all(bytes)?;
        out.set_permissions(permissions.clone())?;
        out.sync_all()?;
        drop(out);
        std::fs::rename(&tmp, path)
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    result
}

fn resolve_failed(err: harness_adapters::HarnessError) -> EngineError {
    EngineError::Other(match err {
        harness_adapters::HarnessError::NotInstalled(_) => {
            "The `graff` CLI was not found on this device — install it first.".into()
        }
        other => format!("Could not resolve the graff CLI: {other}"),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use harness_proto::McpServerState;

    #[test]
    fn parses_graff_rows_and_explains_an_older_graff() {
        let rows = parse(
            r#"{"version":1,"servers":[{"name":"a","state":"ready","toolCount":2,"tools":[]}]}"#,
        )
        .unwrap();
        assert_eq!(rows[0].state, McpServerState::Ready);
        assert_eq!(rows[0].tool_count, 2);
        let old = "usage:\n  graff mcp install …\n";
        let err = parse(old).unwrap_err().to_string();
        assert!(err.contains("Update graff"), "{err}");
    }

    #[tokio::test]
    async fn enable_and_disable_need_a_name() {
        let home = std::env::temp_dir();
        for verb in [
            McpServerVerb::Enable,
            McpServerVerb::Disable,
            McpServerVerb::Login,
        ] {
            let err = act(&home, None, verb, None).await.unwrap_err().to_string();
            assert!(err.contains("Say which MCP server"), "{err}");
        }
    }
}

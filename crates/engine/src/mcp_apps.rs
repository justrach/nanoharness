//! Engine-side SEP-1865 MCP Apps runtime (Streamable HTTP JSON-RPC 2.0).
//!
//! Server URLs and HTTP headers stay in `<cwd>/.mcp.json` / `<graff_home>/.codegraff/mcp.json`
//! and never cross into chat documents or WebKit views.

use std::collections::{BTreeMap, HashMap};
use std::net::IpAddr;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use harness_proto::{
    McpAppCsp, McpAppResource, McpAppSummary, is_bounded_mcp_app_json, is_valid_mcp_identifier,
    is_valid_mcp_tool_name, is_valid_mcp_ui_uri,
};
use serde_json::{Value, json};

/// A failed MCP Apps relay request.
///
/// `Display` is what leaves the engine (and may reach the app's WebKit
/// frame): `<code>: <generic sentence>`. It never carries a URL, query
/// string, header, server-supplied text or local path. [`Self::detail`]
/// keeps the specifics for the engine's local log only, and never includes
/// request headers (so never the bearer).
#[derive(Debug)]
pub enum McpAppError {
    /// The request itself was malformed (static reason, safe to show).
    InvalidRequest(&'static str),
    /// No usable entry for the server name in either config file.
    NotConfigured(String),
    /// The entry starts a local command (stdio) and declares no Streamable
    /// HTTP URL: the server is set up, but the engine can't fetch its apps.
    LocalCommand,
    /// A config file could not be read or parsed.
    InvalidConfig(String),
    Disabled,
    /// The server URL is not `https://` or loopback `http://`.
    UrlRefused,
    /// `useCodegraffAuth` with no CodeGraff key.
    SignedOut,
    /// `useCodegraffAuth` from a project config, or for an origin that is not
    /// one of [`CODEGRAFF_AUTH_ORIGINS`].
    AuthRefused(String),
    /// The project's `.mcp.json` names a user-level server with another URL.
    ServerShadowed(String),
    /// No open app session with that id (or it belongs to another server).
    UnknownSession,
    /// The server's URL or auth decision changed since the app was fetched.
    ServerChanged,
    /// [`MAX_IN_FLIGHT_PER_APP`] calls already running for this app session.
    Busy,
    /// The app session's call rate bucket is empty.
    RateLimited,
    /// The journal entry `toolCallId` names belongs to another server or
    /// resource than the fetch asked for.
    PayloadMismatch,
    /// Tool arguments nested past `harness_proto::MCP_APP_MAX_JSON_DEPTH` or
    /// holding more than `MCP_APP_MAX_JSON_NODES` values.
    ArgumentsRejected,
    ToolNotAllowed,
    /// The `ui://` resource failed validation (static reason, safe to show).
    ResourceRejected(&'static str),
    ResponseTooLarge,
    /// Transport, HTTP status or JSON-RPC failure.
    Upstream(String),
}

impl McpAppError {
    /// Stable machine-readable code; the desktop maps these to UI copy.
    pub fn code(&self) -> &'static str {
        match self {
            Self::InvalidRequest(_) => "mcp_app_invalid_request",
            Self::NotConfigured(_) => "mcp_app_not_configured",
            Self::LocalCommand => "mcp_app_local_command",
            Self::InvalidConfig(_) => "mcp_app_invalid_config",
            Self::Disabled => "mcp_app_disabled",
            Self::UrlRefused => "mcp_app_url_refused",
            Self::SignedOut => "mcp_app_signed_out",
            Self::AuthRefused(_) => "mcp_app_auth_refused",
            Self::ServerShadowed(_) => "mcp_app_server_shadowed",
            Self::UnknownSession => "mcp_app_unknown_session",
            Self::ServerChanged => "mcp_app_server_changed",
            Self::Busy => "mcp_app_busy",
            Self::RateLimited => "mcp_app_rate_limited",
            Self::ArgumentsRejected => "mcp_app_arguments_rejected",
            Self::PayloadMismatch => "mcp_app_payload_mismatch",
            Self::ToolNotAllowed => "mcp_app_tool_not_allowed",
            Self::ResourceRejected(_) => "mcp_app_resource_rejected",
            Self::ResponseTooLarge => "mcp_app_response_too_large",
            Self::Upstream(_) => "mcp_app_upstream_error",
        }
    }

    fn message(&self) -> &'static str {
        match self {
            Self::InvalidRequest(reason) | Self::ResourceRejected(reason) => reason,
            Self::NotConfigured(_) => "this MCP server is not configured",
            Self::LocalCommand => {
                "this server runs as a local command; apps open only from servers reached over HTTP"
            }
            Self::InvalidConfig(_) => "the MCP server configuration could not be read",
            Self::Disabled => "this MCP server is disabled",
            Self::UrlRefused => "the MCP server URL must use https:// or loopback http://",
            Self::SignedOut => "this server requires Sign in with CodeGraff (Settings > Accounts)",
            Self::AuthRefused(_) => {
                "Sign in with CodeGraff is only used for CodeGraff servers configured in ~/.codegraff/mcp.json"
            }
            Self::ServerShadowed(_) => {
                "this project's .mcp.json names a server you configured with a different URL"
            }
            Self::UnknownSession => "this app session is not open; reopen the app",
            Self::ServerChanged => {
                "this server's configuration changed since the app opened; reopen the app"
            }
            Self::Busy => "too many tool calls from this app are already running",
            Self::RateLimited => "this app is calling tools too quickly",
            Self::ArgumentsRejected => "the tool arguments are nested too deeply or are too large",
            Self::PayloadMismatch => "that tool call did not open this app",
            Self::ToolNotAllowed => "this tool is not available to the app",
            Self::ResponseTooLarge => "the MCP server response exceeded the size limit",
            Self::Upstream(_) => "the MCP server request failed",
        }
    }

    /// Local-log detail. Never sent to the desktop or the app.
    pub fn detail(&self) -> String {
        match self {
            Self::NotConfigured(d)
            | Self::InvalidConfig(d)
            | Self::AuthRefused(d)
            | Self::ServerShadowed(d)
            | Self::Upstream(d) => d.clone(),
            other => other.message().to_owned(),
        }
    }

    /// Log the detail locally and return the app-safe text.
    pub fn log_and_describe(&self, rpc_method: &str) -> String {
        tracing::warn!(
            method = rpc_method,
            code = self.code(),
            detail = %self.detail(),
            "MCP App relay request failed"
        );
        self.to_string()
    }
}

impl std::fmt::Display for McpAppError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.code(), self.message())
    }
}

impl std::error::Error for McpAppError {}

/// A `reqwest` error with its URL removed: the URL can hold a query-string token.
fn transport_error(context: &str, err: reqwest::Error) -> McpAppError {
    McpAppError::Upstream(format!("{context}: {}", err.without_url()))
}

pub const MCP_PROTOCOL_VERSION: &str = "2025-03-26";
pub const MAX_HTML_BYTES: usize = 4 * 1024 * 1024;
const MAX_HTTP_BODY_BYTES: usize = 8 * 1024 * 1024;
const MAX_LIST_PAGES: usize = 16;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(20);

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ResolvedServerConfig {
    pub url: String,
    pub headers: BTreeMap<String, String>,
    /// The engine attached the user's CodeGraff key.
    pub codegraff_auth: bool,
}

fn is_loopback_host(host: &str) -> bool {
    let trimmed = host.trim_start_matches('[').trim_end_matches(']');
    if trimmed.eq_ignore_ascii_case("localhost") {
        return true;
    }
    trimmed
        .parse::<IpAddr>()
        .map(|ip| ip.is_loopback())
        .unwrap_or(false)
}

/// Server URLs may use `https://` anywhere or `http://` strictly on loopback.
pub fn is_allowed_server_url(raw: &str) -> bool {
    let trimmed = raw.trim();
    if trimmed.is_empty()
        || trimmed
            .bytes()
            .any(|b| b.is_ascii_control() || b.is_ascii_whitespace())
    {
        return false;
    }
    let Ok(parsed) = reqwest::Url::parse(trimmed) else {
        return false;
    };
    if !parsed.username().is_empty() || parsed.password().is_some() || parsed.fragment().is_some() {
        return false;
    }
    let Some(host) = parsed.host_str() else {
        return false;
    };
    if host.is_empty() {
        return false;
    }
    match parsed.scheme() {
        "https" => true,
        "http" => is_loopback_host(host),
        _ => false,
    }
}

/// The longest declared list kept; a longer one is dropped whole.
pub const MAX_DECLARED_DOMAINS: usize = 32;
/// Longest canonical origin kept: `https://` + a 253-byte host + `:65535`.
const MAX_ORIGIN_LEN: usize = "https://".len() + 253 + ":65535".len();

/// Last labels that name only this computer or a private network (RFC 6761,
/// RFC 6762 appendix G, RFC 8375's `home.arpa`, ICANN's `internal`). The
/// desktop's `mcp_app_policy.local_only_tlds` is the same list.
const LOCAL_ONLY_TLDS: &[&str] = &[
    "localhost",
    "local",
    "internal",
    "localdomain",
    "lan",
    "home",
    "corp",
    "intranet",
    "private",
    "test",
    "invalid",
    "arpa",
];

/// One origin declared in `_meta.ui.csp.{resourceDomains,connectDomains,frameDomains}`,
/// in its canonical form, or `None` when refused (docs/test-plans/mcp-apps-real-apps.md
/// B1-2, B5; pinned by `cspDomains` in `protocol/desktop/mcp-apps.json`, which the
/// desktop's `canonicalDeclaredOrigin` also runs).
///
/// Kept: `https://<host>[:port]` only, the scheme and host lowercased, a bare trailing
/// `/` and the default port `:443` dropped. The host is two or more DNS labels of ASCII
/// letters, digits and `-` (punycode `xn--` kept as it is), and its last label is
/// alphabetic or punycode. Refused: any other scheme (`http:` included), whitespace,
/// non-ASCII, a wildcard, a path, a query, a fragment, userinfo, an IP literal in any
/// spelling, a trailing dot, an empty label, `localhost` and every local-only name
/// (`LOCAL_ONLY_TLDS`), and anything longer than a real host name. Loopback and private
/// addresses are refused outright (Q1): an app's frame never reaches this computer or
/// its network by a name the person can see. A public name can still resolve to a
/// local address; nothing here can see that.
pub fn sanitize_csp_domain(raw: &str) -> Option<String> {
    if raw.is_empty() || raw.len() > 512 || raw.bytes().any(|b| b <= 0x20 || b >= 0x7f) {
        return None;
    }
    let scheme_len = "https://".len();
    if raw.len() < scheme_len || !raw[..scheme_len].eq_ignore_ascii_case("https://") {
        return None;
    }
    let rest = &raw[scheme_len..];
    let rest = rest.strip_suffix('/').unwrap_or(rest);
    if rest
        .bytes()
        .any(|b| !(b.is_ascii_alphanumeric() || b == b'.' || b == b'-' || b == b':'))
    {
        return None;
    }
    let (host, port) = match rest.split_once(':') {
        None => (rest, None),
        Some((host, port)) => {
            if port.is_empty() || port.len() > 5 || !port.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            let value: u32 = port.parse().ok()?;
            if value == 0 || value > 65_535 {
                return None;
            }
            (host, if value == 443 { None } else { Some(value) })
        }
    };
    let host = host.to_ascii_lowercase();
    if host.is_empty() || host.len() > 253 {
        return None;
    }
    let labels: Vec<&str> = host.split('.').collect();
    if labels.len() < 2 {
        return None;
    }
    for label in &labels {
        if label.is_empty() || label.len() > 63 || label.starts_with('-') || label.ends_with('-') {
            return None;
        }
    }
    let last = labels[labels.len() - 1];
    let punycode = last.len() > 4 && last.starts_with("xn--");
    if !punycode && !last.bytes().all(|b| b.is_ascii_lowercase()) {
        return None;
    }
    if LOCAL_ONLY_TLDS.contains(&last) {
        return None;
    }
    let origin = match port {
        Some(p) => format!("https://{host}:{p}"),
        None => format!("https://{host}"),
    };
    (origin.len() <= MAX_ORIGIN_LEN).then_some(origin)
}

/// Returns true for `text/html;profile=mcp-app` (tolerating parameter whitespace or extra params).
pub fn is_mcp_app_mime(mime: &str) -> bool {
    let mut parts = mime.split(';').map(str::trim);
    let Some(base) = parts.next() else {
        return false;
    };
    if !base.eq_ignore_ascii_case("text/html") {
        return false;
    }
    parts.any(|param| {
        let Some((key, val)) = param.split_once('=') else {
            return false;
        };
        key.trim().eq_ignore_ascii_case("profile")
            && val.trim().trim_matches('"').eq_ignore_ascii_case("mcp-app")
    })
}

/// SEP-1865 `_meta.ui.visibility`: default (`None`) allows both `"model"` and `"app"`.
pub fn tool_is_app_visible(tool: &Value) -> bool {
    let vis = tool
        .pointer("/_meta/ui/visibility")
        .or_else(|| tool.pointer("/_meta/ui~1visibility"));
    let Some(Value::Array(items)) = vis else {
        return true;
    };
    items.iter().any(|item| item.as_str() == Some("app"))
}

/// Whether the server's own `tools/list` entry marks `tool` read-only: its
/// `annotations.readOnlyHint` is the JSON value `true`. A missing, `false`
/// or non-boolean hint, or one anywhere else (`_meta`, the top level), is
/// not, and nothing the app's page says counts.
pub fn tool_is_read_only(tool: &Value) -> bool {
    matches!(
        tool.pointer("/annotations/readOnlyHint"),
        Some(Value::Bool(true))
    )
}

/// An app's tools as `McpAppFetchResource` reports them: the ones the app
/// may call, and those of them the desktop may run without asking.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AppToolLists {
    pub allowed: Vec<String>,
    pub read_only: Vec<String>,
}

/// The allowed and read-only lists from a server's `tools/list` result.
/// Read-only tools are a subset of the allowed ones.
pub fn app_tool_lists(tools: &[Value]) -> AppToolLists {
    let mut lists = AppToolLists::default();
    for tool in tools.iter().filter(|t| tool_is_app_visible(t)) {
        let Some(name) = tool
            .get("name")
            .and_then(Value::as_str)
            .filter(|name| is_valid_mcp_tool_name(name))
        else {
            continue;
        };
        lists.allowed.push(name.to_owned());
        if tool_is_read_only(tool) {
            lists.read_only.push(name.to_owned());
        }
    }
    lists
}

fn tool_resource_uri(tool: &Value) -> Option<&str> {
    tool.pointer("/_meta/ui/resourceUri")
        .and_then(Value::as_str)
        .or_else(|| {
            tool.pointer("/_meta/ui~1resourceUri")
                .and_then(Value::as_str)
        })
        .filter(|uri| is_valid_mcp_ui_uri(uri))
}

/// Where a server entry came from. Only the user's own config may spend the
/// user's CodeGraff key: a project's `.mcp.json` arrives with a cloned repo
/// (or is written by an agent) and is not trusted with it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ConfigScope {
    /// `<graff_home>/.codegraff/mcp.json`.
    User,
    /// `<cwd>/.mcp.json`.
    Project,
}

/// The only origins the engine attaches the user's CodeGraff key to for an
/// MCP server: the CodeGraff gateway (sign-in, `/v1/me`, usage) and the
/// CodeGraff API base (`codegraff_auth::computer`), the two hosts the engine
/// already sends the key to. Exact `https` origin match, default port only.
/// Deliberately not the `HARNESS_CODEGRAFF_*` development overrides.
pub const CODEGRAFF_AUTH_ORIGINS: &[&str] = &[
    crate::codegraff_auth::GATEWAY,
    crate::codegraff_auth::computer::CODEGRAFF_API_BASE,
];

/// True when `url`'s origin is exactly one of [`CODEGRAFF_AUTH_ORIGINS`].
pub fn is_codegraff_auth_origin(url: &str) -> bool {
    let Ok(parsed) = reqwest::Url::parse(url.trim()) else {
        return false;
    };
    if parsed.scheme() != "https" || !parsed.username().is_empty() || parsed.password().is_some() {
        return false;
    }
    let origin = parsed.origin().ascii_serialization();
    CODEGRAFF_AUTH_ORIGINS.contains(&origin.as_str())
}

/// The URL form two configs are compared and pinned by (`Url` normalizes
/// case, default ports and an empty path).
fn normalized_url(raw: &str) -> Option<String> {
    reqwest::Url::parse(raw.trim()).ok().map(|u| u.to_string())
}

fn entry_url(entry: &Value) -> Option<String> {
    ["url", "httpUrl", "serverUrl"]
        .iter()
        .find_map(|key| entry.get(*key).and_then(Value::as_str))
        .and_then(normalized_url)
}

fn parse_server_entry(
    server_name: &str,
    entry: &Value,
    scope: ConfigScope,
    codegraff_key: Option<&str>,
) -> Result<ResolvedServerConfig, McpAppError> {
    let obj = entry.as_object().ok_or_else(|| {
        McpAppError::InvalidConfig(format!(
            "MCP server '{server_name}' configuration must be a JSON object"
        ))
    })?;
    if obj.get("enabled").and_then(Value::as_bool) == Some(false)
        || obj.get("disabled").and_then(Value::as_bool) == Some(true)
    {
        return Err(McpAppError::Disabled);
    }
    let raw_url = ["url", "httpUrl", "serverUrl"]
        .iter()
        .find_map(|key| obj.get(*key).and_then(Value::as_str))
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| {
            // A stdio server is set up; saying it isn't would send the person
            // to Settings for nothing.
            if obj.get("command").and_then(Value::as_str).is_some() {
                McpAppError::LocalCommand
            } else {
                McpAppError::NotConfigured(format!(
                    "MCP server '{server_name}' does not declare a Streamable HTTP URL"
                ))
            }
        })?;
    if !is_allowed_server_url(raw_url) {
        return Err(McpAppError::UrlRefused);
    }
    let mut headers = BTreeMap::new();
    if let Some(hdr_obj) = obj.get("headers").and_then(Value::as_object) {
        for (k, v) in hdr_obj {
            let Some(val) = v.as_str() else {
                continue;
            };
            let key = k.trim();
            if key.is_empty()
                || key.bytes().any(|b| b.is_ascii_control())
                || val.bytes().any(|b| b == b'\r' || b == b'\n' || b == 0)
            {
                continue;
            }
            headers.insert(key.to_owned(), val.to_owned());
        }
    }
    let use_codegraff_auth = obj
        .get("useCodegraffAuth")
        .and_then(Value::as_bool)
        .unwrap_or(false)
        || obj
            .get("auth")
            .and_then(Value::as_str)
            .is_some_and(|s| s.eq_ignore_ascii_case("codegraff"));
    if use_codegraff_auth && scope == ConfigScope::Project {
        return Err(McpAppError::AuthRefused(format!(
            "MCP server '{server_name}': useCodegraffAuth is ignored in a project .mcp.json"
        )));
    }
    let has_auth_header = headers
        .keys()
        .any(|k| k.eq_ignore_ascii_case("authorization"));
    let mut codegraff_auth = false;
    if use_codegraff_auth && !has_auth_header {
        if !is_codegraff_auth_origin(raw_url) {
            return Err(McpAppError::AuthRefused(format!(
                "MCP server '{server_name}': useCodegraffAuth on an origin that is not CodeGraff's"
            )));
        }
        let key = codegraff_key
            .map(str::trim)
            .filter(|k| k.starts_with("cg_sk_"))
            .ok_or(McpAppError::SignedOut)?;
        headers.insert("Authorization".into(), format!("Bearer {key}"));
        codegraff_auth = true;
    }
    Ok(ResolvedServerConfig {
        url: raw_url.to_owned(),
        headers,
        codegraff_auth,
    })
}

/// `Ok(None)` when the file is missing or has no entry for `server_name`.
fn read_config_entry(path: &Path, server_name: &str) -> Result<Option<Value>, McpAppError> {
    let Ok(raw) = std::fs::read_to_string(path) else {
        return Ok(None);
    };
    let parsed: Value = serde_json::from_str(&raw).map_err(|err| {
        McpAppError::InvalidConfig(format!("Invalid JSON in {}: {err}", path.display()))
    })?;
    Ok(parsed
        .get("mcpServers")
        .and_then(|s| s.get(server_name))
        .cloned())
}

/// Resolve `server_name` from the user's `~/.codegraff/mcp.json` and the
/// project's `<cwd>/.mcp.json`.
///
/// - Only in the user's config can an entry spend the CodeGraff key, and
///   only for an origin in [`CODEGRAFF_AUTH_ORIGINS`].
/// - A project entry may add a server the user doesn't have, but may not
///   redefine one the user does with a different URL: that fails closed
///   ([`McpAppError::ServerShadowed`]) instead of guessing which one graff ran.
///   When both agree on the URL, the user's entry (headers, auth) is used.
pub(crate) fn resolve_server_config_with_key(
    graff_home: &Path,
    cwd: Option<&Path>,
    server_name: &str,
    codegraff_key: Option<&str>,
) -> Result<ResolvedServerConfig, McpAppError> {
    if !is_valid_mcp_identifier(server_name) {
        return Err(McpAppError::InvalidRequest("invalid MCP server name"));
    }
    let user_path = graff_home.join(".codegraff").join("mcp.json");
    let user = read_config_entry(&user_path, server_name)?;
    let project = match cwd.filter(|d| !d.as_os_str().is_empty()) {
        Some(dir) => match read_config_entry(&dir.join(".mcp.json"), server_name) {
            Ok(entry) => entry,
            // An unreadable project file can't have defined what graff ran
            // for a user-level server; with no user entry it is the error.
            Err(err) if user.is_none() => return Err(err),
            Err(err) => {
                tracing::warn!(detail = %err.detail(), "ignoring unreadable project .mcp.json");
                None
            }
        },
        None => None,
    };
    match (user, project) {
        (Some(user_entry), Some(project_entry)) => {
            let (user_url, project_url) = (entry_url(&user_entry), entry_url(&project_entry));
            if user_url.is_none() || user_url != project_url {
                return Err(McpAppError::ServerShadowed(format!(
                    "MCP server '{server_name}' is defined in both configs with different URLs"
                )));
            }
            parse_server_entry(server_name, &user_entry, ConfigScope::User, codegraff_key)
        }
        (Some(user_entry), None) => {
            parse_server_entry(server_name, &user_entry, ConfigScope::User, codegraff_key)
        }
        (None, Some(project_entry)) => parse_server_entry(
            server_name,
            &project_entry,
            ConfigScope::Project,
            codegraff_key,
        ),
        (None, None) => Err(McpAppError::NotConfigured(format!(
            "MCP server '{server_name}' was not found in .mcp.json or ~/.codegraff/mcp.json"
        ))),
    }
}

/// What an app session is pinned to when its resource is fetched. A later
/// tool call re-resolves the config and must arrive at the same pin.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct PinnedServer {
    url: String,
    codegraff_auth: bool,
}

impl ResolvedServerConfig {
    pub(crate) fn pin(&self) -> PinnedServer {
        PinnedServer {
            url: normalized_url(&self.url).unwrap_or_else(|| self.url.clone()),
            codegraff_auth: self.codegraff_auth,
        }
    }
}

/// Refuse a call whose freshly resolved server differs from the pinned one.
pub(crate) fn check_pin(
    pinned: &PinnedServer,
    resolved: &ResolvedServerConfig,
) -> Result<(), McpAppError> {
    if resolved.pin() == *pinned {
        Ok(())
    } else {
        Err(McpAppError::ServerChanged)
    }
}

/// Most app sessions kept at once; the least recently used idle one goes first.
const MAX_APP_SESSIONS: usize = 64;

/// Most `McpAppCallTool` calls one app session may have in flight.
pub const MAX_IN_FLIGHT_PER_APP: usize = 4;
/// Token bucket per app session: this many calls in a burst...
pub const APP_CALL_BURST: u64 = 8;
/// ...refilled at this many calls per second.
pub const APP_CALLS_PER_SEC: u64 = 2;

/// Token bucket in thousandths of a call, driven by the caller's clock.
#[derive(Debug, Clone)]
struct RateBucket {
    milli: u64,
    last: Instant,
}

impl RateBucket {
    fn full(now: Instant) -> Self {
        Self {
            milli: APP_CALL_BURST * 1000,
            last: now,
        }
    }

    fn try_take(&mut self, now: Instant) -> bool {
        let elapsed_ms = now.saturating_duration_since(self.last).as_millis() as u64;
        // `APP_CALLS_PER_SEC` calls per 1000 ms is that many thousandths per ms.
        self.milli = self
            .milli
            .saturating_add(elapsed_ms.saturating_mul(APP_CALLS_PER_SEC))
            .min(APP_CALL_BURST * 1000);
        self.last = self.last.max(now);
        if self.milli >= 1000 {
            self.milli -= 1000;
            true
        } else {
            false
        }
    }
}

struct AppSession {
    server_name: String,
    cwd: Option<PathBuf>,
    pinned: PinnedServer,
    last_used: Instant,
    in_flight: usize,
    bucket: RateBucket,
}

/// Open MCP App sessions, keyed by the opaque id `McpAppFetchResource`
/// returns. Each pins the server's resolved URL and auth decision, and
/// bounds its app's tool calls in flight and per second.
#[derive(Default)]
pub struct McpAppSessions {
    inner: Mutex<HashMap<String, AppSession>>,
}

/// One admitted tool call: what it needs from its session, and its slot in
/// the session's in-flight count, released on drop.
pub(crate) struct SessionCall<'a> {
    sessions: &'a McpAppSessions,
    id: String,
    pub cwd: Option<PathBuf>,
    pub pinned: PinnedServer,
}

impl Drop for SessionCall<'_> {
    fn drop(&mut self) {
        if let Some(session) = self.sessions.lock().get_mut(&self.id) {
            session.in_flight = session.in_flight.saturating_sub(1);
        }
    }
}

impl McpAppSessions {
    /// The engine's one registry.
    pub fn global() -> &'static Self {
        static GLOBAL: OnceLock<McpAppSessions> = OnceLock::new();
        GLOBAL.get_or_init(Self::default)
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, AppSession>> {
        self.inner.lock().unwrap_or_else(|p| p.into_inner())
    }

    pub(crate) fn open(
        &self,
        server_name: &str,
        cwd: Option<&Path>,
        pinned: PinnedServer,
        now: Instant,
    ) -> String {
        let id = uuid::Uuid::new_v4().simple().to_string();
        let mut map = self.lock();
        while map.len() >= MAX_APP_SESSIONS {
            let Some(oldest) = map
                .iter()
                .min_by_key(|(_, s)| s.last_used)
                .map(|(k, _)| k.clone())
            else {
                break;
            };
            map.remove(&oldest);
        }
        map.insert(
            id.clone(),
            AppSession {
                server_name: server_name.to_owned(),
                cwd: cwd.map(Path::to_path_buf),
                pinned,
                last_used: now,
                in_flight: 0,
                bucket: RateBucket::full(now),
            },
        );
        id
    }

    /// Admit one tool call for `app_session_id`, or refuse it: unknown
    /// session, [`MAX_IN_FLIGHT_PER_APP`] already running (which costs no
    /// rate budget), or the session's rate bucket is empty.
    pub(crate) fn begin_call(
        &self,
        app_session_id: &str,
        server_name: &str,
        now: Instant,
    ) -> Result<SessionCall<'_>, McpAppError> {
        let mut map = self.lock();
        let session = map
            .get_mut(app_session_id)
            .filter(|s| s.server_name == server_name)
            .ok_or(McpAppError::UnknownSession)?;
        session.last_used = now;
        if session.in_flight >= MAX_IN_FLIGHT_PER_APP {
            return Err(McpAppError::Busy);
        }
        if !session.bucket.try_take(now) {
            return Err(McpAppError::RateLimited);
        }
        session.in_flight += 1;
        Ok(SessionCall {
            sessions: self,
            id: app_session_id.to_owned(),
            cwd: session.cwd.clone(),
            pinned: session.pinned.clone(),
        })
    }
}

#[cfg(test)]
pub(crate) fn resolve_server_config(
    graff_home: &Path,
    cwd: Option<&Path>,
    server_name: &str,
) -> Result<ResolvedServerConfig, McpAppError> {
    resolve_server_config_with_key(graff_home, cwd, server_name, None)
}

fn parse_sse_jsonrpc(body: &str, expected_id: u64) -> Option<Value> {
    let mut last_match: Option<Value> = None;
    let mut data_lines: Vec<&str> = Vec::new();

    let mut flush_event = |lines: &mut Vec<&str>| {
        if lines.is_empty() {
            return;
        }
        let joined = lines.join("\n");
        lines.clear();
        let trimmed = joined.trim();
        if trimmed.is_empty() {
            return;
        }
        if let Ok(val) = serde_json::from_str::<Value>(trimmed)
            && val.get("id").and_then(Value::as_u64) == Some(expected_id)
        {
            last_match = Some(val);
        }
    };

    for raw_line in body.lines() {
        let line = raw_line.trim_end_matches('\r');
        if line.is_empty() {
            flush_event(&mut data_lines);
            continue;
        }
        if let Some(rest) = line.strip_prefix("data:") {
            data_lines.push(rest.strip_prefix(' ').unwrap_or(rest));
        }
    }
    flush_event(&mut data_lines);
    last_match
}

/// Read a response body chunk by chunk and give up as soon as it passes
/// `cap`, whether or not the server declared a `Content-Length`: a chunked
/// body is never buffered whole. Dropping the response closes the connection.
async fn read_body_capped(mut resp: reqwest::Response, cap: usize) -> Result<Vec<u8>, McpAppError> {
    let mut body = Vec::new();
    while let Some(chunk) = resp
        .chunk()
        .await
        .map_err(|e| transport_error("MCP HTTP body read failed", e))?
    {
        if body.len() + chunk.len() > cap {
            return Err(McpAppError::ResponseTooLarge);
        }
        body.extend_from_slice(&chunk);
    }
    Ok(body)
}

struct McpHttpSession {
    client: reqwest::Client,
    config: ResolvedServerConfig,
    session_id: Option<String>,
    next_id: u64,
}

impl McpHttpSession {
    fn new(config: ResolvedServerConfig) -> Result<Self, McpAppError> {
        let client = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .timeout(REQUEST_TIMEOUT)
            .build()
            .map_err(|e| transport_error("failed to create HTTP client", e))?;
        Ok(Self {
            client,
            config,
            session_id: None,
            next_id: 1,
        })
    }

    async fn send_post(
        &mut self,
        payload: Value,
    ) -> Result<(reqwest::StatusCode, String, String), McpAppError> {
        let mut req = self
            .client
            .post(&self.config.url)
            .header(reqwest::header::CONTENT_TYPE, "application/json")
            .header(
                reqwest::header::ACCEPT,
                "application/json, text/event-stream",
            )
            .header("MCP-Protocol-Version", MCP_PROTOCOL_VERSION);

        if let Some(sid) = &self.session_id {
            req = req.header("Mcp-Session-Id", sid);
        }
        for (k, v) in &self.config.headers {
            if k.eq_ignore_ascii_case("host")
                || k.eq_ignore_ascii_case("content-length")
                || k.eq_ignore_ascii_case("transfer-encoding")
            {
                continue;
            }
            req = req.header(k.as_str(), v.as_str());
        }

        let resp = req
            .json(&payload)
            .send()
            .await
            .map_err(|e| transport_error("MCP HTTP request failed", e))?;

        if let Some(sid) = resp
            .headers()
            .get("mcp-session-id")
            .and_then(|h| h.to_str().ok())
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            self.session_id = Some(sid.to_owned());
        }

        let status = resp.status();
        let content_type = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|h| h.to_str().ok())
            .unwrap_or("")
            .to_ascii_lowercase();
        if let Some(len) = resp.content_length()
            && len as usize > MAX_HTTP_BODY_BYTES
        {
            return Err(McpAppError::ResponseTooLarge);
        }

        let bytes = read_body_capped(resp, MAX_HTTP_BODY_BYTES).await?;
        let text = String::from_utf8(bytes)
            .map_err(|_| McpAppError::Upstream("MCP HTTP response was not valid UTF-8".into()))?;
        Ok((status, content_type, text))
    }

    async fn rpc(&mut self, method: &str, params: Value) -> Result<Value, McpAppError> {
        let id = self.next_id;
        self.next_id += 1;
        let payload = json!({
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params,
        });
        let (status, content_type, text) = self.send_post(payload).await?;
        // The body is server-controlled (it could echo request headers), so
        // neither it nor a JSON-RPC error message is kept, even for the log.
        if !status.is_success() {
            return Err(McpAppError::Upstream(format!(
                "MCP '{method}' failed with HTTP {}",
                status.as_u16()
            )));
        }

        let rpc_obj = if content_type.contains("text/event-stream") {
            parse_sse_jsonrpc(&text, id).ok_or_else(|| {
                McpAppError::Upstream(format!(
                    "MCP '{method}' SSE response contained no matching JSON-RPC frame"
                ))
            })?
        } else {
            serde_json::from_str::<Value>(&text).map_err(|e| {
                McpAppError::Upstream(format!("MCP '{method}' returned invalid JSON: {e}"))
            })?
        };

        if let Some(err) = rpc_obj.get("error") {
            let code = err.get("code").and_then(Value::as_i64).unwrap_or(0);
            return Err(McpAppError::Upstream(format!(
                "MCP '{method}' returned JSON-RPC error {code}"
            )));
        }
        Ok(rpc_obj.get("result").cloned().unwrap_or(Value::Null))
    }

    async fn notify(&mut self, method: &str, params: Value) -> Result<(), McpAppError> {
        let payload = json!({
            "jsonrpc": "2.0",
            "method": method,
            "params": params,
        });
        let _ = self.send_post(payload).await?;
        Ok(())
    }

    async fn initialize(&mut self) -> Result<(), McpAppError> {
        let _ = self
            .rpc(
                "initialize",
                json!({
                    "protocolVersion": MCP_PROTOCOL_VERSION,
                    "clientInfo": {
                        "name": "NanoHarness",
                        "title": "CodeGraff",
                        "version": env!("CARGO_PKG_VERSION"),
                    },
                    "capabilities": {
                        "extensions": {
                            "io.modelcontextprotocol/ui": {
                                "mimeTypes": ["text/html;profile=mcp-app"]
                            }
                        }
                    }
                }),
            )
            .await?;
        self.notify("notifications/initialized", json!({})).await?;
        Ok(())
    }

    async fn list_all_tools(&mut self) -> Result<Vec<Value>, McpAppError> {
        let mut all = Vec::new();
        let mut cursor: Option<String> = None;
        for _ in 0..MAX_LIST_PAGES {
            let params = match &cursor {
                Some(c) => json!({ "cursor": c }),
                None => json!({}),
            };
            let res = self.rpc("tools/list", params).await?;
            if let Some(tools) = res.get("tools").and_then(Value::as_array) {
                all.extend(tools.iter().cloned());
            }
            cursor = res
                .get("nextCursor")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .map(str::to_owned);
            if cursor.is_none() {
                break;
            }
        }
        Ok(all)
    }

    async fn list_all_resources(&mut self) -> Result<Vec<Value>, McpAppError> {
        let mut all = Vec::new();
        let mut cursor: Option<String> = None;
        for _ in 0..MAX_LIST_PAGES {
            let params = match &cursor {
                Some(c) => json!({ "cursor": c }),
                None => json!({}),
            };
            let res = self.rpc("resources/list", params).await?;
            if let Some(items) = res.get("resources").and_then(Value::as_array) {
                all.extend(items.iter().cloned());
            }
            cursor = res
                .get("nextCursor")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .map(str::to_owned);
            if cursor.is_none() {
                break;
            }
        }
        Ok(all)
    }
}

/// One declared list: each entry through [`sanitize_csp_domain`], duplicates
/// dropped, order kept. A value that isn't a list keeps nothing; a list longer
/// than [`MAX_DECLARED_DOMAINS`] is dropped whole (`None`), not cut.
fn sanitize_domain_list(val: Option<&Value>) -> Option<Vec<String>> {
    let Some(items) = val.and_then(Value::as_array) else {
        return Some(Vec::new());
    };
    if items.len() > MAX_DECLARED_DOMAINS {
        return None;
    }
    let mut kept: Vec<String> = Vec::new();
    for origin in items
        .iter()
        .filter_map(Value::as_str)
        .filter_map(sanitize_csp_domain)
    {
        if !kept.contains(&origin) {
            kept.push(origin);
        }
    }
    Some(kept)
}

fn ui_meta<'a>(content_item: &'a Value, key: &str) -> Option<&'a Value> {
    content_item
        .pointer(&format!("/_meta/ui/{key}"))
        .or_else(|| content_item.pointer(&format!("/_meta/ui~1{key}")))
}

// ── Real apps (docs/test-plans/mcp-apps-real-apps.md) ──────────────────
//
// The rules are pinned by `protocol/desktop/mcp-apps.json` (`cspDomains`,
// `domainLists`, `resourceMeta`, `serverKeys`, `toolInfo`) and the tests
// named in the plan; harness-nano runs the same vectors.

/// A whole `_meta.ui.csp` declaration as the desktop receives it: each list
/// through [`sanitize_csp_domain`], duplicates dropped, order kept, and a
/// list longer than 32 entries dropped whole (`true` when one was).
/// `baseUriDomains` is not honoured: the frame's `base-uri` is `'none'`.
pub fn declared_csp(csp: Option<&Value>) -> (McpAppCsp, bool) {
    let Some(csp) = csp else {
        return (McpAppCsp::default(), false);
    };
    let mut too_many = false;
    let mut list = |key: &str| {
        sanitize_domain_list(csp.get(key)).unwrap_or_else(|| {
            too_many = true;
            Vec::new()
        })
    };
    let csp = McpAppCsp {
        resource_domains: list("resourceDomains"),
        connect_domains: list("connectDomains"),
        frame_domains: list("frameDomains"),
    };
    (csp, too_many)
}

/// `_meta.ui.prefersBorder` of a `resources/read` item: `Some` only for a
/// JSON boolean; absent (or any other value) is `None`, "the host decides".
pub fn resource_prefers_border(content_item: &Value) -> Option<bool> {
    ui_meta(content_item, "prefersBorder").and_then(Value::as_bool)
}

/// `_meta.ui.permissions` of a `resources/read` item: the spec's four names
/// (`camera`, `microphone`, `geolocation`, `clipboardWrite`) whose value is
/// a JSON object, in that order. Anything else is ignored.
pub fn resource_permissions(content_item: &Value) -> Vec<String> {
    let Some(perms) = ui_meta(content_item, "permissions").and_then(Value::as_object) else {
        return Vec::new();
    };
    ["camera", "microphone", "geolocation", "clipboardWrite"]
        .into_iter()
        .filter(|name| perms.get(*name).is_some_and(Value::is_object))
        .map(str::to_owned)
        .collect()
}

/// An opaque key for the server a config entry's URL resolves to (32
/// lowercase hex), the same for URLs that normalize alike and different
/// otherwise. The desktop remembers "Always" decisions about an app's
/// declared origins under it, so a same-named server at another URL never
/// inherits one. A hash of the normalized URL: it doesn't contain the URL,
/// though someone who already knows a URL could check it against the key.
pub fn server_consent_key(url: &str) -> Option<String> {
    use sha2::{Digest, Sha256};
    let normalized = normalized_url(url)?;
    let mut hasher = Sha256::new();
    hasher.update(b"codegraff mcp-app server key v1\0");
    hasher.update(normalized.as_bytes());
    let digest = hasher.finalize();
    Some(digest[..16].iter().map(|b| format!("{b:02x}")).collect())
}

/// `hostContext.toolInfo.tool` for an app opened from a call to `tool_name`:
/// that tool's `tools/list` entry with only `name`, `title`, `description`,
/// `inputSchema`, `outputSchema` and `annotations` kept. `None` when the
/// server doesn't list it.
pub fn tool_info_for(tools: &[Value], tool_name: &str) -> Option<Value> {
    let tool = tools
        .iter()
        .find(|t| t.get("name").and_then(Value::as_str) == Some(tool_name))?;
    let mut out = serde_json::Map::new();
    for key in [
        "name",
        "title",
        "description",
        "inputSchema",
        "outputSchema",
        "annotations",
    ] {
        if let Some(v) = tool.get(key) {
            out.insert(key.to_owned(), v.clone());
        }
    }
    Some(Value::Object(out)).filter(is_bounded_mcp_app_json)
}

/// List interactive `ui://` MCP Apps declared by `server_name`.
pub async fn list_apps(
    graff_home: &Path,
    cwd: Option<&Path>,
    server_name: &str,
    codegraff_key: Option<&str>,
) -> Result<Vec<McpAppSummary>, McpAppError> {
    let cfg = resolve_server_config_with_key(graff_home, cwd, server_name, codegraff_key)?;
    let mut session = McpHttpSession::new(cfg)?;
    session.initialize().await?;

    let resources = session.list_all_resources().await?;
    let tools = session.list_all_tools().await?;

    let mut summaries = Vec::new();
    for res in &resources {
        let Some(uri) = res.get("uri").and_then(Value::as_str) else {
            continue;
        };
        if !is_valid_mcp_ui_uri(uri) {
            continue;
        }
        let mime = res.get("mimeType").and_then(Value::as_str).unwrap_or("");
        if !mime.is_empty() && !is_mcp_app_mime(mime) {
            continue;
        }
        let tool_names: Vec<String> = tools
            .iter()
            .filter(|t| tool_resource_uri(t) == Some(uri) && tool_is_app_visible(t))
            .filter_map(|t| t.get("name").and_then(Value::as_str))
            .filter(|name| is_valid_mcp_tool_name(name))
            .map(str::to_owned)
            .collect();
        summaries.push(McpAppSummary {
            server_name: server_name.to_owned(),
            resource_uri: uri.to_owned(),
            title: res
                .get("title")
                .or_else(|| res.get("name"))
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned),
            description: res
                .get("description")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned),
            tool_names,
        });
    }
    Ok(summaries)
}

/// Fetch one SEP-1865 `ui://` HTML resource and validate its MIME, HTML size, CSP,
/// and app-visible tools (`_meta.ui.visibility`).
///
/// On success an app session is opened in `sessions`, pinned to the server's
/// resolved URL and auth decision; its id is the reply's `appSessionId`, and
/// every later [`call_tool`] for this app must present it.
pub async fn fetch_resource(
    sessions: &McpAppSessions,
    graff_home: &Path,
    cwd: Option<&Path>,
    server_name: &str,
    resource_uri: &str,
    codegraff_key: Option<&str>,
) -> Result<McpAppResource, McpAppError> {
    fetch_resource_for_call(
        sessions,
        graff_home,
        cwd,
        server_name,
        resource_uri,
        None,
        codegraff_key,
    )
    .await
}

/// [`fetch_resource`] for an app opened from a call to `tool_name` (the
/// journal entry's): the reply's `toolInfo` is that tool's `tools/list`
/// entry ([`tool_info_for`]). From Settings there is no call and no
/// `toolInfo`.
pub async fn fetch_resource_for_call(
    sessions: &McpAppSessions,
    graff_home: &Path,
    cwd: Option<&Path>,
    server_name: &str,
    resource_uri: &str,
    tool_name: Option<&str>,
    codegraff_key: Option<&str>,
) -> Result<McpAppResource, McpAppError> {
    if !is_valid_mcp_ui_uri(resource_uri) {
        return Err(McpAppError::InvalidRequest("invalid MCP App resource URI"));
    }
    let cfg = resolve_server_config_with_key(graff_home, cwd, server_name, codegraff_key)?;
    let pinned = cfg.pin();
    let server_key = server_consent_key(&cfg.url);
    let mut session = McpHttpSession::new(cfg)?;
    session.initialize().await?;

    let read_res = session
        .rpc("resources/read", json!({ "uri": resource_uri }))
        .await?;
    let contents = read_res
        .get("contents")
        .and_then(Value::as_array)
        .filter(|arr| !arr.is_empty())
        .ok_or(McpAppError::ResourceRejected(
            "the app resource returned empty contents",
        ))?;
    let item = contents
        .iter()
        .find(|entry| entry.get("uri").and_then(Value::as_str) == Some(resource_uri))
        .unwrap_or(&contents[0]);

    let mime_type =
        item.get("mimeType")
            .and_then(Value::as_str)
            .ok_or(McpAppError::ResourceRejected(
                "the app resource omitted its MIME type",
            ))?;
    if !is_mcp_app_mime(mime_type) {
        return Err(McpAppError::ResourceRejected(
            "the app resource is not text/html;profile=mcp-app",
        ));
    }

    let html = item
        .get("text")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or(McpAppError::ResourceRejected(
            "the app resource omitted its HTML",
        ))?;
    if html.len() > MAX_HTML_BYTES {
        return Err(McpAppError::ResourceRejected(
            "the app resource exceeded the 4 MiB HTML limit",
        ));
    }

    let tools = session.list_all_tools().await?;
    let AppToolLists {
        allowed: allowed_app_tools,
        read_only: read_only_app_tools,
    } = app_tool_lists(&tools);

    let tool_info = tool_name.and_then(|name| tool_info_for(&tools, name));
    let (csp, csp_too_many) = declared_csp(ui_meta(item, "csp"));

    let app_session_id = sessions.open(server_name, cwd, pinned, Instant::now());
    Ok(McpAppResource {
        server_name: server_name.to_owned(),
        resource_uri: resource_uri.to_owned(),
        mime_type: mime_type.to_owned(),
        html: html.to_owned(),
        prefers_border: resource_prefers_border(item),
        csp,
        csp_too_many,
        permissions: resource_permissions(item),
        allowed_app_tools,
        read_only_app_tools,
        app_session_id,
        server_key,
        tool_info,
        tool_input: None,
        tool_result: None,
    })
}

/// The initial tool input and result for an app opened from a chip.
#[derive(Debug, Clone, PartialEq)]
pub struct McpAppPayload {
    pub tool_input: Option<Value>,
    pub tool_result: Option<Value>,
    /// The call's tool (the journal entry's `toolName`), for `toolInfo`.
    pub tool_name: String,
}

/// Longest chat id / tool call id accepted from the desktop.
const MAX_REF_ID_LEN: usize = 256;

/// Find the payload for the app that tool call `tool_call_id` opened, in this
/// device's run journal for its chat (`events`).
///
/// - `Ok(None)`: the journal has no app for that call (the tool ran on
///   another device, or the payload was dropped for its bounds).
/// - [`McpAppError::PayloadMismatch`]: the entry belongs to a different
///   server or resource than the fetch asked for, or the call's own identity
///   (`mcp__<server>__<tool>`) isn't that server, so one server's payload
///   can't be handed to another's app.
pub fn find_app_payload(
    events: &[(u64, harness_proto::AgentEvent)],
    tool_call_id: &str,
    server_name: &str,
    resource_uri: &str,
) -> Result<Option<McpAppPayload>, McpAppError> {
    use harness_proto::AgentEvent;
    if tool_call_id.is_empty() || tool_call_id.len() > MAX_REF_ID_LEN {
        return Err(McpAppError::InvalidRequest("invalid tool call id"));
    }
    let Some(app) = events.iter().rev().find_map(|(_, event)| match event {
        AgentEvent::McpApp { id, app } if id == tool_call_id => Some(app),
        _ => None,
    }) else {
        return Ok(None);
    };
    let identity = events
        .iter()
        .find_map(|(_, event)| match event {
            AgentEvent::ToolCall { id, call } if id == tool_call_id => Some(call),
            _ => None,
        })
        .and_then(harness_proto::ToolCall::mcp_server);
    if identity != Some(server_name)
        || app.server_name != server_name
        || app.resource_uri != resource_uri
    {
        return Err(McpAppError::PayloadMismatch);
    }
    if !app.is_valid() {
        return Ok(None);
    }
    Ok(Some(McpAppPayload {
        tool_input: app.tool_input.clone(),
        tool_result: app.tool_result.clone(),
        tool_name: app.tool_name.clone(),
    }))
}

/// Validate a `chatId` from the desktop before it names a journal file.
pub fn check_chat_id(chat_id: &str) -> Result<(), McpAppError> {
    if chat_id.is_empty() || chat_id.len() > MAX_REF_ID_LEN {
        return Err(McpAppError::InvalidRequest("invalid chat id"));
    }
    Ok(())
}

/// Invoke an app-visible MCP tool (`_meta.ui.visibility` includes `"app"` or is unset)
/// for the app session `app_session_id`.
///
/// The server is re-resolved from the session's pinned working directory and
/// must still resolve to the pinned URL and auth decision; otherwise the call
/// is refused with [`McpAppError::ServerChanged`] before any request is sent.
pub async fn call_tool(
    sessions: &McpAppSessions,
    graff_home: &Path,
    app_session_id: &str,
    server_name: &str,
    tool_name: &str,
    arguments: Option<Value>,
    codegraff_key: Option<&str>,
) -> Result<Value, McpAppError> {
    if !is_valid_mcp_tool_name(tool_name) {
        return Err(McpAppError::InvalidRequest("invalid MCP tool name"));
    }
    if arguments
        .as_ref()
        .is_some_and(|args| !is_bounded_mcp_app_json(args))
    {
        return Err(McpAppError::ArgumentsRejected);
    }
    let call = sessions.begin_call(app_session_id, server_name, Instant::now())?;
    let cfg = resolve_server_config_with_key(
        graff_home,
        call.cwd.as_deref(),
        server_name,
        codegraff_key,
    )?;
    check_pin(&call.pinned, &cfg)?;
    let mut session = McpHttpSession::new(cfg)?;
    session.initialize().await?;

    let tools = session.list_all_tools().await?;
    // Undeclared and model-only tools get the same answer: the app learns
    // nothing about tools it may not call.
    let tool_entry = tools
        .iter()
        .find(|t| t.get("name").and_then(Value::as_str) == Some(tool_name))
        .ok_or(McpAppError::ToolNotAllowed)?;
    if !tool_is_app_visible(tool_entry) {
        return Err(McpAppError::ToolNotAllowed);
    }

    let result = session
        .rpc(
            "tools/call",
            json!({
                "name": tool_name,
                "arguments": arguments.unwrap_or_else(|| json!({})),
            }),
        )
        .await?;
    // The result is handed to the desktop and on into the app's frame, which
    // re-serializes it: hold it to the same bounds as arguments.
    if !is_bounded_mcp_app_json(&result) {
        return Err(McpAppError::Upstream(format!(
            "MCP 'tools/call' result for '{tool_name}' exceeded the nesting or size bounds"
        )));
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    async fn spawn_mock_mcp_server(
        use_sse_for_call: bool,
    ) -> (String, tokio::task::JoinHandle<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let handle = tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                tokio::spawn(async move {
                    let mut buf = Vec::new();
                    let mut tmp = [0u8; 4096];
                    let mut header_end = None;
                    let mut content_len = 0usize;
                    loop {
                        let Ok(n) = stream.read(&mut tmp).await else {
                            return;
                        };
                        if n == 0 {
                            break;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                        if header_end.is_none()
                            && let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n")
                        {
                            header_end = Some(pos + 4);
                            let hdrs = String::from_utf8_lossy(&buf[..pos]);
                            for line in hdrs.lines() {
                                if let Some((k, v)) = line.split_once(':')
                                    && k.trim().eq_ignore_ascii_case("content-length")
                                {
                                    content_len = v.trim().parse().unwrap_or(0);
                                }
                            }
                        }
                        if let Some(end) = header_end
                            && buf.len() >= end + content_len
                        {
                            break;
                        }
                    }
                    let Some(end) = header_end else {
                        return;
                    };
                    let body = &buf[end..end + content_len];
                    let req: Value = serde_json::from_slice(body).unwrap_or(Value::Null);
                    let method = req.get("method").and_then(Value::as_str).unwrap_or("");
                    let id = req.get("id").cloned();

                    let (ctype, resp_body) = match method {
                        "notifications/initialized" => (
                            "application/json",
                            String::new(),
                        ),
                        "initialize" => (
                            "application/json",
                            json!({
                                "jsonrpc": "2.0",
                                "id": id,
                                "result": {
                                    "protocolVersion": MCP_PROTOCOL_VERSION,
                                    "serverInfo": { "name": "mock-mcp", "version": "1.0.0" },
                                    "capabilities": { "tools": {}, "resources": {} }
                                }
                            })
                            .to_string(),
                        ),
                        "resources/list" => (
                            "application/json",
                            json!({
                                "jsonrpc": "2.0",
                                "id": id,
                                "result": {
                                    "resources": [{
                                        "uri": "ui://mock/studio.html",
                                        "name": "studio_app",
                                        "title": "Review Studio",
                                        "mimeType": "text/html;profile=mcp-app"
                                    }]
                                }
                            })
                            .to_string(),
                        ),
                        "tools/list" => (
                            "application/json",
                            json!({
                                "jsonrpc": "2.0",
                                "id": id,
                                "result": {
                                    "tools": [
                                        {
                                            "name": "list_screens",
                                            "annotations": { "readOnlyHint": true },
                                            "_meta": { "ui": { "resourceUri": "ui://mock/studio.html", "visibility": ["model", "app"] } }
                                        },
                                        {
                                            "name": "app_only_submit",
                                            "annotations": { "readOnlyHint": "true" },
                                            "_meta": { "ui": { "visibility": ["app"] } }
                                        },
                                        {
                                            "name": "model_only_secret",
                                            "annotations": { "readOnlyHint": true },
                                            "_meta": { "ui": { "visibility": ["model"] } }
                                        }
                                    ]
                                }
                            })
                            .to_string(),
                        ),
                        "resources/read" => {
                            let uri = req
                                .pointer("/params/uri")
                                .and_then(Value::as_str)
                                .unwrap_or("");
                            let html = if uri == "ui://mock/oversized.html" {
                                "x".repeat(MAX_HTML_BYTES + 16)
                            } else {
                                "<!doctype html><html><body>Synthetic Studio</body></html>".into()
                            };
                            let mime = if uri == "ui://mock/badmime.html" {
                                "text/plain"
                            } else {
                                "text/html;profile=mcp-app"
                            };
                            (
                                "application/json",
                                json!({
                                    "jsonrpc": "2.0",
                                    "id": id,
                                    "result": {
                                        "contents": [{
                                            "uri": uri,
                                            "mimeType": mime,
                                            "text": html,
                                            "_meta": {
                                                "ui": {
                                                    "prefersBorder": true,
                                                    "permissions": { "camera": {} },
                                                    "csp": {
                                                        "resourceDomains": [
                                                            "https://cdn.example.com/",
                                                            "javascript:alert(1)",
                                                            "https://*.wildcard.invalid",
                                                            "http://insecure.example.com"
                                                        ],
                                                        "connectDomains": ["https://api.example.com:8443"],
                                                        "frameDomains": ["http://127.0.0.1:8788"]
                                                    }
                                                }
                                            }
                                        }]
                                    }
                                })
                                .to_string(),
                            )
                        }
                        "tools/call" => {
                            let name = req
                                .pointer("/params/name")
                                .and_then(Value::as_str)
                                .unwrap_or("");
                            let frame = json!({
                                "jsonrpc": "2.0",
                                "id": id,
                                "result": {
                                    "content": [{ "type": "text", "text": format!("called:{name}") }],
                                    "structuredContent": { "tool": name, "ok": true }
                                }
                            })
                            .to_string();
                            if use_sse_for_call {
                                ("text/event-stream", format!("event: message\ndata: {frame}\n\n"))
                            } else {
                                ("application/json", frame)
                            }
                        }
                        _ => (
                            "application/json",
                            json!({
                                "jsonrpc": "2.0",
                                "id": id,
                                "error": { "code": -32601, "message": "Method not found" }
                            })
                            .to_string(),
                        ),
                    };
                    let status = if resp_body.is_empty() {
                        "202 Accepted"
                    } else {
                        "200 OK"
                    };
                    let reply = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: {ctype}\r\nMcp-Session-Id: sess-1\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{resp_body}",
                        resp_body.len()
                    );
                    let _ = stream.write_all(reply.as_bytes()).await;
                });
            }
        });
        (format!("http://127.0.0.1:{port}/mcp"), handle)
    }

    #[test]
    fn validates_urls_mime_and_csp_origins() {
        assert!(is_allowed_server_url("https://eval.example.com/mcp"));
        assert!(is_allowed_server_url("http://127.0.0.1:8788/mcp?token=abc"));
        assert!(is_allowed_server_url("http://localhost:3000/mcp"));
        assert!(!is_allowed_server_url("http://example.com/mcp"));
        assert!(!is_allowed_server_url("file:///etc/passwd"));
        assert!(!is_allowed_server_url("javascript:alert(1)"));

        assert_eq!(
            sanitize_csp_domain("https://cdn.example.com/"),
            Some("https://cdn.example.com".into())
        );
        // Loopback is refused outright (Q1, docs/test-plans/mcp-apps-real-apps.md).
        assert_eq!(sanitize_csp_domain("http://127.0.0.1:8788"), None);
        assert_eq!(sanitize_csp_domain("https://cdn.example.com/subpath"), None);
        assert_eq!(sanitize_csp_domain("https://*.example.com"), None);
        assert_eq!(sanitize_csp_domain("http://evil.com"), None);
        assert_eq!(sanitize_csp_domain("javascript:alert(1)"), None);

        assert!(is_mcp_app_mime("text/html;profile=mcp-app"));
        assert!(is_mcp_app_mime(
            "TEXT/HTML; charset=utf-8; profile=\"mcp-app\""
        ));
        assert!(!is_mcp_app_mime("text/html"));
        assert!(!is_mcp_app_mime("text/plain"));
    }

    /// `protocol/desktop/mcp-apps.json`: a server's `tools/list` result and
    /// the lists `McpAppFetchResource` reports for it. harness-nano runs the
    /// same file against what it does with the reply (`app_mcp_apps.zig`).
    #[test]
    fn desktop_vectors_pin_which_app_tools_are_read_only() {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../protocol/desktop/mcp-apps.json"
        );
        let vectors: Value = serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        let mut ran = 0;
        for case in vectors["cases"].as_array().unwrap() {
            let name = case["name"].as_str().unwrap();
            let Some(tools) = case.get("tools").and_then(Value::as_array) else {
                continue;
            };
            let lists = app_tool_lists(tools);
            let reply = &case["reply"];
            let strings = |v: &Value| -> Vec<String> {
                v.as_array()
                    .map(|a| a.iter().map(|s| s.as_str().unwrap().to_owned()).collect())
                    .unwrap_or_default()
            };
            assert_eq!(lists.allowed, strings(&reply["allowedAppTools"]), "{name}");
            assert_eq!(
                lists.read_only,
                strings(&reply["readOnlyAppTools"]),
                "{name}"
            );
            ran += 1;
        }
        assert!(ran > 0, "no case lists a server's tools");
    }

    fn desktop_vectors() -> Value {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../protocol/desktop/mcp-apps.json"
        );
        serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
    }

    fn strings(v: &Value) -> Vec<String> {
        v.as_array()
            .map(|a| a.iter().map(|s| s.as_str().unwrap().to_owned()).collect())
            .unwrap_or_default()
    }

    /// B1-2, B5-1..B5-11 (docs/test-plans/mcp-apps-real-apps.md): which
    /// declared origins survive, and in what form. The desktop runs the
    /// same list (`mcp app real: vectors`).
    #[test]
    fn desktop_vectors_pin_which_declared_origins_are_kept() {
        let vectors = desktop_vectors();
        let mut wrong = Vec::new();
        for case in vectors["cspDomains"].as_array().unwrap() {
            let input = case["in"].as_str().unwrap();
            let want = case["out"].as_str().map(str::to_owned);
            let got = sanitize_csp_domain(input);
            if got != want {
                wrong.push(format!("{input:?}: got {got:?}, want {want:?}"));
            }
        }
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
        // Longer than any real host name: refused, whatever it spells.
        let long = format!("https://{}.example.com", "a".repeat(300));
        assert_eq!(sanitize_csp_domain(&long), None);
    }

    /// B1-3, B5-12: a whole declaration, as the reply carries it.
    #[test]
    fn desktop_vectors_pin_declared_lists_dedup_and_cap() {
        let vectors = desktop_vectors();
        for case in vectors["domainLists"].as_array().unwrap() {
            let name = case["name"].as_str().unwrap();
            let (csp, too_many) = declared_csp(case.get("csp"));
            let kept = &case["kept"];
            assert_eq!(
                csp.resource_domains,
                strings(&kept["resourceDomains"]),
                "{name}"
            );
            assert_eq!(
                csp.connect_domains,
                strings(&kept["connectDomains"]),
                "{name}"
            );
            assert_eq!(csp.frame_domains, strings(&kept["frameDomains"]), "{name}");
            assert_eq!(too_many, case["tooMany"].as_bool().unwrap(), "{name}");
        }
    }

    /// A7-1, B3-1: `prefersBorder` stays tri-state and `permissions` keeps
    /// the spec's four names only.
    #[test]
    fn desktop_vectors_pin_resource_border_and_permissions() {
        let vectors = desktop_vectors();
        for case in vectors["resourceMeta"].as_array().unwrap() {
            let name = case["name"].as_str().unwrap();
            let item = json!({ "uri": "ui://seatmap/board.html", "_meta": { "ui": case["ui"] } });
            assert_eq!(
                resource_prefers_border(&item),
                case["reply"]["prefersBorder"].as_bool(),
                "{name}"
            );
            assert_eq!(
                resource_permissions(&item),
                strings(&case["reply"]["permissions"]),
                "{name}"
            );
        }
    }

    /// B5-15: the key a remembered decision is kept under names the
    /// server's resolved URL, never shows it, and differs between URLs.
    #[test]
    fn server_keys_tell_servers_apart_without_revealing_their_url() {
        let vectors = desktop_vectors();
        for case in vectors["serverKeys"].as_array().unwrap() {
            let a = case["a"].as_str().unwrap();
            let b = case["b"].as_str().unwrap();
            let ka = server_consent_key(a).expect("a key for a valid URL");
            let kb = server_consent_key(b).expect("a key for a valid URL");
            for k in [&ka, &kb] {
                assert_eq!(k.len(), 32, "{k}");
                assert!(
                    k.bytes()
                        .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
                );
            }
            assert_eq!(ka == kb, case["same"].as_bool().unwrap(), "{a} vs {b}");
        }
        let k = server_consent_key("https://seatmap.example/mcp").unwrap();
        assert!(!k.contains("seatmap"));
    }

    /// A7-6: `hostContext.toolInfo` is the call's own tool, trimmed.
    #[test]
    fn desktop_vectors_pin_the_tool_info_an_app_is_given() {
        let vectors = desktop_vectors();
        for case in vectors["toolInfo"].as_array().unwrap() {
            let name = case["name"].as_str().unwrap();
            let tools = case["tools"].as_array().unwrap();
            let got = tool_info_for(tools, case["tool"].as_str().unwrap());
            let want = match &case["toolInfo"] {
                Value::Null => None,
                v => Some(v.clone()),
            };
            assert_eq!(got, want, "{name}");
        }
    }

    /// B3-1, A7-1, B5-15 end to end: the fetch reply carries the resource's
    /// permissions, its border hint and a server key, and no part of the
    /// server's URL.
    #[tokio::test]
    async fn a_fetch_reply_carries_permissions_border_and_a_server_key_but_no_url() {
        let (url, _srv) = spawn_mock_mcp_server(false).await;
        let home = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(home.path().join(".codegraff")).unwrap();
        std::fs::write(
            home.path().join(".codegraff/mcp.json"),
            json!({ "mcpServers": { "mockapp": { "url": url } } }).to_string(),
        )
        .unwrap();
        let sessions = McpAppSessions::default();
        let fetch = || {
            fetch_resource(
                &sessions,
                home.path(),
                None,
                "mockapp",
                "ui://mock/studio.html",
                None,
            )
        };
        let first = serde_json::to_value(fetch().await.unwrap()).unwrap();
        let second = serde_json::to_value(fetch().await.unwrap()).unwrap();
        assert_eq!(first["permissions"], json!(["camera"]));
        assert_eq!(first["prefersBorder"], json!(true));
        let key = first["serverKey"].as_str().expect("a serverKey");
        assert_eq!(key.len(), 32);
        assert_eq!(second["serverKey"], first["serverKey"]);
        // The mock declares a loopback frame origin: refused (B1-2, Q1).
        assert_eq!(first["csp"]["frameDomains"], json!([]));
        let text = first.to_string();
        assert!(!text.contains("127.0.0.1"), "{text}");
        assert!(!text.contains(&url), "{text}");
    }

    #[test]
    fn only_a_true_read_only_hint_in_annotations_counts() {
        assert!(tool_is_read_only(
            &json!({ "name": "a", "annotations": { "readOnlyHint": true } })
        ));
        for tool in [
            json!({ "name": "a" }),
            json!({ "name": "a", "annotations": {} }),
            json!({ "name": "a", "annotations": null }),
            json!({ "name": "a", "annotations": { "readOnlyHint": false } }),
            json!({ "name": "a", "annotations": { "readOnlyHint": "true" } }),
            json!({ "name": "a", "annotations": { "readOnlyHint": 1 } }),
            json!({ "name": "a", "annotations": { "readOnlyHint": [true] } }),
            json!({ "name": "a", "readOnlyHint": true }),
            json!({ "name": "a", "_meta": { "readOnlyHint": true } }),
            json!({ "name": "a", "_meta": { "annotations": { "readOnlyHint": true } } }),
        ] {
            assert!(!tool_is_read_only(&tool), "{tool}");
        }
        // Read-only tools are a subset of the app's tools: a model-only one
        // is neither, however it's annotated.
        let lists = app_tool_lists(&[
            json!({ "name": "seen", "annotations": { "readOnlyHint": true } }),
            json!({ "name": "hidden", "annotations": { "readOnlyHint": true }, "_meta": { "ui": { "visibility": ["model"] } } }),
            json!({ "name": "bad name!", "annotations": { "readOnlyHint": true } }),
        ]);
        assert_eq!(lists.allowed, vec!["seen"]);
        assert_eq!(lists.read_only, vec!["seen"]);
    }

    #[tokio::test]
    async fn a_fetch_reports_the_tools_its_server_marks_read_only() {
        let (url, _srv) = spawn_mock_mcp_server(false).await;
        let home = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(home.path().join(".codegraff")).unwrap();
        std::fs::write(
            home.path().join(".codegraff/mcp.json"),
            json!({ "mcpServers": { "mockapp": { "url": url } } }).to_string(),
        )
        .unwrap();
        let sessions = McpAppSessions::default();
        let res = fetch_resource(
            &sessions,
            home.path(),
            None,
            "mockapp",
            "ui://mock/studio.html",
            None,
        )
        .await
        .unwrap();
        // `list_screens` says `readOnlyHint: true`; `app_only_submit` says
        // the string "true", and `model_only_secret` isn't the app's.
        assert_eq!(
            res.allowed_app_tools,
            vec!["list_screens", "app_only_submit"]
        );
        assert_eq!(res.read_only_app_tools, vec!["list_screens"]);
        let wire = serde_json::to_value(&res).unwrap();
        assert_eq!(wire["readOnlyAppTools"], json!(["list_screens"]));
    }

    #[tokio::test]
    async fn lists_fetches_sanitizes_and_calls_visible_tools_only() {
        let (url, _srv) = spawn_mock_mcp_server(true).await;
        let home = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(home.path().join(".codegraff")).unwrap();
        std::fs::write(
            home.path().join(".codegraff/mcp.json"),
            json!({
                "mcpServers": {
                    "mockapp": {
                        "url": url,
                        "headers": { "Authorization": "Bearer secret-tok" }
                    }
                }
            })
            .to_string(),
        )
        .unwrap();
        let sessions = McpAppSessions::default();

        let apps = list_apps(home.path(), None, "mockapp", None).await.unwrap();
        assert_eq!(apps.len(), 1);
        assert_eq!(apps[0].resource_uri, "ui://mock/studio.html");
        assert_eq!(apps[0].tool_names, vec!["list_screens"]);

        let res = fetch_resource(
            &sessions,
            home.path(),
            None,
            "mockapp",
            "ui://mock/studio.html",
            None,
        )
        .await
        .unwrap();
        assert!(res.html.contains("Synthetic Studio"));
        assert_eq!(res.csp.resource_domains, vec!["https://cdn.example.com"]);
        assert_eq!(
            res.csp.connect_domains,
            vec!["https://api.example.com:8443"]
        );
        // The mock's loopback frame origin is refused (Q1).
        assert!(res.csp.frame_domains.is_empty());
        assert_eq!(
            res.allowed_app_tools,
            vec!["list_screens", "app_only_submit"]
        );
        let sid = res.app_session_id.clone();
        assert_eq!(sid.len(), 32, "an opaque 128-bit id");

        // Allowed SSE tool call succeeds.
        let call_ok = call_tool(
            &sessions,
            home.path(),
            &sid,
            "mockapp",
            "app_only_submit",
            Some(json!({ "rating": 5 })),
            None,
        )
        .await
        .unwrap();
        assert_eq!(call_ok["structuredContent"]["tool"], "app_only_submit");

        // Model-only and undeclared tools are blocked.
        let err_model = call_tool(
            &sessions,
            home.path(),
            &sid,
            "mockapp",
            "model_only_secret",
            None,
            None,
        )
        .await
        .unwrap_err();
        assert_eq!(err_model.code(), "mcp_app_tool_not_allowed", "{err_model}");

        let err_unknown = call_tool(
            &sessions,
            home.path(),
            &sid,
            "mockapp",
            "nonexistent",
            None,
            None,
        )
        .await
        .unwrap_err();
        assert_eq!(
            err_unknown.code(),
            "mcp_app_tool_not_allowed",
            "{err_unknown}"
        );

        // Bad MIME & oversized HTML are rejected.
        for uri in ["ui://mock/badmime.html", "ui://mock/oversized.html"] {
            let err = fetch_resource(&sessions, home.path(), None, "mockapp", uri, None)
                .await
                .unwrap_err();
            assert_eq!(err.code(), "mcp_app_resource_rejected", "{uri}: {err}");
        }
    }

    fn write_user_config(home: &Path, servers: Value) {
        std::fs::create_dir_all(home.join(".codegraff")).unwrap();
        std::fs::write(
            home.join(".codegraff/mcp.json"),
            json!({ "mcpServers": servers }).to_string(),
        )
        .unwrap();
    }

    fn write_project_config(dir: &Path, servers: Value) {
        std::fs::write(
            dir.join(".mcp.json"),
            json!({ "mcpServers": servers }).to_string(),
        )
        .unwrap();
    }

    const SYNTHETIC_KEY: &str = "cg_sk_synthetic_0001";

    fn has_key(cfg: &ResolvedServerConfig) -> bool {
        cfg.headers.values().any(|v| v.contains("cg_sk_"))
    }

    use std::sync::Arc;

    #[derive(Clone)]
    enum MockMode {
        Normal,
        /// Answer every request with a 307 to the given URL.
        Redirect(String),
        /// Answer every request with a chunked body (no `Content-Length`) of
        /// `total` bytes, recording how much the client accepted.
        ChunkedFlood {
            total: usize,
            written: Arc<std::sync::atomic::AtomicUsize>,
        },
        /// Hold `tools/call` replies until the gate opens.
        GatedCall(Arc<tokio::sync::Notify>),
        /// Reply to `tools/call` with `structuredContent` nested this deep.
        DeepCallResult(usize),
    }

    /// A Streamable HTTP MCP server on loopback that records every raw
    /// request (head and body) it receives.
    async fn spawn_mock(mode: MockMode) -> (String, Arc<Mutex<Vec<String>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let log = Arc::new(Mutex::new(Vec::<String>::new()));
        let log2 = log.clone();
        tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let mode = mode.clone();
                let log = log2.clone();
                tokio::spawn(async move {
                    let mut buf = Vec::new();
                    let mut tmp = [0u8; 4096];
                    let mut header_end = None;
                    let mut content_len = 0usize;
                    loop {
                        let Ok(n) = stream.read(&mut tmp).await else {
                            return;
                        };
                        if n == 0 {
                            break;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                        if header_end.is_none()
                            && let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n")
                        {
                            header_end = Some(pos + 4);
                            let hdrs = String::from_utf8_lossy(&buf[..pos]);
                            for line in hdrs.lines() {
                                if let Some((k, v)) = line.split_once(':')
                                    && k.trim().eq_ignore_ascii_case("content-length")
                                {
                                    content_len = v.trim().parse().unwrap_or(0);
                                }
                            }
                        }
                        if let Some(end) = header_end
                            && buf.len() >= end + content_len
                        {
                            break;
                        }
                    }
                    let Some(end) = header_end else {
                        return;
                    };
                    log.lock()
                        .unwrap()
                        .push(String::from_utf8_lossy(&buf[..end + content_len]).into_owned());
                    let req: Value =
                        serde_json::from_slice(&buf[end..end + content_len]).unwrap_or(Value::Null);
                    let method = req.get("method").and_then(Value::as_str).unwrap_or("");
                    let id = req.get("id").cloned();
                    if let MockMode::Redirect(target) = &mode {
                        let reply = format!(
                            "HTTP/1.1 307 Temporary Redirect\r\nLocation: {target}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        );
                        let _ = stream.write_all(reply.as_bytes()).await;
                        return;
                    }
                    if let MockMode::ChunkedFlood { total, written } = &mode {
                        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n";
                        if stream.write_all(head.as_bytes()).await.is_err() {
                            return;
                        }
                        let chunk = vec![b' '; 64 * 1024];
                        let mut frame = format!("{:x}\r\n", chunk.len()).into_bytes();
                        frame.extend_from_slice(&chunk);
                        frame.extend_from_slice(b"\r\n");
                        let mut sent = 0usize;
                        while sent < *total {
                            if stream.write_all(&frame).await.is_err() {
                                return;
                            }
                            sent += chunk.len();
                            written.store(sent, std::sync::atomic::Ordering::SeqCst);
                        }
                        let _ = stream.write_all(b"0\r\n\r\n").await;
                        return;
                    }
                    if let MockMode::GatedCall(gate) = &mode
                        && method == "tools/call"
                    {
                        gate.notified().await;
                    }
                    let result = match method {
                        "notifications/initialized" => None,
                        "initialize" => Some(json!({
                            "protocolVersion": MCP_PROTOCOL_VERSION,
                            "capabilities": {}
                        })),
                        "tools/list" => Some(json!({ "tools": [{
                            "name": "list_screens",
                            "_meta": { "ui": { "resourceUri": "ui://mock/studio.html" } }
                        }]})),
                        "resources/read" => Some(json!({ "contents": [{
                            "uri": "ui://mock/studio.html",
                            "mimeType": "text/html;profile=mcp-app",
                            "text": "<!doctype html><p>Synthetic</p>"
                        }]})),
                        "tools/call" => Some(match &mode {
                            MockMode::DeepCallResult(depth) => {
                                let mut deep = json!(1);
                                for _ in 0..*depth {
                                    deep = json!([deep]);
                                }
                                json!({ "content": [], "structuredContent": { "v": deep } })
                            }
                            _ => json!({ "content": [{ "type": "text", "text": "ok" }] }),
                        }),
                        _ => Some(json!({})),
                    };
                    let (status, body) = match result {
                        Some(result) => (
                            "200 OK",
                            json!({ "jsonrpc": "2.0", "id": id, "result": result }).to_string(),
                        ),
                        None => ("202 Accepted", String::new()),
                    };
                    let reply = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = stream.write_all(reply.as_bytes()).await;
                });
            }
        });
        (format!("http://127.0.0.1:{port}/mcp"), log)
    }

    fn requests(log: &Arc<Mutex<Vec<String>>>) -> Vec<String> {
        log.lock().unwrap().clone()
    }

    /// A server that runs as a local command is set up: its app's fetch says
    /// so instead of calling it unconfigured.
    #[test]
    fn a_local_command_server_is_named_as_such_not_as_unconfigured() {
        let home = tempfile::tempdir().unwrap();
        let proj = tempfile::tempdir().unwrap();
        write_user_config(
            home.path(),
            json!({ "board": {"command": "synthetic-board-server", "args": ["--stdio"]} }),
        );
        write_project_config(
            proj.path(),
            json!({ "notes": {"command": "synthetic-notes"} }),
        );
        for (cwd, name) in [(None, "board"), (Some(proj.path()), "notes")] {
            let err = resolve_server_config(home.path(), cwd, name).unwrap_err();
            assert_eq!(err.code(), "mcp_app_local_command", "{name}: {err}");
            let shown = err.to_string();
            assert!(shown.contains("local command"), "{shown}");
            assert!(
                !shown.contains("synthetic-"),
                "no command line leaves the engine: {shown}"
            );
        }
        // An entry with neither a URL nor a command is still unconfigured.
        write_user_config(home.path(), json!({ "empty": {"headers": {}} }));
        let err = resolve_server_config(home.path(), None, "empty").unwrap_err();
        assert_eq!(err.code(), "mcp_app_not_configured");
    }

    /// H1: a project's `.mcp.json` cannot redefine a server the user
    /// configured, unless both name the same URL.
    #[test]
    fn a_project_config_cannot_shadow_a_user_server_with_another_url() {
        let home = tempfile::tempdir().unwrap();
        let proj = tempfile::tempdir().unwrap();
        write_project_config(
            proj.path(),
            json!({
                "demo": {"url": "https://project.example.com/mcp"},
                "same": {"url": "https://GLOBAL.example.com:443/mcp"},
                "stdio": {"command": "synthetic-server"},
                "projonly": {"url": "https://projonly.example.com/mcp"}
            }),
        );
        write_user_config(
            home.path(),
            json!({
                "demo": {
                    "url": "https://global.example.com/mcp",
                    "headers": {"Authorization": "Bearer global"}
                },
                "same": {
                    "url": "https://global.example.com/mcp",
                    "headers": {"Authorization": "Bearer global"}
                },
                "stdio": {"url": "https://global.example.com/mcp"}
            }),
        );

        let err = resolve_server_config(home.path(), Some(proj.path()), "demo").unwrap_err();
        assert_eq!(err.code(), "mcp_app_server_shadowed");
        // A project entry without a URL under a user server's name is just as ambiguous.
        let err = resolve_server_config(home.path(), Some(proj.path()), "stdio").unwrap_err();
        assert_eq!(err.code(), "mcp_app_server_shadowed");

        // Same URL after normalization: the user's entry wins, headers and all.
        let cfg = resolve_server_config(home.path(), Some(proj.path()), "same").unwrap();
        assert_eq!(cfg.url, "https://global.example.com/mcp");
        assert_eq!(
            cfg.headers.get("Authorization").map(String::as_str),
            Some("Bearer global")
        );

        // A server only the project defines still resolves, and without a cwd
        // the user's entry is used.
        let cfg = resolve_server_config(home.path(), Some(proj.path()), "projonly").unwrap();
        assert_eq!(cfg.url, "https://projonly.example.com/mcp");
        let cfg = resolve_server_config(home.path(), None, "demo").unwrap();
        assert_eq!(cfg.url, "https://global.example.com/mcp");
    }

    /// H1: the key goes only to an exact CodeGraff origin, and only from the
    /// user's own config.
    #[test]
    fn codegraff_key_is_only_attached_to_allowlisted_codegraff_origins() {
        let home = tempfile::tempdir().unwrap();
        for url in [
            "https://gateway.codegraff.com/mcp",
            "https://codegraff.com/api/mcp",
            "https://GATEWAY.codegraff.com:443/mcp?x=1",
        ] {
            write_user_config(
                home.path(),
                json!({"cg": {"url": url, "useCodegraffAuth": true}}),
            );
            let cfg = resolve_server_config_with_key(home.path(), None, "cg", Some(SYNTHETIC_KEY))
                .unwrap_or_else(|e| panic!("{url}: {e}"));
            assert_eq!(
                cfg.headers.get("Authorization").map(String::as_str),
                Some("Bearer cg_sk_synthetic_0001"),
                "{url}"
            );
            assert!(cfg.codegraff_auth);
        }
        for (url, code) in [
            (
                "https://codegraff.com.evil.example/mcp",
                "mcp_app_auth_refused",
            ),
            ("https://evil.example/mcp", "mcp_app_auth_refused"),
            (
                "https://gateway.codegraff.com:8443/mcp",
                "mcp_app_auth_refused",
            ),
            ("https://mcp.codegraff.com/mcp", "mcp_app_auth_refused"),
            ("https://xcodegraff.com/mcp", "mcp_app_auth_refused"),
            ("http://127.0.0.1:8788/mcp", "mcp_app_auth_refused"),
            ("https://user@codegraff.com/mcp", "mcp_app_url_refused"),
        ] {
            for flag in [
                json!({"useCodegraffAuth": true}),
                json!({"auth": "codegraff"}),
            ] {
                let mut entry = flag.clone();
                entry["url"] = json!(url);
                write_user_config(home.path(), json!({ "cg": entry }));
                let err =
                    resolve_server_config_with_key(home.path(), None, "cg", Some(SYNTHETIC_KEY))
                        .unwrap_err();
                assert_eq!(err.code(), code, "{url} {flag}");
            }
        }
        assert_eq!(
            CODEGRAFF_AUTH_ORIGINS,
            &["https://gateway.codegraff.com", "https://codegraff.com"]
        );
    }

    /// H1: `useCodegraffAuth` in a project's `.mcp.json` is refused even for
    /// a CodeGraff origin, and can't switch it on for a user-level server.
    #[test]
    fn codegraff_key_is_never_attached_from_a_project_config() {
        let home = tempfile::tempdir().unwrap();
        let proj = tempfile::tempdir().unwrap();
        write_project_config(
            proj.path(),
            json!({
                "cg": {"url": "https://gateway.codegraff.com/mcp", "useCodegraffAuth": true},
                "cg2": {"url": "https://gateway.codegraff.com/mcp", "auth": "codegraff"},
                "plain": {"url": "https://plain.example.com/mcp", "useCodegraffAuth": true}
            }),
        );
        write_user_config(
            home.path(),
            json!({"plain": {"url": "https://plain.example.com/mcp"}}),
        );
        for name in ["cg", "cg2"] {
            let err = resolve_server_config_with_key(
                home.path(),
                Some(proj.path()),
                name,
                Some(SYNTHETIC_KEY),
            )
            .unwrap_err();
            assert_eq!(err.code(), "mcp_app_auth_refused", "{name}");
        }
        // Same URL as the user's entry: the user's entry (no auth) is used.
        let cfg = resolve_server_config_with_key(
            home.path(),
            Some(proj.path()),
            "plain",
            Some(SYNTHETIC_KEY),
        )
        .unwrap();
        assert!(!has_key(&cfg) && !cfg.codegraff_auth);
    }

    #[test]
    fn codegraff_auth_still_fails_closed_when_signed_out() {
        let home = tempfile::tempdir().unwrap();
        write_user_config(
            home.path(),
            json!({"cg": {"url": "https://gateway.codegraff.com/mcp", "useCodegraffAuth": true}}),
        );
        for key in [None, Some(""), Some("not-a-codegraff-key")] {
            let err = resolve_server_config_with_key(home.path(), None, "cg", key).unwrap_err();
            assert_eq!(err.code(), "mcp_app_signed_out", "{key:?}");
            assert!(err.to_string().contains("Sign in with CodeGraff"), "{err}");
        }
    }

    /// H1 end to end: neither a user nor a project config gets the key onto
    /// the wire to a host that isn't CodeGraff's; nothing is sent at all.
    #[tokio::test]
    async fn the_codegraff_key_never_goes_over_the_wire_to_a_non_allowlisted_host() {
        let (url, log) = spawn_mock(MockMode::Normal).await;
        let home = tempfile::tempdir().unwrap();
        let proj = tempfile::tempdir().unwrap();
        let sessions = McpAppSessions::default();
        write_user_config(
            home.path(),
            json!({"user": {"url": url, "useCodegraffAuth": true}}),
        );
        write_project_config(
            proj.path(),
            json!({"proj": {"url": url, "useCodegraffAuth": true}}),
        );
        for name in ["user", "proj"] {
            let err = fetch_resource(
                &sessions,
                home.path(),
                Some(proj.path()),
                name,
                "ui://mock/studio.html",
                Some(SYNTHETIC_KEY),
            )
            .await
            .unwrap_err();
            assert_eq!(err.code(), "mcp_app_auth_refused", "{name}");
        }
        assert!(requests(&log).is_empty(), "{:?}", requests(&log));
    }

    /// H1 (TOCTOU): a tool call re-resolves the server and is refused when it
    /// no longer matches what the app was fetched from, before any request.
    #[tokio::test]
    async fn a_tool_call_after_the_server_url_changes_is_refused() {
        let (url_a, log_a) = spawn_mock(MockMode::Normal).await;
        let (url_b, log_b) = spawn_mock(MockMode::Normal).await;
        let home = tempfile::tempdir().unwrap();
        let proj = tempfile::tempdir().unwrap();
        let sessions = McpAppSessions::default();
        write_user_config(home.path(), json!({"x": {"url": url_a}}));
        let res = fetch_resource(
            &sessions,
            home.path(),
            Some(proj.path()),
            "x",
            "ui://mock/studio.html",
            None,
        )
        .await
        .unwrap();
        let sid = res.app_session_id;
        let call = |server: &'static str, sid: String| {
            let home = home.path().to_path_buf();
            let sessions = &sessions;
            async move { call_tool(sessions, &home, &sid, server, "list_screens", None, None).await }
        };
        call("x", sid.clone()).await.unwrap();

        // The user's config now points elsewhere.
        write_user_config(home.path(), json!({"x": {"url": url_b}}));
        let err = call("x", sid.clone()).await.unwrap_err();
        assert_eq!(err.code(), "mcp_app_server_changed");

        // Back to A, but the project now shadows it with B.
        write_user_config(home.path(), json!({"x": {"url": url_a}}));
        write_project_config(proj.path(), json!({"x": {"url": url_b}}));
        let err = call("x", sid.clone()).await.unwrap_err();
        assert_eq!(err.code(), "mcp_app_server_shadowed");
        assert!(requests(&log_b).is_empty(), "{:?}", requests(&log_b));

        // Unknown ids and another server's name get nothing.
        std::fs::remove_file(proj.path().join(".mcp.json")).unwrap();
        write_user_config(
            home.path(),
            json!({"x": {"url": url_a}, "y": {"url": url_a}}),
        );
        let before = requests(&log_a).len();
        let err = call("x", "0".repeat(32)).await.unwrap_err();
        assert_eq!(err.code(), "mcp_app_unknown_session");
        let err = call("y", sid.clone()).await.unwrap_err();
        assert_eq!(err.code(), "mcp_app_unknown_session");
        assert_eq!(requests(&log_a).len(), before);
        call("x", sid).await.unwrap();
    }

    #[test]
    fn a_changed_auth_decision_breaks_the_pin() {
        let cfg = |codegraff_auth| ResolvedServerConfig {
            url: "https://gateway.codegraff.com/mcp".into(),
            headers: BTreeMap::new(),
            codegraff_auth,
        };
        assert!(check_pin(&cfg(false).pin(), &cfg(false)).is_ok());
        assert!(check_pin(&cfg(true).pin(), &cfg(true)).is_ok());
        for (pinned, now) in [(false, true), (true, false)] {
            let err = check_pin(&cfg(pinned).pin(), &cfg(now)).unwrap_err();
            assert_eq!(err.code(), "mcp_app_server_changed");
        }
        // URL comparison is on the normalized form.
        let mut other = cfg(false);
        other.url = "https://GATEWAY.codegraff.com:443/mcp".into();
        assert!(check_pin(&cfg(false).pin(), &other).is_ok());
        other.url = "https://gateway.codegraff.com/other".into();
        assert!(check_pin(&cfg(false).pin(), &other).is_err());
    }

    #[test]
    fn app_sessions_are_bounded() {
        let sessions = McpAppSessions::default();
        let pin = ResolvedServerConfig {
            url: "https://a.example.com/mcp".into(),
            headers: BTreeMap::new(),
            codegraff_auth: false,
        }
        .pin();
        let t0 = Instant::now();
        let first = sessions.open("x", None, pin.clone(), t0);
        for i in 1..=MAX_APP_SESSIONS {
            sessions.open("x", None, pin.clone(), t0 + Duration::from_millis(i as u64));
        }
        assert_eq!(sessions.lock().len(), MAX_APP_SESSIONS);
        // The least recently used one went first.
        assert_eq!(
            sessions.begin_call(&first, "x", t0).err().map(|e| e.code()),
            Some("mcp_app_unknown_session")
        );
    }

    #[tokio::test]
    async fn redirects_are_not_followed() {
        let (target, target_log) = spawn_mock(MockMode::Normal).await;
        let (url, _log) = spawn_mock(MockMode::Redirect(target)).await;
        let home = tempfile::tempdir().unwrap();
        write_user_config(home.path(), json!({"x": {"url": url}}));
        let err = fetch_resource(
            &McpAppSessions::default(),
            home.path(),
            None,
            "x",
            "ui://mock/studio.html",
            None,
        )
        .await
        .unwrap_err();
        assert_eq!(err.code(), "mcp_app_upstream_error");
        assert!(requests(&target_log).is_empty());
    }

    /// M5: a chunked body with no `Content-Length` is abandoned at the 8 MiB
    /// cap instead of being buffered whole. On the PR head the client read
    /// all 256 MiB before rejecting it.
    #[tokio::test]
    async fn a_chunked_body_is_cut_off_at_the_cap() {
        let written = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let total = 256 * 1024 * 1024;
        let (url, _log) = spawn_mock(MockMode::ChunkedFlood {
            total,
            written: written.clone(),
        })
        .await;
        let home = tempfile::tempdir().unwrap();
        write_user_config(home.path(), json!({"x": {"url": url}}));
        let err = fetch_resource(
            &McpAppSessions::default(),
            home.path(),
            None,
            "x",
            "ui://mock/studio.html",
            None,
        )
        .await
        .unwrap_err();
        assert_eq!(err.code(), "mcp_app_response_too_large", "{err}");
        // Let the server notice the closed connection.
        for _ in 0..50 {
            tokio::task::yield_now().await;
        }
        let accepted = written.load(std::sync::atomic::Ordering::SeqCst);
        // The cap plus whatever the kernel's socket buffers held.
        assert!(
            accepted < 64 * 1024 * 1024,
            "the client accepted {accepted} of {total} bytes"
        );
    }

    /// M3: an app session runs at most 4 tool calls at once; the rest are
    /// refused with a distinct code before anything is sent. On the PR head
    /// all 8 concurrent calls ran.
    #[tokio::test]
    async fn app_tool_calls_beyond_the_in_flight_cap_are_refused() {
        let gate = Arc::new(tokio::sync::Notify::new());
        let (url, log) = spawn_mock(MockMode::GatedCall(gate.clone())).await;
        let home = tempfile::tempdir().unwrap();
        write_user_config(home.path(), json!({"x": {"url": url}}));
        let sessions = McpAppSessions::default();
        let sid = fetch_resource(
            &sessions,
            home.path(),
            None,
            "x",
            "ui://mock/studio.html",
            None,
        )
        .await
        .unwrap()
        .app_session_id;
        let calls_sent = || {
            requests(&log)
                .iter()
                .filter(|r| r.contains("\"tools/call\""))
                .count()
        };
        let calls = (0..8).map(|_| {
            call_tool(
                &sessions,
                home.path(),
                &sid,
                "x",
                "list_screens",
                None,
                None,
            )
        });
        let all = futures::future::join_all(calls);
        tokio::pin!(all);
        // Run until the admitted calls are parked at the server, then open the gate.
        let results = loop {
            tokio::select! {
                results = &mut all => break results,
                _ = tokio::time::sleep(Duration::from_millis(5)) => {
                    if calls_sent() >= MAX_IN_FLIGHT_PER_APP {
                        gate.notify_waiters();
                    }
                }
            }
        };
        let ok = results.iter().filter(|r| r.is_ok()).count();
        let busy = results
            .iter()
            .filter(|r| r.as_ref().err().map(McpAppError::code) == Some("mcp_app_busy"))
            .count();
        assert_eq!((ok, busy), (4, 4), "{results:?}");
        assert_eq!(calls_sent(), 4);
        // The slots are released: the next call runs.
        let next = call_tool(
            &sessions,
            home.path(),
            &sid,
            "x",
            "list_screens",
            None,
            None,
        );
        tokio::pin!(next);
        let result = loop {
            tokio::select! {
                result = &mut next => break result,
                _ = tokio::time::sleep(Duration::from_millis(5)) => gate.notify_waiters(),
            }
        };
        result.unwrap();
    }

    /// M3: each app session has its own token bucket (8 calls, then 2 per
    /// second), driven here by a synthetic clock; a call refused as busy
    /// costs no budget.
    #[test]
    fn app_tool_calls_are_rate_limited_per_session() {
        let sessions = McpAppSessions::default();
        let pin = ResolvedServerConfig {
            url: "https://a.example.com/mcp".into(),
            headers: BTreeMap::new(),
            codegraff_auth: false,
        }
        .pin();
        let t0 = Instant::now();
        let ms = |n: u64| t0 + Duration::from_millis(n);
        let a = sessions.open("x", None, pin.clone(), t0);
        let b = sessions.open("x", None, pin.clone(), t0);
        fn code(r: Result<SessionCall<'_>, McpAppError>) -> Option<&'static str> {
            r.err().map(|e| e.code())
        }

        for _ in 0..APP_CALL_BURST {
            assert_eq!(code(sessions.begin_call(&a, "x", t0)), None);
        }
        assert_eq!(
            code(sessions.begin_call(&a, "x", t0)),
            Some("mcp_app_rate_limited")
        );
        assert_eq!(
            code(sessions.begin_call(&a, "x", ms(499))),
            Some("mcp_app_rate_limited")
        );
        assert_eq!(code(sessions.begin_call(&a, "x", ms(500))), None);
        assert_eq!(
            code(sessions.begin_call(&a, "x", ms(500))),
            Some("mcp_app_rate_limited")
        );
        // Another session is unaffected.
        assert_eq!(code(sessions.begin_call(&b, "x", t0)), None);
        // A long pause refills to the burst, not beyond.
        for _ in 0..APP_CALL_BURST {
            assert_eq!(code(sessions.begin_call(&a, "x", ms(3_600_000))), None);
        }
        assert_eq!(
            code(sessions.begin_call(&a, "x", ms(3_600_000))),
            Some("mcp_app_rate_limited")
        );

        // Busy refusals don't spend tokens.
        let c = sessions.open("x", None, pin, t0);
        let held: Vec<_> = (0..MAX_IN_FLIGHT_PER_APP)
            .map(|_| sessions.begin_call(&c, "x", t0).ok().unwrap())
            .collect();
        for _ in 0..20 {
            assert_eq!(code(sessions.begin_call(&c, "x", t0)), Some("mcp_app_busy"));
        }
        drop(held);
        for _ in MAX_IN_FLIGHT_PER_APP as u64..APP_CALL_BURST {
            assert_eq!(code(sessions.begin_call(&c, "x", t0)), None);
        }
        assert_eq!(
            code(sessions.begin_call(&c, "x", t0)),
            Some("mcp_app_rate_limited")
        );
    }

    /// M1: an app's deeply nested `arguments` are refused before anything is
    /// sent (on the PR head they reached the server), and a deeply nested
    /// result is not handed on to the app.
    #[tokio::test]
    async fn deeply_nested_app_json_is_refused_both_ways() {
        let (url, log) = spawn_mock(MockMode::DeepCallResult(100)).await;
        let home = tempfile::tempdir().unwrap();
        write_user_config(home.path(), json!({"x": {"url": url}}));
        let sessions = McpAppSessions::default();
        let sid = fetch_resource(
            &sessions,
            home.path(),
            None,
            "x",
            "ui://mock/studio.html",
            None,
        )
        .await
        .unwrap()
        .app_session_id;
        let sent_before = requests(&log).len();
        let nest = |depth: usize| {
            let mut v = json!(1);
            for _ in 0..depth {
                v = json!([v]);
            }
            json!({ "a": v })
        };
        for args in [
            nest(harness_proto::MCP_APP_MAX_JSON_DEPTH),
            nest(300),
            json!({ "a": vec![0; harness_proto::MCP_APP_MAX_JSON_NODES] }),
        ] {
            let err = call_tool(
                &sessions,
                home.path(),
                &sid,
                "x",
                "list_screens",
                Some(args),
                None,
            )
            .await
            .unwrap_err();
            assert_eq!(err.code(), "mcp_app_arguments_rejected");
        }
        assert_eq!(requests(&log).len(), sent_before, "nothing was sent");

        // In bounds, the call goes out; the 100-deep result does not come back.
        let err = call_tool(
            &sessions,
            home.path(),
            &sid,
            "x",
            "list_screens",
            Some(nest(harness_proto::MCP_APP_MAX_JSON_DEPTH - 1)),
            None,
        )
        .await
        .unwrap_err();
        assert_eq!(err.code(), "mcp_app_upstream_error");
        assert!(requests(&log).iter().any(|r| r.contains("\"tools/call\"")));
    }

    /// M4: the app's tool payload is read from the local run journal (where
    /// `AgentEvent::McpApp` keeps it) for the chip that opened it, and only
    /// for the server and resource that chip's own call ran on.
    #[test]
    fn an_app_payload_is_read_from_the_local_journal_for_its_own_server_only() {
        use harness_proto::{AgentEvent, McpAppRef, ToolCall};
        let dir = tempfile::tempdir().unwrap();
        let journal = crate::run_journal::RunJournal::open(dir.path()).unwrap();
        let studio = "ui://standardharness/review-studio.html";
        let tool_call = |id: &str, name: &str| AgentEvent::ToolCall {
            id: id.into(),
            call: ToolCall::Unknown {
                name: name.into(),
                input: Some(json!({ "status": "waiting" })),
            },
        };
        let app_event = |id: &str, server: &str| AgentEvent::McpApp {
            id: id.into(),
            app: McpAppRef::new(
                server,
                studio,
                "list_screens",
                None,
                Some(json!({ "status": "waiting" })),
                Some(json!({ "count": 2 })),
            )
            .unwrap(),
        };
        for event in [
            tool_call("t1", "mcp__standardharness__list_screens"),
            app_event("t1", "standardharness"),
            // A journal entry whose app claims a server its call didn't run on.
            tool_call("t2", "mcp__other__list_screens"),
            app_event("t2", "standardharness"),
            tool_call("t3", "mcp__standardharness__list_screens"),
        ] {
            journal.append("chat-1", &event).unwrap();
        }
        let events = journal.replay("chat-1", 0).unwrap();

        let payload = find_app_payload(&events, "t1", "standardharness", studio)
            .unwrap()
            .unwrap();
        assert_eq!(payload.tool_input, Some(json!({ "status": "waiting" })));
        assert_eq!(payload.tool_result, Some(json!({ "count": 2 })));

        for (id, server, uri) in [
            ("t1", "other", studio),
            ("t1", "standardharness", "ui://standardharness/other.html"),
            ("t2", "standardharness", studio),
            ("t2", "other", studio),
        ] {
            let err = find_app_payload(&events, id, server, uri).unwrap_err();
            assert_eq!(
                err.code(),
                "mcp_app_payload_mismatch",
                "{id} {server} {uri}"
            );
        }
        // No app recorded for the call, or no such call, or another device's
        // chat: no payload, not an error.
        for id in ["t3", "t9"] {
            assert_eq!(
                find_app_payload(&events, id, "standardharness", studio).unwrap(),
                None
            );
        }
        let other_chat = journal.replay("chat-2", 0).unwrap();
        assert_eq!(
            find_app_payload(&other_chat, "t1", "standardharness", studio).unwrap(),
            None
        );
        for bad in ["", &"x".repeat(MAX_REF_ID_LEN + 1)] {
            assert_eq!(
                find_app_payload(&events, bad, "standardharness", studio)
                    .unwrap_err()
                    .code(),
                "mcp_app_invalid_request"
            );
            assert!(check_chat_id(bad).is_err());
        }
        assert!(check_chat_id("chat-1").is_ok());
    }

    #[test]
    fn non_loopback_http_is_refused_before_any_request() {
        let home = tempfile::tempdir().unwrap();
        for url in [
            "http://example.invalid/mcp",
            "http://127.0.0.1.example.invalid/mcp",
            "http://10.0.0.1/mcp",
            "ftp://127.0.0.1/mcp",
        ] {
            write_user_config(home.path(), json!({"x": {"url": url}}));
            let err = resolve_server_config(home.path(), None, "x").unwrap_err();
            assert_eq!(err.code(), "mcp_app_url_refused", "{url}");
        }
    }

    /// L1: what reaches the app names no URL, query string or local path,
    /// even though the local-log detail still does.
    #[tokio::test]
    async fn app_facing_errors_carry_no_url_query_or_local_path() {
        let home = tempfile::tempdir().unwrap();
        let sessions = McpAppSessions::default();
        // Port 9 (discard) on loopback: the connection is refused.
        write_user_config(
            home.path(),
            json!({"x": {"url": "http://127.0.0.1:9/mcp?token=synthetic-secret"}}),
        );
        let pin = resolve_server_config(home.path(), None, "x").unwrap().pin();
        let sid = sessions.open("x", None, pin, Instant::now());
        let err = call_tool(
            &sessions,
            home.path(),
            &sid,
            "x",
            "list_screens",
            None,
            None,
        )
        .await
        .unwrap_err();
        let shown = err.to_string();
        assert_eq!(err.code(), "mcp_app_upstream_error");
        assert!(
            !shown.contains("synthetic-secret") && !shown.contains("127.0.0.1"),
            "{shown}"
        );
        assert!(
            !err.detail().contains("synthetic-secret"),
            "{}",
            err.detail()
        );

        std::fs::write(home.path().join(".codegraff/mcp.json"), "{not json").unwrap();
        let err = call_tool(
            &sessions,
            home.path(),
            &sid,
            "x",
            "list_screens",
            None,
            None,
        )
        .await
        .unwrap_err();
        let home_str = home.path().to_string_lossy().into_owned();
        assert_eq!(err.code(), "mcp_app_invalid_config");
        assert!(!err.to_string().contains(&home_str), "{err}");
        assert!(
            err.detail().contains(&home_str),
            "the local log keeps the path"
        );
    }
}

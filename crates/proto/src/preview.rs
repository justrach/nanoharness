//! Device-local discovery metadata and the browser's live preview list.
use serde::{Deserialize, Serialize};

pub const PREVIEW_PROXY_PORT: u16 = 7331;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PreviewService {
    /// Persisted identities; neither includes a listening port or process ID.
    pub id: String,
    pub project_id: String,
    pub project_name: String,
    pub project_cwd: String,
    pub device_id: String,
    pub device_name: String,
    pub hostname: String,
    pub name: String,
    pub port: u16,
    pub pid: u32,
    pub cwd: String,
    /// Process creation time, milliseconds since the Unix epoch.
    pub started_at: u64,
    pub harness_owned: bool,
}

impl PreviewService {
    pub fn url(&self, proxy_port: u16) -> String {
        format!("http://{}:{proxy_port}", self.hostname)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PreviewOpenRequest {
    pub seq: u64,
    pub url: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
}

const MAX_PREVIEW_URL_BYTES: usize = 2048;
const MAX_PREVIEW_TITLE_CHARS: usize = 120;

fn is_loopback_host(host: &str) -> bool {
    if host.eq_ignore_ascii_case("localhost") || host == "127.0.0.1" || host == "[::1]" {
        return true;
    }
    let suffix = ".localhost";
    if host.len() > suffix.len() && host[host.len() - suffix.len()..].eq_ignore_ascii_case(suffix) {
        let sub = &host[..host.len() - suffix.len()];
        return sub.split('.').all(|label| {
            !label.is_empty()
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        });
    }
    false
}

fn is_bidi_control(c: char) -> bool {
    matches!(
        c,
        '\u{061c}'
            | '\u{200e}'
            | '\u{200f}'
            | '\u{202a}'..='\u{202e}'
            | '\u{2066}'..='\u{2069}'
    )
}

/// Validate and normalize a loopback HTTP(S) URL for `open_preview`.
pub fn validate_preview_url(raw: &str) -> Result<String, String> {
    // Trim only space/tab/CR/LF so form feed (`\x0c`) and other control
    // characters are rejected consistently with the desktop client.
    let trimmed = raw.trim_matches([' ', '\t', '\r', '\n']);
    if trimmed.is_empty() {
        return Err("preview URL cannot be empty".into());
    }
    if trimmed.len() > MAX_PREVIEW_URL_BYTES {
        return Err("preview URL must be at most 2048 bytes".into());
    }
    let bytes = trimmed.as_bytes();
    for (i, &b) in bytes.iter().enumerate() {
        if b <= 0x20 || b == 0x7f || b == b'\\' {
            return Err("preview URL contains invalid characters".into());
        }
        if b == b'%'
            && (i + 2 >= bytes.len()
                || !bytes[i + 1].is_ascii_hexdigit()
                || !bytes[i + 2].is_ascii_hexdigit())
        {
            return Err("preview URL contains a malformed percent escape".into());
        }
    }
    if trimmed
        .chars()
        .any(|c| c.is_control() || is_bidi_control(c))
    {
        return Err("preview URL contains invalid control characters".into());
    }
    let scheme_end = trimmed
        .find("://")
        .ok_or_else(|| "preview URL must use an explicit http:// or https:// scheme".to_string())?;
    let raw_scheme = &trimmed[..scheme_end];
    let scheme = if raw_scheme.eq_ignore_ascii_case("http") {
        "http"
    } else if raw_scheme.eq_ignore_ascii_case("https") {
        "https"
    } else {
        return Err("preview URL must use http:// or https://".into());
    };
    let rest = &trimmed[scheme_end + 3..];
    let auth_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..auth_end];
    let tail = &rest[auth_end..];
    if authority.is_empty() {
        return Err("preview URL must include a host".into());
    }
    if authority.contains('@') {
        return Err("preview URL must not include credentials".into());
    }
    if authority.contains('%') {
        return Err("preview URL must not contain percent escapes in the host or port".into());
    }
    let (host, port) = if authority.starts_with('[') {
        let close = authority
            .find(']')
            .ok_or_else(|| "preview URL has an unclosed IPv6 host".to_string())?;
        let host = &authority[..=close];
        let after = &authority[close + 1..];
        let port = if after.is_empty() {
            None
        } else if let Some(p) = after.strip_prefix(':') {
            Some(p)
        } else {
            return Err("preview URL has an invalid authority".into());
        };
        (host, port)
    } else if let Some(colon) = authority.find(':') {
        (&authority[..colon], Some(&authority[colon + 1..]))
    } else {
        (authority, None)
    };
    if !is_loopback_host(host) {
        return Err("preview URL host must be localhost, 127.0.0.1, [::1], or *.localhost".into());
    }
    if let Some(p) = port {
        if p.is_empty() || !p.bytes().all(|b| b.is_ascii_digit()) {
            return Err("preview URL has an invalid port".into());
        }
        let parsed: u16 = p
            .parse()
            .map_err(|_| "preview URL port must be in 1..=65535".to_string())?;
        if parsed == 0 {
            return Err("preview URL port must be in 1..=65535".into());
        }
    }
    let slash = if tail.is_empty() || !tail.starts_with('/') {
        "/"
    } else {
        ""
    };
    Ok(format!(
        "{scheme}://{}{slash}{tail}",
        authority.to_ascii_lowercase()
    ))
}

/// Trim and validate an optional preview tab title.
pub fn clean_preview_title(raw: Option<&str>) -> Result<Option<String>, String> {
    let Some(raw) = raw else {
        return Ok(None);
    };
    // Preserve U+0085 (NEL, a C1 control) so edge NEL is rejected instead of stripped.
    let trimmed = raw.trim_matches(|c: char| c.is_whitespace() && c != '\u{0085}');
    if trimmed.is_empty() {
        return Ok(None);
    }
    if trimmed.chars().count() > MAX_PREVIEW_TITLE_CHARS {
        return Err("preview title must be at most 120 characters".into());
    }
    if trimmed.chars().any(char::is_control) {
        return Err("preview title must not contain control characters".into());
    }
    Ok(Some(trimmed.to_string()))
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PreviewSnapshot {
    pub services: Vec<PreviewService>,
    pub proxy_port: u16,
    pub error: Option<String>,
    #[serde(default)]
    pub project_name: Option<String>,
    #[serde(default)]
    pub remote: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub open_request: Option<PreviewOpenRequest>,
}

impl Default for PreviewSnapshot {
    fn default() -> Self {
        Self {
            services: Vec::new(),
            proxy_port: PREVIEW_PROXY_PORT,
            error: None,
            project_name: None,
            remote: false,
            open_request: None,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WatchPreviewsParams {
    pub chat_id: String,
}

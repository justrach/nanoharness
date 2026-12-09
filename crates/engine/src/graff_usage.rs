//! Cached + forced live usage probes for graff's own provider sign-ins
//! (`chatgpt-new`, `anthropic`, `xai`, and read-only `claude-agent`).

use std::future::Future;
use std::pin::Pin;
use std::time::Instant;

use chrono::{Duration as ChronoDuration, Utc};
use harness_proto::{AgentUsageWindow, GraffLoginProvider};

use crate::agent_accounts::{
    AgentAccounts, CLAUDE_PROFILE_URL, CLAUDE_USAGE_URL, CODEX_USAGE_URL, USAGE_TTL, UsageSnapshot,
    claude_endpoint, claude_plan, claude_usage_windows, codex_plan, codex_window_label, jwt_claims,
    lock, parse_when, read_json, str_field,
};
use crate::graff_logins;

const OPENAI_CODEX_USAGE_URL: &str = "https://api.openai.com/api/codex/usage";
const XAI_BILLING_URL: &str = "https://cli-chat-proxy.grok.com/v1/billing?format=credits";

#[cfg(test)]
thread_local! {
    static ENDPOINT_OVERRIDE: std::cell::RefCell<Option<String>> =
        const { std::cell::RefCell::new(None) };
}

fn endpoint(url: &'static str) -> String {
    #[cfg(test)]
    if let Some(base) = ENDPOINT_OVERRIDE.with(|b| b.borrow().clone()) {
        let path = url.splitn(4, '/').nth(3).unwrap_or_default();
        return format!("{base}/{path}");
    }
    url.to_string()
}

pub(crate) async fn list_with_usage(
    accounts: &AgentAccounts,
    force_usage: bool,
) -> Vec<GraffLoginProvider> {
    let home = accounts.config().graff_home.clone();
    let claude_cfg = accounts.config().claude_config_file.clone();
    let mut rows = graff_logins::list_with_claude_config(&home, Some(&claude_cfg));

    type ProbeFut<'a> = Pin<Box<dyn Future<Output = (usize, String, Probe)> + Send + 'a>>;
    let mut probes: Vec<ProbeFut<'_>> = Vec::new();

    for (idx, row) in rows.iter_mut().enumerate() {
        if !row.signed_in {
            continue;
        }
        if row.id == "claude-agent" {
            if let Some(snap) = accounts.cached_claude_usage(row.account.as_deref()) {
                apply_snapshot(row, snap);
            }
            continue;
        }
        if !matches!(row.id.as_str(), "chatgpt-new" | "anthropic" | "xai") {
            continue;
        }
        let cache_key = format!(
            "graff:{}:{}",
            row.id,
            row.account.as_deref().unwrap_or("default")
        );
        if let Some((cached, at)) = lock(accounts.usage_cache()).get(&cache_key)
            && at.elapsed() < USAGE_TTL
        {
            if let Some(snap) = cached.clone() {
                apply_snapshot(row, snap);
            }
            continue;
        }
        if !force_usage {
            continue;
        }
        let id = row.id.clone();
        let need_profile = row.account.is_none() || row.plan_label.is_none();
        probes.push(Box::pin(async move {
            // The credential as it was when probed: a sign-in that lands
            // meanwhile is not judged by this probe.
            let stamp = credential_stamp(&accounts.config().graff_home, &id);
            let mut probe = match id.as_str() {
                "chatgpt-new" => probe_chatgpt_new(accounts).await,
                "anthropic" => probe_anthropic(accounts, need_profile).await,
                "xai" => probe_xai(accounts).await,
                _ => Probe::default(),
            };
            probe.stamp = stamp;
            (idx, cache_key, probe)
        }));
    }

    if !probes.is_empty() {
        let results = futures::future::join_all(probes).await;
        for (idx, key, probe) in results {
            lock(accounts.usage_cache()).insert(key, (probe.snap.clone(), Instant::now()));
            lock(accounts.sign_in_checks()).record(
                &rows[idx].id,
                probe.stamp,
                sign_in_check(&probe.outcomes),
            );
            if let Some(s) = probe.snap {
                apply_snapshot(&mut rows[idx], s);
            }
        }
    }

    apply_checks(accounts, &mut rows);
    rows
}

/// One provider's probes: what they found, and what each heard back.
#[derive(Default)]
struct Probe {
    snap: Option<UsageSnapshot>,
    outcomes: Vec<ProbeOutcome>,
    stamp: Option<std::time::SystemTime>,
}

fn apply_snapshot(row: &mut GraffLoginProvider, snap: UsageSnapshot) {
    if !snap.windows.is_empty() {
        row.usage_windows = snap.windows;
    }
    if let Some(plan) = snap.plan_label {
        row.plan_label = Some(plan);
    }
    if snap.prepaid_cents.is_some() {
        row.prepaid_cents = snap.prepaid_cents;
    }
    if snap.reset_credits.is_some() {
        row.reset_credits = snap.reset_credits;
    }
    if row.account.is_none() {
        row.account = snap.account;
    }
    if row.display_name.is_none() {
        row.display_name = snap.display_name;
    }
    if row.organization.is_none() {
        row.organization = snap.organization;
    }
}

async fn probe_chatgpt_new(accounts: &AgentAccounts) -> Probe {
    let Some(path) = graff_logins::credential_path(&accounts.config().graff_home, "chatgpt-new")
    else {
        return Probe::default();
    };
    let Some(json) = read_json(&path) else {
        return Probe::default();
    };
    let Some(access_token) = str_field(&json, "access_token") else {
        return Probe::default();
    };
    let acct_id = chatgpt_account_id(&json, &access_token);

    let mut outcomes = Vec::new();
    let (outcome, mut body) = fetch_codex_json(
        accounts.http(),
        &endpoint(OPENAI_CODEX_USAGE_URL),
        &access_token,
        acct_id.as_deref(),
    )
    .await;
    outcomes.push(outcome);
    if body.is_none() {
        let (outcome, second) = fetch_codex_json(
            accounts.http(),
            &endpoint(CODEX_USAGE_URL),
            &access_token,
            acct_id.as_deref(),
        )
        .await;
        outcomes.push(outcome);
        body = second;
    }
    Probe {
        snap: body.as_ref().and_then(parse_codex_usage_body),
        outcomes,
        stamp: None,
    }
}

fn chatgpt_account_id(json: &serde_json::Value, access_token: &str) -> Option<String> {
    for raw in [str_field(json, "id_token"), Some(access_token.to_string())]
        .into_iter()
        .flatten()
    {
        if let Some(claims) = jwt_claims(&raw)
            && let Some(id) = claims
                .get("https://api.openai.com/auth")
                .and_then(|oa| str_field(oa, "chatgpt_account_id"))
        {
            return Some(id);
        }
    }
    str_field(json, "account_id")
}

async fn fetch_codex_json(
    http: &reqwest::Client,
    url: &str,
    access_token: &str,
    acct_id: Option<&str>,
) -> (ProbeOutcome, Option<serde_json::Value>) {
    let mut req = http.get(url).bearer_auth(access_token);
    if let Some(id) = acct_id {
        req = req.header("chatgpt-account-id", id);
    }
    get_json(req).await
}

pub(crate) fn parse_codex_usage_body(body: &serde_json::Value) -> Option<UsageSnapshot> {
    let mut windows = Vec::new();
    if let Some(rl) = body.get("rate_limit") {
        for key in ["primary_window", "secondary_window"] {
            if let Some(w) = rl.get(key)
                && let Some(used) = w.get("used_percent").and_then(json_f64)
            {
                let span = w
                    .get("limit_window_seconds")
                    .and_then(json_i64)
                    .unwrap_or(0);
                let resets_at = parse_when(w.get("reset_at")).or_else(|| {
                    w.get("reset_after_seconds")
                        .and_then(json_i64)
                        .map(|s| Utc::now() + ChronoDuration::seconds(s.max(0)))
                });
                windows.push(AgentUsageWindow {
                    label: codex_window_label(span).to_string(),
                    used_fraction: (used.clamp(0.0, 100.0) / 100.0) as f32,
                    resets_at,
                });
            }
        }
    }
    let plan_label = codex_plan(str_field(body, "plan_type").as_deref());
    let reset_credits = body
        .pointer("/rate_limit_reset_credits/available_count")
        .and_then(json_f64)
        .or_else(|| body.pointer("/credits/balance").and_then(json_f64));
    (!windows.is_empty() || plan_label.is_some() || reset_credits.is_some()).then_some(
        UsageSnapshot {
            windows,
            plan_label,
            reset_credits,
            ..Default::default()
        },
    )
}

async fn probe_anthropic(accounts: &AgentAccounts, need_profile: bool) -> Probe {
    let Some(path) =
        graff_logins::existing_credential_path(&accounts.config().graff_home, "anthropic")
    else {
        return Probe::default();
    };
    let Some(json) = read_json(&path) else {
        return Probe::default();
    };
    let Some(access_token) = str_field(&json, "access_token") else {
        return Probe::default();
    };

    let usage_url = if cfg!(test) {
        let override_url = endpoint(CLAUDE_USAGE_URL);
        if override_url == CLAUDE_USAGE_URL {
            claude_endpoint(CLAUDE_USAGE_URL)
        } else {
            override_url
        }
    } else {
        CLAUDE_USAGE_URL.to_string()
    };

    let mut outcomes = Vec::new();
    let (outcome, body) = get_json(
        accounts
            .http()
            .get(&usage_url)
            .bearer_auth(&access_token)
            .header("anthropic-beta", "oauth-2025-04-20"),
    )
    .await;
    outcomes.push(outcome);
    let mut snap = body
        .and_then(|body| claude_usage_windows(&body))
        .unwrap_or_default();

    if need_profile {
        let profile_url = if cfg!(test) {
            endpoint(CLAUDE_PROFILE_URL)
        } else {
            CLAUDE_PROFILE_URL.to_string()
        };
        let (outcome, pbody) = get_json(
            accounts
                .http()
                .get(&profile_url)
                .bearer_auth(&access_token)
                .header("anthropic-beta", "oauth-2025-04-20"),
        )
        .await;
        outcomes.push(outcome);
        if let Some(pbody) = pbody {
            merge_anthropic_profile(&mut snap, &pbody);
        }
    }

    let found = !snap.windows.is_empty()
        || snap.account.is_some()
        || snap.display_name.is_some()
        || snap.organization.is_some()
        || snap.plan_label.is_some();
    Probe {
        snap: found.then_some(snap),
        outcomes,
        stamp: None,
    }
}

fn merge_anthropic_profile(snap: &mut UsageSnapshot, body: &serde_json::Value) {
    let acct = body.get("account");
    let org = body.get("organization");
    snap.account = acct
        .and_then(|a| str_field(a, "email").or_else(|| str_field(a, "email_address")))
        .or_else(|| str_field(body, "email"));
    snap.display_name = acct.and_then(|a| {
        str_field(a, "display_name")
            .or_else(|| str_field(a, "full_name"))
            .or_else(|| str_field(a, "name"))
    });
    snap.organization = org.and_then(|o| str_field(o, "name"));

    let org_type = org.and_then(|o| str_field(o, "organization_type"));
    let rate_tier = org.and_then(|o| str_field(o, "rate_limit_tier"));
    let has_max = acct
        .and_then(|a| a.get("has_claude_max"))
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false);
    let has_pro = acct
        .and_then(|a| a.get("has_claude_pro"))
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false);

    snap.plan_label = claude_plan(org_type.as_deref(), rate_tier.as_deref())
        .map(|p| format!("Claude {p}"))
        .or_else(|| has_max.then(|| "Claude Max".to_string()))
        .or_else(|| has_pro.then(|| "Claude Pro".to_string()));
}

async fn probe_xai(accounts: &AgentAccounts) -> Probe {
    let Some(path) = graff_logins::existing_credential_path(&accounts.config().graff_home, "xai")
    else {
        return Probe::default();
    };
    let Some(json) = read_json(&path) else {
        return Probe::default();
    };
    let Some(access_token) = str_field(&json, "access_token") else {
        return Probe::default();
    };
    let (outcome, body) = get_json(
        accounts
            .http()
            .get(endpoint(XAI_BILLING_URL))
            .bearer_auth(&access_token)
            .header("X-XAI-Token-Auth", "xai-grok-cli"),
    )
    .await;
    Probe {
        snap: body.as_ref().and_then(parse_grok_billing),
        outcomes: vec![outcome],
        stamp: None,
    }
}

pub(crate) fn format_grok_tier(raw: &str) -> Option<String> {
    if raw.is_empty() {
        return None;
    }
    for (pattern, label) in [
        ("SUBSCRIPTION_TIER_SUPER_GROK", "SuperGrok"),
        ("SuperGrok", "SuperGrok"),
        ("SUBSCRIPTION_TIER_SUPER_GROK_HEAVY", "SuperGrok Heavy"),
        ("SuperGrokHeavy", "SuperGrok Heavy"),
        ("SUBSCRIPTION_TIER_GROK_PRO", "Grok Pro"),
        ("GrokPro", "Grok Pro"),
    ] {
        if raw.eq_ignore_ascii_case(pattern) {
            return Some((*label).into());
        }
    }
    let stem = raw.strip_prefix("SUBSCRIPTION_TIER_").unwrap_or(raw);
    let words: Vec<String> = stem
        .split('_')
        .filter(|w| !w.is_empty())
        .map(|w| {
            let mut chars = w.chars();
            match chars.next() {
                Some(first) => {
                    format!("{}{}", first.to_uppercase(), chars.as_str().to_lowercase())
                }
                None => String::new(),
            }
        })
        .collect();
    (!words.is_empty()).then(|| words.join(" "))
}

pub(crate) fn parse_grok_billing(body: &serde_json::Value) -> Option<UsageSnapshot> {
    let plan_label = str_field(body, "subscriptionTier").and_then(|t| format_grok_tier(&t));
    let prepaid_cents = body
        .get("prepaidBalance")
        .and_then(|pb| pb.get("val"))
        .and_then(json_i64);

    let mut windows = Vec::new();
    let mut reset_credits = None;

    if let Some(items) = body.get("productUsage").and_then(|v| v.as_array()) {
        let target = items
            .iter()
            .find(|item| {
                matches!(
                    str_field(item, "product").as_deref(),
                    Some("PRODUCT_GROK_BUILD" | "GrokBuild")
                )
            })
            .or_else(|| (items.len() == 1).then_some(&items[0]));
        if let Some(item) = target
            && let Some(pct) = item.get("creditUsagePercent").and_then(json_f64)
        {
            let cp = item.get("currentPeriod");
            let label = match cp.and_then(|c| str_field(c, "period")).as_deref() {
                Some(p) if p.eq_ignore_ascii_case("daily") => "Daily",
                Some(p) if p.eq_ignore_ascii_case("weekly") => "Week",
                Some(p) if p.eq_ignore_ascii_case("monthly") => "Month",
                _ => "Credits",
            };
            windows.push(AgentUsageWindow {
                label: label.to_string(),
                used_fraction: (pct.clamp(0.0, 100.0) / 100.0) as f32,
                resets_at: cp.and_then(|c| parse_when(c.get("end"))),
            });
        }
    }

    if windows.is_empty()
        && let Some(mpc) = body.get("monthlyPlanCredits")
        && let Some(prod) = mpc
            .get("PRODUCT_GROK_BUILD")
            .or_else(|| mpc.get("GrokBuild"))
        && let Some(total) = prod.get("total").and_then(json_f64)
        && total > 0.0
    {
        let remaining = prod.get("remaining").and_then(json_f64).unwrap_or(total);
        let used = (total - remaining).clamp(0.0, total);
        reset_credits = Some(total);
        windows.push(AgentUsageWindow {
            label: "Credits".to_string(),
            used_fraction: (used / total) as f32,
            resets_at: parse_when(prod.get("nextResetDate")),
        });
    }

    (!windows.is_empty()
        || plan_label.is_some()
        || prepaid_cents.is_some()
        || reset_credits.is_some())
    .then_some(UsageSnapshot {
        windows,
        plan_label,
        prepaid_cents,
        reset_credits,
        ..Default::default()
    })
}

/// What one usage or status probe for a graff sign-in heard back.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum ProbeOutcome {
    /// The provider answered with this HTTP status.
    Status(u16),
    /// No answer before the client's timeout.
    TimedOut,
    /// No answer at all (connection refused, DNS, TLS), with the client's
    /// reason. The reason is for logs; the row never shows it.
    #[allow(dead_code)] // kept for logs and tests; the row never reads it
    Unreachable(String),
}

impl ProbeOutcome {
    fn of_error(err: &reqwest::Error) -> Self {
        if err.is_timeout() {
            ProbeOutcome::TimedOut
        } else {
            ProbeOutcome::Unreachable(err.to_string())
        }
    }
}

/// What a provider's probes, together, say about its sign-in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum SignInCheck {
    /// A probe succeeded: the sign-in works.
    Valid,
    /// The provider refused the credential as unauthorised (401): sign in
    /// again.
    NeedsSignIn,
    /// Nothing conclusive, in a person's words: the row's "Couldn't check:
    /// <reason>".
    CouldntCheck(String),
    /// No probe ran (cached, or the listing wasn't forced): keep what was
    /// known.
    NotChecked,
}

/// Judge a provider's probes by HTTP status alone, never by provider or
/// model names: any success is `Valid`; else any 401 is `NeedsSignIn`; else
/// the first inconclusive outcome is `CouldntCheck` ("no answer in time",
/// "couldn't reach the provider", "the provider answered <status>"); no
/// outcomes is `NotChecked`. A 403, 404, 429 or 5xx is not a refusal of
/// the sign-in.
pub(crate) fn sign_in_check(outcomes: &[ProbeOutcome]) -> SignInCheck {
    const UNAUTHORIZED: u16 = 401;
    if outcomes
        .iter()
        .any(|o| matches!(o, ProbeOutcome::Status(code) if (200..300).contains(code)))
    {
        return SignInCheck::Valid;
    }
    if outcomes.contains(&ProbeOutcome::Status(UNAUTHORIZED)) {
        return SignInCheck::NeedsSignIn;
    }
    match outcomes.first() {
        None => SignInCheck::NotChecked,
        Some(ProbeOutcome::TimedOut) => SignInCheck::CouldntCheck("no answer in time".into()),
        Some(ProbeOutcome::Unreachable(_)) => {
            SignInCheck::CouldntCheck("couldn't reach the provider".into())
        }
        Some(ProbeOutcome::Status(code)) => {
            SignInCheck::CouldntCheck(format!("the provider answered {code}"))
        }
    }
}

/// What the engine remembers about each provider's sign-in between
/// listings, keyed by provider id and the credential's stamp (its modified
/// time, [`credential_stamp`]) when it was checked.
#[derive(Debug, Default)]
pub(crate) struct SignInChecks {
    seen: std::collections::HashMap<String, (Option<std::time::SystemTime>, SignInCheck)>,
}

impl SignInChecks {
    /// Record `check` for `provider`, whose credential carried `stamp` when
    /// it was probed. `NotChecked` changes nothing; `CouldntCheck` keeps an
    /// earlier `NeedsSignIn` of the same credential.
    pub(crate) fn record(
        &mut self,
        provider: &str,
        stamp: Option<std::time::SystemTime>,
        check: SignInCheck,
    ) {
        match check {
            SignInCheck::NotChecked => {}
            SignInCheck::CouldntCheck(_)
                if self.seen.get(provider).is_some_and(|(at, known)| {
                    *at == stamp && *known == SignInCheck::NeedsSignIn
                }) => {}
            check => {
                self.seen.insert(provider.to_string(), (stamp, check));
            }
        }
    }

    /// Forget `provider` (signed out): nothing recorded shows again.
    pub(crate) fn forget(&mut self, provider: &str) {
        self.seen.remove(provider);
    }

    /// The row's `(needs_sign_in, check_error)` for `provider` whose
    /// credential now carries `stamp`. A different stamp is a new sign-in:
    /// nothing recorded before it shows.
    pub(crate) fn shown(
        &self,
        provider: &str,
        stamp: Option<std::time::SystemTime>,
    ) -> (bool, Option<String>) {
        match self.seen.get(provider) {
            Some((at, check)) if *at == stamp => match check {
                SignInCheck::NeedsSignIn => (true, None),
                SignInCheck::CouldntCheck(why) => (false, Some(why.clone())),
                SignInCheck::Valid | SignInCheck::NotChecked => (false, None),
            },
            _ => (false, None),
        }
    }
}

/// The credential the listing counts for `provider` (the Console's older
/// file included), as its modified time: a new sign-in changes it.
fn credential_stamp(home: &std::path::Path, provider: &str) -> Option<std::time::SystemTime> {
    std::fs::metadata(graff_logins::existing_credential_path(home, provider)?)
        .and_then(|meta| meta.modified())
        .ok()
}

/// Every signed-in row says what the last check of its credential found.
pub(crate) fn apply_checks(accounts: &AgentAccounts, rows: &mut [GraffLoginProvider]) {
    let home = &accounts.config().graff_home;
    let checks = lock(accounts.sign_in_checks());
    for row in rows.iter_mut().filter(|row| row.signed_in) {
        let (needs, why) = checks.shown(&row.id, credential_stamp(home, &row.id));
        row.needs_sign_in = needs;
        row.check_error = if needs { None } else { why };
    }
}

/// A GET's status (and body, on success), or why there was no answer.
async fn get_json(req: reqwest::RequestBuilder) -> (ProbeOutcome, Option<serde_json::Value>) {
    match req.send().await {
        Ok(res) => {
            let status = res.status();
            let body = if status.is_success() {
                res.json().await.ok()
            } else {
                None
            };
            (ProbeOutcome::Status(status.as_u16()), body)
        }
        Err(err) => (ProbeOutcome::of_error(&err), None),
    }
}

fn json_f64(value: &serde_json::Value) -> Option<f64> {
    value
        .as_f64()
        .or_else(|| value.as_str().and_then(|s| s.parse::<f64>().ok()))
}

fn json_i64(value: &serde_json::Value) -> Option<i64> {
    value
        .as_i64()
        .or_else(|| value.as_str().and_then(|s| s.parse::<i64>().ok()))
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    use super::*;
    use crate::agent_accounts::AgentAccountsConfig;
    use crate::graff_logins::{CHATGPT_PLAN_SCOPE, credential_path};

    fn test_config(home: &std::path::Path) -> AgentAccountsConfig {
        AgentAccountsConfig {
            data_dir: home.join("data"),
            claude_config_dir: home.join("claude"),
            claude_config_file: home.join("claude.json"),
            codex_home: home.join("codex"),
            cursor_sdk_auth_file: home.join("cursor.json"),
            graff_home: home.to_path_buf(),
        }
    }

    async fn mock_usage_server() -> (String, Arc<AtomicUsize>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let hits = Arc::new(AtomicUsize::new(0));
        let counted = hits.clone();
        tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                let (mut req, mut buf) = (Vec::new(), [0u8; 4096]);
                while !req.windows(4).any(|w| w == b"\r\n\r\n") {
                    match stream.read(&mut buf).await {
                        Ok(0) | Err(_) => break,
                        Ok(n) => req.extend_from_slice(&buf[..n]),
                    }
                }
                let line = String::from_utf8_lossy(
                    req.split(|b| *b == b'\r' || *b == b'\n')
                        .next()
                        .unwrap_or_default(),
                );
                let path = line.split_whitespace().nth(1).unwrap_or("");
                counted.fetch_add(1, Ordering::SeqCst);
                let body = if path == "/api/codex/usage" {
                    r#"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":28,"limit_window_seconds":18000,"reset_at":"2027-01-14T15:45:00Z"},"secondary_window":{"used_percent":62,"limit_window_seconds":604800,"reset_at":"2027-01-20T09:00:00Z"}},"credits":{"balance":12.5}}"#
                } else if path == "/api/oauth/usage" {
                    r#"{"five_hour":{"utilization":18.0,"resets_at":"2027-01-14T15:45:00Z"},"seven_day":{"utilization":54.0,"resets_at":"2027-01-20T09:00:00Z"},"fable":{"utilization":85.0,"resets_at":"2027-01-20T09:00:00Z"}}"#
                } else if path == "/api/oauth/profile" {
                    r#"{"account":{"email":"ops@acme.test","display_name":"Ops User","has_claude_max":true},"organization":{"name":"Acme Labs","organization_type":"claude_max"}}"#
                } else if path.starts_with("/v1/billing") {
                    r#"{"subscriptionTier":"SUBSCRIPTION_TIER_GROK_PRO","prepaidBalance":{"val":"1542"},"productUsage":[{"product":"PRODUCT_GROK_BUILD","creditUsagePercent":22.5,"currentPeriod":{"period":"weekly","end":"2027-02-03T02:40:00Z"}}]}"#
                } else {
                    ""
                };
                let reply = if body.is_empty() {
                    "HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"
                        .to_string()
                } else {
                    format!(
                        "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
                        body.len()
                    )
                };
                let _ = stream.write_all(reply.as_bytes()).await;
            }
        });
        (base, hits)
    }

    fn write_json(path: std::path::PathBuf, val: serde_json::Value) {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, val.to_string()).unwrap();
    }

    #[tokio::test]
    async fn probes_chatgpt_anthropic_and_xai_and_caches_for_non_forced_reads() {
        let (base, hits) = mock_usage_server().await;
        ENDPOINT_OVERRIDE.with(|url| *url.borrow_mut() = Some(base));
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();

        write_json(
            credential_path(home, "chatgpt-new").unwrap(),
            serde_json::json!({"email":"ada@example.test","access_token":"cg-tok","scopes":[CHATGPT_PLAN_SCOPE]}),
        );
        write_json(
            home.join(".anthropic/credentials/graff-oauth.json"),
            serde_json::json!({"access_token":"ant-tok"}),
        );
        write_json(
            credential_path(home, "xai").unwrap(),
            serde_json::json!({"email":"ada@example.test","access_token":"xai-tok"}),
        );

        let accounts = AgentAccounts::new(test_config(home));
        let offline = list_with_usage(&accounts, false).await;
        assert_eq!(hits.load(Ordering::SeqCst), 0);
        assert!(
            offline
                .iter()
                .find(|r| r.id == "xai")
                .unwrap()
                .usage_windows
                .is_empty()
        );

        let forced = list_with_usage(&accounts, true).await;
        let first_hits = hits.load(Ordering::SeqCst);
        assert_eq!(first_hits, 4);

        let cg_row = forced.iter().find(|r| r.id == "chatgpt-new").unwrap();
        assert_eq!(cg_row.plan_label.as_deref(), Some("ChatGPT Plus"));
        assert_eq!(cg_row.reset_credits, Some(12.5));
        assert_eq!(cg_row.usage_windows.len(), 2);
        assert_eq!(cg_row.usage_windows[0].label, "Session");

        let ant_row = forced.iter().find(|r| r.id == "anthropic").unwrap();
        assert_eq!(ant_row.account.as_deref(), Some("ops@acme.test"));
        assert_eq!(ant_row.organization.as_deref(), Some("Acme Labs"));
        assert_eq!(ant_row.plan_label.as_deref(), Some("Claude Max"));
        assert_eq!(ant_row.usage_windows.len(), 3);
        assert_eq!(ant_row.usage_windows[2].label, "Fable");

        let xai_row = forced.iter().find(|r| r.id == "xai").unwrap();
        assert_eq!(xai_row.plan_label.as_deref(), Some("Grok Pro"));
        assert_eq!(xai_row.prepaid_cents, Some(1542));
        assert_eq!(xai_row.usage_windows.len(), 1);
        assert_eq!(xai_row.usage_windows[0].label, "Week");

        let cached = list_with_usage(&accounts, false).await;
        assert_eq!(hits.load(Ordering::SeqCst), first_hits);
        assert_eq!(
            cached.iter().find(|r| r.id == "xai").unwrap().prepaid_cents,
            Some(1542)
        );
    }

    // ── accounts-by-agent: an expired sign-in (AB-E1 to AB-E6) ──────────

    /// A provider stand-in answering every path with the status in `status`:
    /// on 200, the same bodies as `mock_usage_server`; otherwise an empty
    /// body. Synthetic only; nothing leaves the loopback.
    async fn status_server(status: Arc<std::sync::atomic::AtomicU16>) -> String {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                let (mut req, mut buf) = (Vec::new(), [0u8; 4096]);
                while !req.windows(4).any(|w| w == b"\r\n\r\n") {
                    match stream.read(&mut buf).await {
                        Ok(0) | Err(_) => break,
                        Ok(n) => req.extend_from_slice(&buf[..n]),
                    }
                }
                let line = String::from_utf8_lossy(
                    req.split(|b| *b == b'\r' || *b == b'\n')
                        .next()
                        .unwrap_or_default(),
                );
                let path = line.split_whitespace().nth(1).unwrap_or("").to_string();
                let code = status.load(Ordering::SeqCst);
                let body = if code != 200 {
                    ""
                } else if path == "/api/codex/usage" {
                    r#"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":28,"limit_window_seconds":18000}}}"#
                } else if path == "/api/oauth/usage" {
                    r#"{"five_hour":{"utilization":18.0}}"#
                } else if path == "/api/oauth/profile" {
                    r#"{"account":{"email":"ops@example.test"}}"#
                } else if path.starts_with("/v1/billing") {
                    r#"{"subscriptionTier":"SUBSCRIPTION_TIER_GROK_PRO","productUsage":[{"product":"PRODUCT_GROK_BUILD","creditUsagePercent":22.5}]}"#
                } else {
                    ""
                };
                let reason = match code {
                    200 => "OK",
                    401 => "Unauthorized",
                    403 => "Forbidden",
                    _ => "Error",
                };
                let reply = format!(
                    "HTTP/1.1 {code} {reason}\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(reply.as_bytes()).await;
            }
        });
        base
    }

    fn sign_in_xai(home: &std::path::Path) {
        write_json(
            credential_path(home, "xai").unwrap(),
            serde_json::json!({"email":"ada@example.test","access_token":"synthetic-xai"}),
        );
    }

    fn row(rows: &[GraffLoginProvider], id: &str) -> GraffLoginProvider {
        rows.iter().find(|r| r.id == id).cloned().unwrap()
    }

    /// The usage cache's TTL running out, without waiting for it.
    fn expire_cache(accounts: &AgentAccounts) {
        lock(accounts.usage_cache()).clear();
    }

    #[test]
    fn a_sign_in_is_judged_by_status_alone() {
        use ProbeOutcome::*;
        use SignInCheck::*;
        // AB-E1: a refusal as unauthorised needs a new sign-in.
        assert_eq!(sign_in_check(&[Status(401)]), NeedsSignIn);
        // Any success wins: one endpoint moved (404), the other answered.
        assert_eq!(sign_in_check(&[Status(404), Status(200)]), Valid);
        assert_eq!(sign_in_check(&[Status(401), Status(200)]), Valid);
        assert_eq!(sign_in_check(&[Status(204)]), Valid);
        // An explicit refusal outweighs silence from another endpoint.
        assert_eq!(sign_in_check(&[TimedOut, Status(401)]), NeedsSignIn);
        // AB-E3: a timeout or no connection is "couldn't check", never expired.
        assert_eq!(
            sign_in_check(&[TimedOut]),
            CouldntCheck("no answer in time".into())
        );
        assert_eq!(
            sign_in_check(&[Unreachable("tcp connect error: refused".into())]),
            CouldntCheck("couldn't reach the provider".into())
        );
        // AB-Q2: 403, 404, 429 and 5xx say nothing about the sign-in.
        for code in [403u16, 404, 429, 500, 503] {
            assert_eq!(
                sign_in_check(&[Status(code)]),
                CouldntCheck(format!("the provider answered {code}")),
                "{code}"
            );
        }
        assert_eq!(sign_in_check(&[]), NotChecked);
    }

    #[test]
    fn a_refusal_is_remembered_until_a_success_or_a_new_sign_in() {
        let t0 = std::time::SystemTime::UNIX_EPOCH + std::time::Duration::from_secs(1_000);
        let t1 = t0 + std::time::Duration::from_secs(5);
        let mut checks = SignInChecks::default();
        assert_eq!(checks.shown("xai", Some(t0)), (false, None));
        checks.record("xai", Some(t0), SignInCheck::NeedsSignIn);
        assert_eq!(checks.shown("xai", Some(t0)), (true, None));
        // Only that provider.
        assert_eq!(checks.shown("kimi", Some(t0)), (false, None));
        // A cached listing (no probe) keeps it; so does a later timeout.
        checks.record("xai", Some(t0), SignInCheck::NotChecked);
        assert_eq!(checks.shown("xai", Some(t0)).0, true);
        checks.record(
            "xai",
            Some(t0),
            SignInCheck::CouldntCheck("no answer in time".into()),
        );
        assert_eq!(checks.shown("xai", Some(t0)).0, true);
        // AB-E4: a new sign-in (the credential rewritten) clears it.
        assert_eq!(checks.shown("xai", Some(t1)), (false, None));
        // AB-E2: a successful probe clears it.
        checks.record("xai", Some(t0), SignInCheck::NeedsSignIn);
        checks.record("xai", Some(t0), SignInCheck::Valid);
        assert_eq!(checks.shown("xai", Some(t0)), (false, None));
        // A couldn't-check reason shows until a success.
        checks.record(
            "xai",
            Some(t0),
            SignInCheck::CouldntCheck("no answer in time".into()),
        );
        assert_eq!(
            checks.shown("xai", Some(t0)),
            (false, Some("no answer in time".into()))
        );
        checks.record("xai", Some(t0), SignInCheck::Valid);
        assert_eq!(checks.shown("xai", Some(t0)), (false, None));
    }

    #[tokio::test]
    async fn an_unauthorised_probe_sets_needs_sign_in_and_a_good_one_clears_it() {
        let status = Arc::new(std::sync::atomic::AtomicU16::new(401));
        let base = status_server(status.clone()).await;
        ENDPOINT_OVERRIDE.with(|url| *url.borrow_mut() = Some(base));
        let dir = tempfile::tempdir().unwrap();
        sign_in_xai(dir.path());
        let accounts = AgentAccounts::new(test_config(dir.path()));

        let refused = row(&list_with_usage(&accounts, true).await, "xai");
        assert!(refused.signed_in, "the credential is still there");
        assert!(refused.needs_sign_in, "a 401 means sign in again");
        assert_eq!(refused.check_error, None);
        // On the wire as `needsSignIn`.
        assert_eq!(serde_json::to_value(&refused).unwrap()["needsSignIn"], true);
        // A later listing from the cache keeps saying so.
        let cached = row(&list_with_usage(&accounts, false).await, "xai");
        assert!(cached.needs_sign_in);

        status.store(200, Ordering::SeqCst);
        expire_cache(&accounts);
        let fine = row(&list_with_usage(&accounts, true).await, "xai");
        assert!(fine.signed_in && !fine.needs_sign_in);
        assert_eq!(fine.check_error, None);
        assert!(
            serde_json::to_value(&fine)
                .unwrap()
                .get("needsSignIn")
                .is_none()
        );
    }

    #[tokio::test]
    async fn a_new_sign_in_clears_needs_sign_in() {
        let status = Arc::new(std::sync::atomic::AtomicU16::new(401));
        let base = status_server(status).await;
        ENDPOINT_OVERRIDE.with(|url| *url.borrow_mut() = Some(base));
        let dir = tempfile::tempdir().unwrap();
        sign_in_xai(dir.path());
        let accounts = AgentAccounts::new(test_config(dir.path()));
        assert!(row(&list_with_usage(&accounts, true).await, "xai").needs_sign_in);

        // `graff login xai` rewrites the credential (a later stamp).
        let path = credential_path(dir.path(), "xai").unwrap();
        let later = std::fs::metadata(&path).unwrap().modified().unwrap()
            + std::time::Duration::from_secs(5);
        std::fs::File::options()
            .write(true)
            .open(&path)
            .unwrap()
            .set_modified(later)
            .unwrap();
        let fresh = row(&list_with_usage(&accounts, false).await, "xai");
        assert!(fresh.signed_in && !fresh.needs_sign_in);
    }

    #[tokio::test]
    async fn signing_out_leaves_no_needs_sign_in_behind() {
        let status = Arc::new(std::sync::atomic::AtomicU16::new(401));
        let base = status_server(status).await;
        ENDPOINT_OVERRIDE.with(|url| *url.borrow_mut() = Some(base));
        let dir = tempfile::tempdir().unwrap();
        sign_in_xai(dir.path());
        let accounts = AgentAccounts::new(test_config(dir.path()));
        assert!(row(&list_with_usage(&accounts, true).await, "xai").needs_sign_in);
        let after = accounts.sign_out_graff_login("xai").await.unwrap();
        let xai = row(&after, "xai");
        assert!(!xai.signed_in && !xai.needs_sign_in);
        // And once signed in again, the old refusal is gone.
        sign_in_xai(dir.path());
        let back = row(&list_with_usage(&accounts, false).await, "xai");
        assert!(back.signed_in && !back.needs_sign_in);
    }

    #[tokio::test]
    async fn an_unreachable_provider_is_couldnt_check_never_expired() {
        // A port that was just closed: the connection is refused at once.
        let closed = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", closed.local_addr().unwrap());
        drop(closed);
        ENDPOINT_OVERRIDE.with(|url| *url.borrow_mut() = Some(base));
        let dir = tempfile::tempdir().unwrap();
        sign_in_xai(dir.path());
        let accounts = AgentAccounts::new(test_config(dir.path()));
        let xai = row(&list_with_usage(&accounts, true).await, "xai");
        assert!(xai.signed_in);
        assert!(!xai.needs_sign_in, "no answer is not a refusal");
        assert_eq!(
            xai.check_error.as_deref(),
            Some("couldn't reach the provider")
        );
        assert_eq!(
            serde_json::to_value(&xai).unwrap()["checkError"],
            "couldn't reach the provider"
        );
    }

    #[tokio::test]
    async fn a_forbidden_answer_is_couldnt_check_not_expired() {
        let status = Arc::new(std::sync::atomic::AtomicU16::new(403));
        let base = status_server(status).await;
        ENDPOINT_OVERRIDE.with(|url| *url.borrow_mut() = Some(base));
        let dir = tempfile::tempdir().unwrap();
        sign_in_xai(dir.path());
        let accounts = AgentAccounts::new(test_config(dir.path()));
        let xai = row(&list_with_usage(&accounts, true).await, "xai");
        assert!(!xai.needs_sign_in);
        assert_eq!(
            xai.check_error.as_deref(),
            Some("the provider answered 403")
        );
    }

    #[tokio::test]
    async fn every_probed_provider_is_judged_the_same_way() {
        // AB-E6: ChatGPT (two endpoints), the Console (usage and profile)
        // and xAI all read a 401 the same way: by status, not by name.
        let status = Arc::new(std::sync::atomic::AtomicU16::new(401));
        let base = status_server(status).await;
        ENDPOINT_OVERRIDE.with(|url| *url.borrow_mut() = Some(base));
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        write_json(
            credential_path(home, "chatgpt-new").unwrap(),
            serde_json::json!({"email":"ada@example.test","access_token":"synthetic-cg","scopes":[CHATGPT_PLAN_SCOPE]}),
        );
        write_json(
            home.join(".anthropic/credentials/graff-oauth.json"),
            serde_json::json!({"access_token":"synthetic-ant"}),
        );
        sign_in_xai(home);
        let accounts = AgentAccounts::new(test_config(home));
        let rows = list_with_usage(&accounts, true).await;
        for id in ["chatgpt-new", "anthropic", "xai"] {
            assert!(row(&rows, id).needs_sign_in, "{id}");
        }
        // Providers graff doesn't probe are never marked.
        for id in ["kimi", "zai", "claude-agent"] {
            assert!(!row(&rows, id).needs_sign_in, "{id}");
        }
    }

    #[test]
    fn parses_xai_monthly_plan_credits_fallback() {
        let body = serde_json::json!({
            "subscriptionTier": "SUBSCRIPTION_TIER_SUPER_GROK_HEAVY",
            "prepaidBalance": { "val": 1250 },
            "monthlyPlanCredits": {
                "PRODUCT_GROK_BUILD": { "total": 50.0, "remaining": 32.5, "nextResetDate": "2027-02-01T00:00:00Z" }
            }
        });
        let snap = parse_grok_billing(&body).unwrap();
        assert_eq!(snap.plan_label.as_deref(), Some("SuperGrok Heavy"));
        assert_eq!(snap.prepaid_cents, Some(1250));
        assert_eq!(snap.reset_credits, Some(50.0));
        assert_eq!(snap.windows.len(), 1);
        assert_eq!(snap.windows[0].label, "Credits");
        assert!((snap.windows[0].used_fraction - 0.35).abs() < 1e-5);
    }
}

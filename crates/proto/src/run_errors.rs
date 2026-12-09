//! What a failed run's error means for the person reading it: the agent's
//! provider needs a sign-in, its usage limit was reached, the API key it fell
//! back to was rejected, or something else. The desktop and the phone read
//! the same error text the adapters and the engine write, and both name these
//! the same way.
//!
//! This only labels plain error text. A provider-typed failure
//! ([`crate::ReauthProvider`]) keeps its own recovery card, graff's typed
//! key rejection ([`crate::KeyRejected`]) is written as text this reads as
//! [`ProviderProblem::KeyRejected`] ([`key_rejected_message`]), and no
//! sign-in route or command is ever taken from the message: a client that
//! offers "Log in" or "Update key" routes it by the chat's own agent. The cases both apps must agree
//! on live in `apps/parity/vectors/run-errors.json`.

/// A provider-side reason a turn couldn't run that Settings → Accounts can fix.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProviderProblem {
    /// Not signed in, signed out, or an expired or rejected login.
    SignedOut,
    /// The account's usage or rate limit was hit (another account helps).
    LimitReached,
    /// The provider rejected an API key (graff's own key, or the key it fell
    /// back to after a plan ran out). The sign-in, if any, is fine: signing
    /// in again doesn't help, replacing or removing the key does.
    KeyRejected,
}

impl ProviderProblem {
    /// The error card's label.
    pub fn label(self) -> &'static str {
        match self {
            Self::SignedOut => "Signed out",
            Self::LimitReached => "Limit reached",
            Self::KeyRejected => "API key rejected",
        }
    }

    /// The button that fixes it.
    pub fn action_label(self) -> &'static str {
        match self {
            Self::SignedOut | Self::LimitReached => "Log in",
            Self::KeyRejected => "Update key",
        }
    }

    /// The vector's name for it (`apps/parity/vectors/run-errors.json`).
    pub fn as_str(self) -> &'static str {
        match self {
            Self::SignedOut => "signedOut",
            Self::LimitReached => "limitReached",
            Self::KeyRejected => "keyRejected",
        }
    }
}

/// graff's own words for a rejected API key: "<Provider> API key was rejected
/// (<source>): replace or remove the key. Your sign-in is not affected.", or
/// after a plan handoff "<Provider> plan is out of usage, and the fallback API
/// key (<source>) was rejected: ...". Checked before everything else, so a
/// provider whose name reads like another failure ("GitHub Copilot") or a
/// message that also says "sign in" still reads as the key. graff's older
/// generic "provider authentication failed: sign in again or check the API
/// key" is deliberately NOT here: it can't say which credential failed, so it
/// stays [`ProviderProblem::SignedOut`] (a lapsed sign-in is the common cause,
/// and "Log in" lands on the same Accounts page that lists both). Claude
/// Code's "Invalid API key · Please run /login" is a sign-in, too.
const KEY_REJECTED: &[&str] = &[
    "api key was rejected",
    "fallback api key",
    "sign-in is not affected",
];

const SIGNED_OUT: &[&str] = &[
    "isn't signed in",
    "is not signed in",
    "not signed in",
    "not logged in",
    "please run /login",
    "run `claude login`",
    "run codex login",
    "authentication failed",
    "authentication_error",
    "sign in to claude again",
    "please sign in again",
    "sign in again",
    "log in again",
    "invalid api key",
    "invalid x-api-key",
    "oauth token has expired",
    "token has expired",
    "token expired",
    "unauthorized",
    "http 401",
    "status 401",
    "(401)",
    "401 ",
    "logged out",
];

const LIMIT_REACHED: &[&str] = &[
    "usage limit",
    "limit reached",
    "rate limit",
    "rate-limit",
    "you've hit your",
    "you have hit your",
    "hit your limit",
    "quota",
    "http 429",
    "status 429",
    "(429)",
    "too many requests",
];

/// Failures that read like a sign-in or limit but that signing in to the
/// agent's provider doesn't fix: hosted credit, GitHub's own API, and
/// Harness's own account.
const NOT_THE_PROVIDER: &[&str] = &[
    "credit",
    "github",
    "graphql:",
    "harness login",
    "unsupported_capability",
];

/// The problem `message` reports, if the agent's provider account (its
/// sign-in or its API key) can fix it.
pub fn provider_problem(message: &str) -> Option<ProviderProblem> {
    // Curly apostrophes read as straight ones ("isn’t signed in").
    let text = message.to_ascii_lowercase().replace('\u{2019}', "'");
    if KEY_REJECTED.iter().any(|needle| text.contains(needle)) {
        return Some(ProviderProblem::KeyRejected);
    }
    if NOT_THE_PROVIDER.iter().any(|needle| text.contains(needle)) {
        return None;
    }
    if SIGNED_OUT.iter().any(|needle| text.contains(needle)) {
        return Some(ProviderProblem::SignedOut);
    }
    if LIMIT_REACHED.iter().any(|needle| text.contains(needle)) {
        return Some(ProviderProblem::LimitReached);
    }
    None
}

/// The run error for graff's typed `api_key_rejected` failure
/// ([`crate::KeyRejected`]): graff's own message when it already reads as a
/// rejected key, else that message under a "<provider> API key was rejected"
/// lead, so the typed failure always gets the key card whatever its prose
/// says ("unauthorized", "sign in again", ...).
pub fn key_rejected_message(provider: &str, message: &str) -> String {
    let message = message.trim();
    if provider_problem(message) == Some(ProviderProblem::KeyRejected) {
        return message.to_owned();
    }
    let provider = if provider.is_empty() { "The" } else { provider };
    if message.is_empty() {
        format!("{provider} API key was rejected. Your sign-in is not affected.")
    } else {
        format!("{provider} API key was rejected: {message}")
    }
}

/// A run error the agent typed, classified by what happened rather than by
/// its prose. Carried on the error part (`MessagePart::Error.error_class`),
/// so neither client reads it out of the message. Its copy is in
/// `apps/parity/vectors/run-errors.json` (`classes`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum RunErrorClass {
    /// A response stream stalled, the agent retried by itself, and the
    /// service then rejected the retry. The work the turn finished before
    /// the stall is kept; retrying the turn is the remedy.
    StallRetryRejected,
}

impl RunErrorClass {
    /// The vector's and the session doc's name for it.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::StallRetryRejected => "stallRetryRejected",
        }
    }

    /// The class `name` names; anything else (a newer writer's class this
    /// build doesn't know) is none, so the part keeps the plain Error card.
    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "stallRetryRejected" => Some(Self::StallRetryRejected),
            _ => None,
        }
    }

    /// The class of an agent's failed `session/prompt`, from its JSON-RPC
    /// error `data`: the ordered `attempts` the agent made, each
    /// `{"outcome": "<what happened>"}`. Only the outcomes are read, never
    /// prose, a status or a provider. `stream_stalled` followed later by a
    /// final `request_rejected` is [`Self::StallRetryRejected`]; a rejection
    /// with no stall before it, or any other shape, is none.
    pub fn from_acp(data: &serde_json::Value) -> Option<Self> {
        let attempts = data.get("attempts")?.as_array()?;
        let outcomes = attempts
            .iter()
            .map(|attempt| attempt.get("outcome")?.as_str())
            .collect::<Option<Vec<_>>>()?;
        let (last, earlier) = outcomes.split_last()?;
        (*last == "request_rejected" && earlier.contains(&"stream_stalled"))
            .then_some(Self::StallRetryRejected)
    }
}

/// `deserialize_with` for an optional [`RunErrorClass`]: an unknown name is
/// none rather than an error, so a part from a newer writer still loads.
pub fn lenient_class<'de, D>(deserializer: D) -> Result<Option<RunErrorClass>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let name: Option<String> = serde::Deserialize::deserialize(deserializer)?;
    Ok(name.as_deref().and_then(RunErrorClass::parse))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_errors_the_adapters_and_engine_write() {
        for signed_out in [
            "Claude Code isn't signed in. Use Settings → Agents → Sign in.",
            "Authentication failed — sign in to Claude again.",
            "Invalid API key · Please run /login",
            "OAuth token has expired. Please obtain a new token or refresh your existing token.",
            "Not logged in · Please run /login",
            "Request failed (401) Unauthorized",
            "Codex isn\u{2019}t signed in on this computer.",
        ] {
            assert_eq!(
                provider_problem(signed_out),
                Some(ProviderProblem::SignedOut),
                "{signed_out}"
            );
        }
        for key in [
            "Anthropic API key was rejected (ANTHROPIC_API_KEY): replace or remove the key. Your sign-in is not affected.",
            "Anthropic plan is out of usage, and the fallback API key (keychain) was rejected: replace or remove the key.",
            "GitHub Copilot API key was rejected (env): replace or remove the key. Your sign-in is not affected.",
            "Anthropic API key was rejected (env): unauthorized (401). Your sign-in is not affected.",
        ] {
            assert_eq!(
                provider_problem(key),
                Some(ProviderProblem::KeyRejected),
                "{key}"
            );
        }
        // graff's older, generic text can't tell the credentials apart.
        assert_eq!(
            provider_problem("provider authentication failed: sign in again or check the API key"),
            Some(ProviderProblem::SignedOut)
        );
        assert_eq!(
            provider_problem(
                "Anthropic sign-in was rejected: sign in again (graff login anthropic)"
            ),
            Some(ProviderProblem::SignedOut)
        );
        for limited in [
            "Claude usage limit reached — try again after the limit resets.",
            "Claude 5-hour limit reached — the turn was blocked. Try again after it resets.",
            "You've hit your usage limit. Upgrade to Pro or try again later.",
            "429 Too Many Requests",
            "rate limited (429): quota/billing cap",
        ] {
            assert_eq!(
                provider_problem(limited),
                Some(ProviderProblem::LimitReached),
                "{limited}"
            );
        }
        for other in [
            "Claude is overloaded right now — try again shortly.",
            "The selected model isn't available.",
            "Your Codegraff credit is used up. Add credit and try again.",
            "GitHub API rate limit reached",
            "GraphQL: API rate limit exceeded",
            "not signed in — run `harness login` on this machine first",
            "chatgpt-new returned 400 (subscription_sharing_unsupported_capability): Unsupported capability: use an API key instead",
            "Request failed (400): unsupported_capability — check your sign-in method or API key",
            "CodeGraff exited with status 1",
            "Listening on port 4012",
            "",
        ] {
            assert_eq!(provider_problem(other), None, "{other}");
        }
    }

    #[test]
    fn labels_name_the_problem_and_the_fix() {
        assert_eq!(ProviderProblem::SignedOut.label(), "Signed out");
        assert_eq!(ProviderProblem::LimitReached.label(), "Limit reached");
        assert_eq!(ProviderProblem::SignedOut.action_label(), "Log in");
        assert_eq!(ProviderProblem::LimitReached.action_label(), "Log in");
        assert_eq!(ProviderProblem::KeyRejected.label(), "API key rejected");
        assert_eq!(ProviderProblem::KeyRejected.action_label(), "Update key");
    }

    #[test]
    fn a_typed_key_rejection_always_reads_as_the_key() {
        let own = "Anthropic API key was rejected (env): replace or remove the key. Your sign-in is not affected.";
        assert_eq!(key_rejected_message("anthropic", own), own);
        for (provider, message) in [
            (
                "anthropic",
                "provider authentication failed: sign in again or check the API key",
            ),
            ("openai", "unauthorized"),
            ("github-copilot", "GitHub said no"),
            ("", ""),
        ] {
            let text = key_rejected_message(provider, message);
            assert_eq!(
                provider_problem(&text),
                Some(ProviderProblem::KeyRejected),
                "{text}"
            );
        }
    }

    /// The cases the phone checks too (`ParityTests.swift`): both apps label
    /// the same messages the same way.
    #[test]
    fn matches_the_shared_parity_vector() {
        let vector: serde_json::Value =
            serde_json::from_str(include_str!("../../../apps/parity/vectors/run-errors.json"))
                .unwrap();
        let cases = vector["cases"].as_array().unwrap();
        assert!(!cases.is_empty());
        for case in cases {
            let message = case["message"].as_str().unwrap();
            let expect = case["expect"].as_str();
            assert_eq!(
                provider_problem(message).map(ProviderProblem::as_str),
                expect,
                "{message}"
            );
            if let Some(problem) = provider_problem(message) {
                assert_eq!(
                    Some(problem.label()),
                    vector["labels"][problem.as_str()].as_str()
                );
                assert_eq!(
                    Some(problem.action_label()),
                    vector["actionLabels"][problem.as_str()].as_str()
                );
            }
        }
    }

    /// The agent's typed attempts, as the shared vector lists them: only a
    /// stall followed by a rejected retry gets the class.
    #[test]
    fn typed_attempts_match_the_shared_parity_vector() {
        let vector: serde_json::Value =
            serde_json::from_str(include_str!("../../../apps/parity/vectors/run-errors.json"))
                .unwrap();
        let cases = vector["wireCases"].as_array().unwrap();
        assert!(cases.iter().any(|c| c["expect"].is_string()));
        assert!(cases.iter().any(|c| c["expect"].is_null()));
        for case in cases {
            assert_eq!(
                RunErrorClass::from_acp(&case["data"]).map(RunErrorClass::as_str),
                case["expect"].as_str(),
                "{}",
                case["data"]
            );
        }
        let classes = vector["classes"].as_object().unwrap();
        for name in classes.keys() {
            let class = RunErrorClass::parse(name).expect(name);
            assert_eq!(class.as_str(), name);
        }
        assert_eq!(RunErrorClass::parse("somethingNewer"), None);
    }

    /// A long attempt list reads in one pass and only its order decides:
    /// the stall may be anywhere before the final rejection, and one
    /// malformed attempt anywhere makes the list untyped.
    #[test]
    fn a_long_attempt_list_is_read_by_its_order_alone() {
        let attempt = |outcome: &str| serde_json::json!({ "outcome": outcome });
        let mut attempts = vec![attempt("stream_stalled")];
        attempts.extend((0..100_000).map(|_| attempt("succeeded")));
        attempts.push(attempt("request_rejected"));
        let typed = serde_json::json!({ "attempts": attempts.clone() });
        assert_eq!(
            RunErrorClass::from_acp(&typed),
            Some(RunErrorClass::StallRetryRejected)
        );
        let mut broken = attempts.clone();
        broken[50_000] = serde_json::json!({ "outcome": 1 });
        assert_eq!(
            RunErrorClass::from_acp(&serde_json::json!({ "attempts": broken })),
            None
        );
        let mut no_stall = attempts;
        no_stall[0] = attempt("succeeded");
        assert_eq!(
            RunErrorClass::from_acp(&serde_json::json!({ "attempts": no_stall })),
            None
        );
        // Nesting as deep as a JSON-RPC line can carry, inside an attempt.
        let deep = format!(
            "{{\"attempts\":[{{\"outcome\":\"stream_stalled\",\"x\":{}0{}}},{{\"outcome\":\"request_rejected\"}}]}}",
            "[".repeat(120),
            "]".repeat(120)
        );
        assert_eq!(
            RunErrorClass::from_acp(&serde_json::from_str(&deep).unwrap()),
            Some(RunErrorClass::StallRetryRejected)
        );
    }
}

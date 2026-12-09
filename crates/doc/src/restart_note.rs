//! The note a run's entry carries when Harness restarted under it (a quit,
//! an update, a crash). The engine writes it as the entry's error part; the
//! transcript reads it back to pick the chip's tone. A run that picks itself
//! back up, or that waits on an answer the user can still give, gets a calm
//! notice. A run that won't resume keeps the error.

/// The run will not resume on its own (too old, out of revivals, or nothing
/// to re-send).
pub const NOT_RESUMED: &str = "Run interrupted by engine restart";

/// The run was parked on a question when CodeGraff restarted: the question
/// stays answerable, and answering it continues the run.
pub const AWAITING_ANSWER: &str =
    "CodeGraff restarted — answer the question to pick this run back up";

const PRODUCTS: [&str; 2] = ["CodeGraff", "Harness"];
const RESUME_SUFFIX: &str = " — picking this run back up";
const AWAITING_SUFFIX: &str = " restarted — answer the question to pick this run back up";
const RESTART_RESUME_SUFFIX: &str = " restarted — picking this run back up";
const UPDATE_INFIX: &str = " updated to v";

/// The run is being picked back up on its own. `updated_to` names the version
/// CodeGraff came back as, when the restart was an update.
pub fn resuming(updated_to: Option<&str>) -> String {
    match updated_to {
        Some(version) => format!("CodeGraff updated to v{version}{RESUME_SUFFIX}"),
        None => format!("CodeGraff{RESTART_RESUME_SUFFIX}"),
    }
}

fn version_ok(version: &str) -> bool {
    version.as_bytes().first().is_some_and(u8::is_ascii_digit)
        && version
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'-' | b'+'))
}

/// Whether `message` is one of the calm restart notes above (rendered as a
/// notice, not an error). Historical transcripts still say Harness.
pub fn is_calm(message: &str) -> bool {
    for product in PRODUCTS {
        let Some(rest) = message.strip_prefix(product) else {
            continue;
        };
        if rest == RESTART_RESUME_SUFFIX || rest == AWAITING_SUFFIX {
            return true;
        }
        // Match the complete recovery note, not a broad product/restart prefix:
        // failed recoveries and non-resumed runs must keep their error treatment.
        if let Some(version) = rest
            .strip_prefix(UPDATE_INFIX)
            .and_then(|s| s.strip_suffix(RESUME_SUFFIX))
        {
            return version_ok(version);
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn restart_notices_match_the_shared_presentation_vector() {
        let vector: serde_json::Value = serde_json::from_str(include_str!(
            "../../../apps/parity/vectors/restart-notices.json"
        ))
        .unwrap();
        for case in vector["cases"].as_array().unwrap() {
            let message = case["message"].as_str().unwrap();
            assert_eq!(is_calm(message), case["expect"].is_string(), "{message}");
        }
    }

    #[test]
    fn calm_notes_are_told_apart_from_the_error() {
        assert!(is_calm(&resuming(None)));
        assert!(is_calm(&resuming(Some("0.2.135"))));
        assert!(is_calm(AWAITING_ANSWER));
        assert!(!is_calm(NOT_RESUMED));
        assert!(!is_calm("Run interrupted by engine restart — resuming"));
        assert!(!is_calm("Harness restarted the agent: exit code 1"));
        assert!(!is_calm("CodeGraff restarted the agent: exit code 1"));
        assert_eq!(
            resuming(Some("0.2.135")),
            "CodeGraff updated to v0.2.135 — picking this run back up"
        );
        assert!(is_calm(
            "Harness updated to v0.2.135 — picking this run back up"
        ));
        assert!(is_calm("Harness restarted — picking this run back up"));
    }
}

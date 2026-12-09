//! Reserved, live-only `WatchToolProgress` record for an explicitly confirmed
//! shared build-slot wait. This is not transcript content or an idle heuristic.

pub const BUILD_WAIT_TOOL_ID: &str = "harness:build-wait";

/// Reserved, live-only `WatchToolProgress` record naming the command that
/// waits for the build slot (#266), beside the `BUILD_WAIT_TOOL_ID` record.
/// Its output is JSON, `{"command":"zig build test","queued":1}`: the command
/// `scripts/heavy-build.sh` was asked to run by the earliest waiter, and how
/// many of this run's commands wait in all. It only refines a live
/// `BUILD_WAIT_TOOL_ID` record; a client that doesn't know it ignores it.
pub const BUILD_WAIT_COMMAND_TOOL_ID: &str = "harness:build-wait-command";

/// The longest command text the engine publishes, in characters. The wrapper
/// already cuts its command line to this length.
pub const BUILD_WAIT_COMMAND_MAX_CHARS: usize = 160;

/// Reserved, live-only `WatchToolProgress` record carrying graff's
/// `_meta["graff/waiting"]` payload while a parked session waits on detached
/// background jobs or subagents.
pub const GRAFF_WAITING_TOOL_ID: &str = "harness:graff-waiting";

/// What waits for the build slot: the earliest waiter's command, and how many
/// of the run's commands wait.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct BuildWaitCommand {
    pub command: String,
    pub queued: u32,
}

pub fn build_wait_item(since: i64) -> crate::ToolProgressItem {
    crate::ToolProgressItem {
        tool_id: BUILD_WAIT_TOOL_ID.into(),
        output: since.to_string(),
        state: Some("waiting".into()),
    }
}

fn trim_ascii_space(text: &str) -> &str {
    text.trim_matches(|c| matches!(c, ' ' | '\t' | '\r' | '\n'))
}

/// The command text a wrapper recorded, as the engine publishes it: its first
/// line, without control characters, trimmed, and cut to
/// `BUILD_WAIT_COMMAND_MAX_CHARS` characters. `None` when nothing is left.
pub fn build_wait_command_text(raw: &str) -> Option<String> {
    let line = raw.split('\n').next().unwrap_or_default();
    let clean: String = line
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    let text: String = trim_ascii_space(&clean)
        .chars()
        .take(BUILD_WAIT_COMMAND_MAX_CHARS)
        .collect();
    let text = trim_ascii_space(&text);
    (!text.is_empty()).then(|| text.to_string())
}

pub fn build_wait_command_item(command: &str, queued: u32) -> crate::ToolProgressItem {
    crate::ToolProgressItem {
        tool_id: BUILD_WAIT_COMMAND_TOOL_ID.into(),
        output: serde_json::json!({ "command": command, "queued": queued.max(1) }).to_string(),
        state: Some("waiting".into()),
    }
}

/// The first valid reserved command record: state `waiting`, and output a JSON
/// object whose `command` is a string with something besides ASCII spaces.
/// `queued` is read when it is a positive integer, and is 1 otherwise.
pub fn build_wait_command(items: &[crate::ToolProgressItem]) -> Option<BuildWaitCommand> {
    items
        .iter()
        .filter(|item| {
            item.tool_id == BUILD_WAIT_COMMAND_TOOL_ID && item.state.as_deref() == Some("waiting")
        })
        .find_map(|item| {
            let value: serde_json::Value = serde_json::from_str(&item.output).ok()?;
            let command = trim_ascii_space(value.get("command")?.as_str()?);
            if command.is_empty() {
                return None;
            }
            let queued = value
                .get("queued")
                .and_then(serde_json::Value::as_u64)
                .and_then(|n| u32::try_from(n).ok())
                .filter(|n| *n > 0)
                .unwrap_or(1);
            Some(BuildWaitCommand {
                command: command.to_string(),
                queued,
            })
        })
}

/// Earliest valid start (Unix seconds) among reserved waiting records only.
pub fn build_wait_since(items: &[crate::ToolProgressItem]) -> Option<i64> {
    items
        .iter()
        .filter(|item| {
            item.tool_id == BUILD_WAIT_TOOL_ID && item.state.as_deref() == Some("waiting")
        })
        .filter_map(|item| item.output.parse::<i64>().ok().filter(|since| *since > 0))
        .min()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn desktop_build_wait_vectors() {
        #[derive(serde::Deserialize)]
        struct Case {
            name: String,
            items: Vec<crate::ToolProgressItem>,
            expected: Option<i64>,
            /// The command record a case expects; absent means none.
            #[serde(default)]
            command: Option<BuildWaitCommand>,
        }
        #[derive(serde::Deserialize)]
        struct Vectors {
            cases: Vec<Case>,
        }
        let vectors: Vectors =
            serde_json::from_str(include_str!("../../../protocol/desktop/build-wait.json"))
                .expect("valid shared build-wait vectors");
        for case in vectors.cases {
            assert_eq!(
                build_wait_since(&case.items),
                case.expected,
                "{}",
                case.name
            );
            assert_eq!(
                build_wait_command(&case.items),
                case.command,
                "{}",
                case.name
            );
        }
    }

    #[test]
    fn build_wait_contract_selects_only_valid_reserved_waits() {
        let valid = build_wait_item(123);
        assert_eq!(valid.tool_id, BUILD_WAIT_TOOL_ID);
        assert_eq!(valid.output, "123");
        assert_eq!(valid.state.as_deref(), Some("waiting"));
        assert_eq!(build_wait_since(&[]), None);
        assert_eq!(
            build_wait_since(&[valid.clone(), build_wait_item(99)]),
            Some(99)
        );
        let mut invalid = vec![build_wait_item(0), build_wait_item(-1)];
        for output in ["", "abc", "1.5", " 123", "9223372036854775808"] {
            let mut item = valid.clone();
            item.output = output.into();
            invalid.push(item);
        }
        for state in [None, Some("running".into()), Some("acquired".into())] {
            let mut item = valid.clone();
            item.state = state;
            invalid.push(item);
        }
        let mut ordinary = valid.clone();
        ordinary.tool_id = "shell".into();
        invalid.push(ordinary);
        assert_eq!(build_wait_since(&invalid), None);
        invalid.push(valid);
        assert_eq!(build_wait_since(&invalid), Some(123));
    }

    #[test]
    fn build_wait_command_names_what_waits_and_round_trips() {
        let item = build_wait_command_item("zig build test -Dtest-filter=\"synthetic\"", 2);
        assert_eq!(item.tool_id, BUILD_WAIT_COMMAND_TOOL_ID);
        assert_eq!(item.state.as_deref(), Some("waiting"));
        assert_eq!(
            build_wait_command(std::slice::from_ref(&item)),
            Some(BuildWaitCommand {
                command: "zig build test -Dtest-filter=\"synthetic\"".into(),
                queued: 2,
            })
        );
        // The command record is not itself a wait: only the timestamp record is.
        assert_eq!(build_wait_since(std::slice::from_ref(&item)), None);
        assert_eq!(
            build_wait_command(&[build_wait_command_item("cargo test", 0)])
                .unwrap()
                .queued,
            1
        );
    }

    #[test]
    fn build_wait_command_text_is_one_clean_bounded_line() {
        assert_eq!(build_wait_command_text(""), None);
        assert_eq!(build_wait_command_text(" \t\n"), None);
        assert_eq!(build_wait_command_text("\nzig build test"), None);
        assert_eq!(
            build_wait_command_text("  zig build test\nsecond line\n").as_deref(),
            Some("zig build test")
        );
        assert_eq!(
            build_wait_command_text("cargo\u{1b}[31m test\r").as_deref(),
            Some("cargo [31m test")
        );
        let long = "é".repeat(BUILD_WAIT_COMMAND_MAX_CHARS + 40);
        let cut = build_wait_command_text(&long).unwrap();
        assert_eq!(cut.chars().count(), BUILD_WAIT_COMMAND_MAX_CHARS);
    }
}

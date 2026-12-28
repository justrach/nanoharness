//! Connection-local ACP v2 Preview projection (schema-v2.0.0-beta.4).
//!
//! Call in wire order, on the reducer for the connection that received the
//! frame. Use a fresh reducer for a replaying resume; keep any earlier local
//! transcript separately until the replay outcome is known. No I/O or actions
//! (including cancellation or granting permission) originate here.

use std::collections::{BTreeMap, HashMap};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::{Map, Value};

type Fields = Map<String, Value>;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub(super) enum EntityKind {
    UserMessage,
    AgentMessage,
    Thought,
    SessionMessage,
    Tool,
    Terminal,
    Plan,
    Compaction,
}

#[derive(Debug, Default)]
pub(super) struct Entity {
    pub fields: Fields,
    /// None means no output has been reported (or it was cleared).
    pub terminal_bytes: Option<Vec<u8>>,
    // A streamed message may precede its metadata. Remember when any part
    // arrived so a later child announcement cannot authorize old content.
    message_first_seen: Option<u64>,
    message_in_history: bool,
    // A changed endpoint/link cannot inherit text from an older binding.
    message_binding_stale: bool,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(super) enum Replay {
    #[default]
    NotRequested,
    Pending,
    Marked,
    /// Successful response without this session's required marker.
    ConfirmedWithoutMarker,
    Truncated,
}

#[derive(Debug, Default)]
pub(super) struct Session {
    pub parent: Option<String>,
    announced_at: u64,
    pub replay: Replay,
    /// Fields from the parent's announcements, not including mirrored state.
    pub announcement: Fields,
    /// Current whole snapshot, from this session or its parent's live mirror.
    pub state: Option<Value>,
    /// First-seen timeline order, scoped to this session.
    pub order: Vec<(EntityKind, String)>,
    pub entities: HashMap<(EntityKind, String), Entity>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Applied {
    History,
    Live,
    ReplayMarker,
    Ignored,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Invalid {
    Shape,
    UnknownSession,
    Ownership,
    UnexpectedMarker,
}

pub(super) struct Reducer {
    sessions: HashMap<String, Session>,
    replay_in_flight: bool,
    sequence: u64,
}

pub(super) struct SiblingCommunication<'a> {
    pub sender: &'a str,
    pub recipient: &'a str,
    pub sender_id: &'a str,
    pub recipient_id: &'a str,
    pub sender_title: Option<&'a str>,
    pub recipient_title: Option<&'a str>,
    pub content: &'a [Value],
    pub history: bool,
}

impl Reducer {
    /// Create before sending a resume with replay, or for an ordinary session
    /// once its root ID is known. Use one reducer per root activation.
    pub fn new(root: String, replay: bool) -> Self {
        Self {
            sessions: HashMap::from([(
                root,
                Session {
                    replay: if replay {
                        Replay::Pending
                    } else {
                        Replay::NotRequested
                    },
                    ..Session::default()
                },
            )]),
            replay_in_flight: replay,
            sequence: 0,
        }
    }

    pub fn session(&self, id: &str) -> Option<&Session> {
        self.sessions.get(id)
    }

    /// Project both observations into the root transcript's message identity.
    /// The child copy can supply content before the root copy arrives, but
    /// only an explicit cross-reference allows it to stand in for that copy.
    pub fn communications<'a>(
        &'a self,
        root: &str,
    ) -> BTreeMap<(&'a str, &'a str, bool), &'a [Value]> {
        let mut rows = BTreeMap::new();
        for (owner, session) in &self.sessions {
            if owner != root && session.parent.as_deref() != Some(root) {
                continue;
            }
            for ((kind, id), entity) in &session.entities {
                if *kind != EntityKind::SessionMessage {
                    continue;
                }
                let fields = &entity.fields;
                let (Ok(sender), Ok(recipient)) = (
                    string(fields, "senderSessionId"),
                    string(fields, "recipientSessionId"),
                ) else {
                    continue;
                };
                let (child, outgoing, reference) = if sender == root {
                    (recipient, true, "senderMessageId")
                } else if recipient == root {
                    (sender, false, "recipientMessageId")
                } else {
                    continue;
                };
                if self.session(child).and_then(|s| s.parent.as_deref()) != Some(root) {
                    continue;
                }
                let key = if owner == root {
                    id.as_str()
                } else if owner == child {
                    let Ok(link) = string(fields, reference) else {
                        continue;
                    };
                    link
                } else {
                    continue;
                };
                let Some(content) = fields.get("content").and_then(Value::as_array) else {
                    continue;
                };
                if owner == root {
                    rows.insert((key, child, outgoing), content.as_slice());
                } else {
                    rows.entry((key, child, outgoing))
                        .or_insert(content.as_slice());
                }
            }
        }
        rows
    }

    /// Only project two reciprocally linked endpoint observations. Neither
    /// child speaks for the root, and a later announcement must not authorize
    /// content that was already received before both children existed.
    pub fn sibling_communications<'a>(&'a self, root: &str) -> Vec<SiblingCommunication<'a>> {
        if !self
            .session(root)
            .is_some_and(|session| session.parent.is_none())
        {
            return Vec::new();
        }
        let mut rows = Vec::new();
        for (sender, source) in &self.sessions {
            if source.parent.as_deref() != Some(root) {
                continue;
            }
            for ((kind, sender_id), message) in &source.entities {
                if *kind != EntityKind::SessionMessage || sender_id.is_empty() {
                    continue;
                }
                let fields = &message.fields;
                let (Ok(from), Ok(recipient), Ok(recipient_id)) = (
                    string(fields, "senderSessionId"),
                    string(fields, "recipientSessionId"),
                    string(fields, "recipientMessageId"),
                ) else {
                    continue;
                };
                if from != sender || recipient == sender || recipient_id.is_empty() {
                    continue;
                }
                let Some(target) = self.session(recipient) else {
                    continue;
                };
                if target.parent.as_deref() != Some(root)
                    || message.message_binding_stale
                    || message
                        .message_first_seen
                        .is_none_or(|seen| seen < target.announced_at)
                {
                    continue;
                }
                let Some(copy) = target
                    .entities
                    .get(&(EntityKind::SessionMessage, recipient_id.to_owned()))
                else {
                    continue;
                };
                if copy.message_binding_stale
                    || copy
                        .message_first_seen
                        .is_none_or(|seen| seen < source.announced_at)
                    || string(&copy.fields, "senderSessionId") != Ok(sender.as_str())
                    || string(&copy.fields, "recipientSessionId") != Ok(recipient)
                    || string(&copy.fields, "senderMessageId") != Ok(sender_id.as_str())
                {
                    continue;
                }
                let (Some(sent), Some(received)) = (
                    fields.get("content").and_then(Value::as_array),
                    copy.fields.get("content").and_then(Value::as_array),
                ) else {
                    continue;
                };
                // Chunk boundaries can differ between endpoint views. Compare
                // the text actually displayed rather than assuming one view's
                // uncorroborated or stale payload is the delivered message.
                let text = |blocks: &'a [Value]| {
                    blocks
                        .iter()
                        .filter(|block| block["type"] == "text")
                        .filter_map(|block| block["text"].as_str())
                        .flat_map(str::chars)
                };
                if !text(sent).eq(text(received)) {
                    continue;
                }
                rows.push(SiblingCommunication {
                    sender,
                    recipient,
                    sender_id,
                    recipient_id,
                    sender_title: source.announcement.get("title").and_then(Value::as_str),
                    recipient_title: target.announcement.get("title").and_then(Value::as_str),
                    content: received,
                    history: message.message_in_history || copy.message_in_history,
                });
            }
        }
        rows.sort_unstable_by(|a, b| {
            (a.sender, a.sender_id, a.recipient, a.recipient_id).cmp(&(
                b.sender,
                b.sender_id,
                b.recipient,
                b.recipient_id,
            ))
        });
        rows
    }

    /// Call on the matched resume response, or on loss of that connection.
    /// Returns the number of missing markers on success (a protocol violation).
    /// A marker confirms history selection, not successful activation.
    pub fn finish_replay(&mut self, success: bool) -> usize {
        self.replay_in_flight = false;
        let mut missing = 0;
        for session in self.sessions.values_mut() {
            if session.replay == Replay::Pending {
                session.replay = if success {
                    missing += 1;
                    Replay::ConfirmedWithoutMarker
                } else {
                    Replay::Truncated
                };
            }
        }
        missing
    }

    /// Apply `session/update` params (not a JSON-RPC envelope). `Live` is a
    /// routing classification, not a turn-completion signal: e.g. a resume
    /// snapshot can carry the stop reason of work already finished.
    pub fn apply(&mut self, params: &Value) -> Result<Applied, Invalid> {
        let params = object(params)?;
        validate(params, &[("_meta", Value::is_object)])?;
        let id = string(params, "sessionId")?;
        let update = object(params.get("update").ok_or(Invalid::Shape)?)?;
        let tag = string(update, "sessionUpdate")?;
        validate(update, &[("_meta", Value::is_object)])?;
        if tag == "session_message"
            && let Err(err) = self.validate_message_owner(id, update)
        {
            // A rejected binding cannot vouch for text buffered before its
            // endpoints were known. Require a fresh snapshot for that text,
            // but don't disturb an already identified delivery.
            if err == Invalid::Ownership
                && let Ok(message_id) = string(update, "messageId")
                && let Some(staged) = self.sessions.get_mut(id).and_then(|s| {
                    s.entities
                        .get_mut(&(EntityKind::SessionMessage, message_id.to_owned()))
                })
                && (string(&staged.fields, "senderSessionId").is_err()
                    || string(&staged.fields, "recipientSessionId").is_err())
            {
                staged.message_binding_stale = true;
            }
            return Err(err);
        }
        self.sequence = self.sequence.saturating_add(1);
        let sequence = self.sequence;
        let session = self.sessions.get_mut(id).ok_or(Invalid::UnknownSession)?;
        if session.replay == Replay::Truncated {
            return Ok(Applied::Ignored);
        }
        let history = session.replay == Replay::Pending;
        let rebound = if tag == "session_message" {
            let message_id = string(update, "messageId")?;
            session
                .entities
                .get(&(EntityKind::SessionMessage, message_id.to_owned()))
                .is_some_and(|entity| {
                    [
                        "senderSessionId",
                        "recipientSessionId",
                        "senderMessageId",
                        "recipientMessageId",
                    ]
                    .iter()
                    .any(|key| {
                        entity.fields.get(*key).is_some_and(|old| {
                            old.is_string() && update.get(*key).is_some_and(|new| old != new)
                        })
                    })
                })
        } else {
            false
        };
        match tag {
            "replay_complete" => {
                if !history {
                    return Err(Invalid::UnexpectedMarker);
                }
                session.replay = Replay::Marked;
                return Ok(Applied::ReplayMarker);
            }
            "state_update" => {
                state(update)?;
                if history {
                    return Ok(Applied::Ignored);
                }
                let mut snapshot = update.clone();
                snapshot.remove("sessionUpdate");
                session.state = Some(Value::Object(snapshot));
            }
            "subagent_update" => self.announce(id, update, history, sequence)?,
            "plan_update" => {
                let plan = object(update.get("plan").ok_or(Invalid::Shape)?)?;
                let plan_id = string(plan, "planId")?;
                match string(plan, "type")? {
                    "items" if !plan.get("entries").is_some_and(Value::is_array) => {
                        return Err(Invalid::Shape);
                    }
                    "markdown" => {
                        string(plan, "content")?;
                    }
                    _ => {}
                }
                session.entity(EntityKind::Plan, plan_id).fields = plan.clone();
            }
            "plan_removed" => {
                let key = (EntityKind::Plan, string(update, "planId")?.to_owned());
                session.entities.remove(&key);
                session.order.retain(|entry| entry != &key);
            }
            // The session driver owns these live reports; do not project them
            // into replay or synthesize absent configuration/usage/notices.
            "available_commands_update"
            | "config_option_update"
            | "current_mode_update"
            | "session_info_update"
            | "usage_update"
            | "notice" => {
                return Ok(if history {
                    Applied::Ignored
                } else {
                    Applied::Live
                });
            }
            _ => {
                let Some((kind, key, chunk)) = entity_tag(tag) else {
                    return Ok(Applied::Ignored);
                };
                let entity_id = string(update, key)?;
                // The same session-local message ID cannot switch message kinds.
                let message_kinds = [
                    EntityKind::UserMessage,
                    EntityKind::AgentMessage,
                    EntityKind::Thought,
                    EntityKind::SessionMessage,
                ];
                if message_kinds.contains(&kind)
                    && message_kinds.iter().any(|other| {
                        *other != kind
                            && session
                                .entities
                                .contains_key(&(*other, entity_id.to_owned()))
                    })
                {
                    return Err(Invalid::Shape);
                }
                if kind == EntityKind::Terminal {
                    let bytes = if chunk {
                        Some(decode(string(update, "data")?)?)
                    } else {
                        validate(
                            update,
                            &[
                                ("command", Value::is_string),
                                ("cwd", Value::is_string),
                                ("exitStatus", Value::is_object),
                                ("size", Value::is_object),
                                ("capabilities", Value::is_object),
                            ],
                        )?;
                        update
                            .get("output")
                            .filter(|v| !v.is_null())
                            .map(|v| {
                                let output = object(v)?;
                                validate(output, &[("_meta", Value::is_object)])?;
                                decode(string(output, "data")?)
                            })
                            .transpose()?
                    };
                    let entity = session.entity(kind, entity_id);
                    if chunk {
                        entity
                            .terminal_bytes
                            .get_or_insert_with(Vec::new)
                            .extend(bytes.unwrap_or_default());
                    } else {
                        if update.contains_key("output") {
                            entity.terminal_bytes = bytes;
                            entity.fields.remove("outputMeta");
                            if let Some(meta) =
                                update["output"].get("_meta").filter(|v| !v.is_null())
                            {
                                entity.fields.insert("outputMeta".into(), meta.clone());
                            }
                        }
                        patch(
                            &mut entity.fields,
                            update,
                            &["command", "cwd", "exitStatus", "size", "capabilities"],
                        );
                    }
                } else if chunk {
                    let content = update.get("content").ok_or(Invalid::Shape)?;
                    content_item(kind, content)?;
                    let field = if kind == EntityKind::Compaction {
                        "summary"
                    } else {
                        "content"
                    };
                    let slot = session
                        .entity(kind, entity_id)
                        .fields
                        .entry(field)
                        .or_insert_with(|| Value::Array(Vec::new()));
                    slot.as_array_mut()
                        .expect("validated content array")
                        .push(content.clone());
                } else {
                    let field = if kind == EntityKind::Compaction {
                        "summary"
                    } else {
                        "content"
                    };
                    if let Some(items) = update.get(field).filter(|v| !v.is_null()) {
                        for item in items.as_array().ok_or(Invalid::Shape)? {
                            content_item(kind, item)?;
                        }
                    }
                    let fields: &[&str] = match kind {
                        EntityKind::Tool => {
                            validate(
                                update,
                                &[
                                    ("name", Value::is_string),
                                    ("title", Value::is_string),
                                    ("kind", Value::is_string),
                                    ("status", Value::is_string),
                                    ("locations", Value::is_array),
                                    ("capabilities", Value::is_object),
                                ],
                            )?;
                            &[
                                "name",
                                "title",
                                "kind",
                                "status",
                                "content",
                                "locations",
                                "rawInput",
                                "rawOutput",
                                "capabilities",
                            ]
                        }
                        EntityKind::SessionMessage => {
                            validate(
                                update,
                                &[
                                    ("senderSessionId", Value::is_string),
                                    ("recipientSessionId", Value::is_string),
                                    ("senderMessageId", Value::is_string),
                                    ("recipientMessageId", Value::is_string),
                                ],
                            )?;
                            &[
                                "content",
                                "senderSessionId",
                                "recipientSessionId",
                                "senderMessageId",
                                "recipientMessageId",
                            ]
                        }
                        EntityKind::Compaction => {
                            validate(
                                update,
                                &[("status", Value::is_string), ("error", Value::is_string)],
                            )?;
                            &["status", "summary", "error"]
                        }
                        _ => &["content"],
                    };
                    patch(&mut session.entity(kind, entity_id).fields, update, fields);
                }
            }
        }
        if matches!(tag, "session_message" | "session_message_chunk") {
            let message_id = string(update, "messageId")?;
            let entity = self
                .sessions
                .get_mut(id)
                .expect("known session")
                .entities
                .get_mut(&(EntityKind::SessionMessage, message_id.to_owned()))
                .expect("applied session message");
            entity.message_first_seen.get_or_insert(sequence);
            entity.message_in_history |= history;
            entity.message_binding_stale |= rebound;
            if tag == "session_message" && update.contains_key("content") {
                // A replacement (including null, which clears old chunks) is
                // new evidence for the current endpoint/link binding.
                entity.message_binding_stale = false;
            }
        }
        Ok(if history {
            Applied::History
        } else {
            Applied::Live
        })
    }

    fn validate_message_owner(&self, owner: &str, update: &Fields) -> Result<(), Invalid> {
        validate(
            update,
            &[
                ("senderSessionId", Value::is_string),
                ("recipientSessionId", Value::is_string),
                ("senderMessageId", Value::is_string),
                ("recipientMessageId", Value::is_string),
            ],
        )?;
        let session = self.sessions.get(owner).ok_or(Invalid::UnknownSession)?;
        let Some(parent) = session.parent.as_deref() else {
            // Root-to-child messages have historically been accepted before
            // announcement; their existing projection remains unchanged.
            return Ok(());
        };
        let id = string(update, "messageId")?;
        let previous = session
            .entities
            .get(&(EntityKind::SessionMessage, id.to_owned()));
        let value = |key: &str| {
            update
                .get(key)
                .or_else(|| previous.and_then(|e| e.fields.get(key)))
                .and_then(Value::as_str)
        };
        let sender = value("senderSessionId");
        let recipient = value("recipientSessionId");
        for endpoint in [sender, recipient].into_iter().flatten() {
            if endpoint != owner
                && endpoint != parent
                && self.session(endpoint).and_then(|s| s.parent.as_deref()) != Some(parent)
            {
                return Err(Invalid::Ownership);
            }
        }
        if let (Some(sender), Some(recipient)) = (sender, recipient)
            && (sender == recipient || (sender != owner && recipient != owner))
        {
            return Err(Invalid::Ownership);
        }
        Ok(())
    }

    fn announce(
        &mut self,
        parent: &str,
        update: &Fields,
        history: bool,
        sequence: u64,
    ) -> Result<(), Invalid> {
        let id = string(update, "sessionId")?;
        // An existing root cannot become a child; an existing child cannot be
        // reparented. Because parents must already exist, this also bars cycles.
        if id == parent
            || self
                .sessions
                .get(id)
                .is_some_and(|s| s.parent.as_deref() != Some(parent))
        {
            return Err(Invalid::Ownership);
        }
        validate(
            update,
            &[
                ("title", Value::is_string),
                ("description", Value::is_string),
                ("cwd", Value::is_string),
                ("capabilities", Value::is_object),
            ],
        )?;
        if let Some(dirs) = update.get("additionalDirectories").filter(|v| !v.is_null()) {
            if !dirs
                .as_array()
                .is_some_and(|a| a.iter().all(Value::is_string))
            {
                return Err(Invalid::Shape);
            }
        }
        let mirror = update.get("state");
        if let Some(snapshot) = mirror.filter(|v| !v.is_null()) {
            state(object(snapshot)?)?;
        }
        let child = self
            .sessions
            .entry(id.to_owned())
            .or_insert_with(|| Session {
                parent: Some(parent.to_owned()),
                announced_at: sequence,
                replay: if self.replay_in_flight {
                    Replay::Pending
                } else {
                    Replay::NotRequested
                },
                ..Session::default()
            });
        patch(
            &mut child.announcement,
            update,
            &["title", "description", "cwd", "additionalDirectories"],
        );
        if !history {
            // Avoid applying top-level metadata twice.
            patch_field(&mut child.announcement, update, "capabilities");
            if let Some(snapshot) = mirror {
                child.state = (!snapshot.is_null()).then(|| snapshot.clone());
            }
        }
        Ok(())
    }
}

impl Session {
    fn entity(&mut self, kind: EntityKind, id: &str) -> &mut Entity {
        let key = (kind, id.to_owned());
        self.entities.entry(key.clone()).or_insert_with(|| {
            self.order.push(key);
            Entity::default()
        })
    }
}

fn entity_tag(tag: &str) -> Option<(EntityKind, &'static str, bool)> {
    use EntityKind::*;
    Some(match tag {
        "user_message" => (UserMessage, "messageId", false),
        "user_message_chunk" => (UserMessage, "messageId", true),
        "agent_message" => (AgentMessage, "messageId", false),
        "agent_message_chunk" => (AgentMessage, "messageId", true),
        "agent_thought" => (Thought, "messageId", false),
        "agent_thought_chunk" => (Thought, "messageId", true),
        "session_message" => (SessionMessage, "messageId", false),
        "session_message_chunk" => (SessionMessage, "messageId", true),
        "tool_call_update" => (Tool, "toolCallId", false),
        "tool_call_content_chunk" => (Tool, "toolCallId", true),
        "terminal_update" => (Terminal, "terminalId", false),
        "terminal_output_chunk" => (Terminal, "terminalId", true),
        "compaction_update" => (Compaction, "compactionId", false),
        "compaction_summary_chunk" => (Compaction, "compactionId", true),
        _ => return None,
    })
}

fn object(value: &Value) -> Result<&Fields, Invalid> {
    value.as_object().ok_or(Invalid::Shape)
}

fn string<'a>(fields: &'a Fields, key: &str) -> Result<&'a str, Invalid> {
    fields
        .get(key)
        .and_then(Value::as_str)
        .ok_or(Invalid::Shape)
}

fn validate(fields: &Fields, columns: &[(&str, fn(&Value) -> bool)]) -> Result<(), Invalid> {
    if columns
        .iter()
        .any(|(key, check)| fields.get(*key).is_some_and(|v| !v.is_null() && !check(v)))
    {
        return Err(Invalid::Shape);
    }
    Ok(())
}

fn state(fields: &Fields) -> Result<(), Invalid> {
    string(fields, "state")?;
    validate(
        fields,
        &[
            ("stopReason", Value::is_string),
            ("_meta", Value::is_object),
        ],
    )?;
    if let Some(background) = fields.get("background").filter(|v| !v.is_null()) {
        for item in background.as_array().ok_or(Invalid::Shape)? {
            let item = object(item)?;
            let key = match string(item, "type")? {
                "tool_call" => "toolCallId",
                "terminal" => "terminalId",
                "subagent" => "sessionId",
                _ => continue,
            };
            string(item, key)?;
        }
    }
    Ok(())
}

fn content_item(kind: EntityKind, item: &Value) -> Result<(), Invalid> {
    let item = object(item)?;
    match (kind, string(item, "type")?) {
        (EntityKind::Tool, "content") => content_item(
            EntityKind::AgentMessage,
            item.get("content").ok_or(Invalid::Shape)?,
        )?,
        (EntityKind::Tool, "diff") if !item.get("changes").is_some_and(Value::is_array) => {
            return Err(Invalid::Shape);
        }
        (EntityKind::Tool, "terminal") => {
            string(item, "terminalId")?;
        }
        (EntityKind::Tool, "session") => {
            string(item, "sessionId")?;
        }
        (_, "text") => {
            string(item, "text")?;
        }
        _ => {} // Preserve future variants and opaque nested payloads.
    }
    Ok(())
}

fn decode(data: &str) -> Result<Vec<u8>, Invalid> {
    STANDARD.decode(data).map_err(|_| Invalid::Shape)
}

fn patch_field(target: &mut Fields, update: &Fields, key: &str) {
    match update.get(key) {
        None => {}
        Some(Value::Null) => {
            target.remove(key);
        }
        Some(value) => {
            target.insert(key.into(), value.clone());
        }
    }
}

fn patch(target: &mut Fields, update: &Fields, keys: &[&str]) {
    for key in keys {
        patch_field(target, update, key);
    }
    if let Some(Value::Object(delta)) = update.get("_meta") {
        let metadata = target
            .entry("_meta")
            .or_insert_with(|| Value::Object(Fields::new()));
        let metadata = metadata.as_object_mut().expect("validated metadata object");
        for key in delta.keys() {
            patch_field(metadata, delta, key);
        }
    } else if update.get("_meta") == Some(&Value::Null) {
        target.remove("_meta");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn send(r: &mut Reducer, id: &str, update: Value) -> Result<Applied, Invalid> {
        r.apply(&json!({"sessionId": id, "update": update}))
    }

    fn mark(r: &mut Reducer, id: &str) -> Result<Applied, Invalid> {
        send(r, id, json!({"sessionUpdate": "replay_complete"}))
    }

    fn entity<'a>(r: &'a Reducer, session: &str, kind: EntityKind, id: &str) -> &'a Entity {
        &r.session(session).unwrap().entities[&(kind, id.into())]
    }

    // Codegraff publishes one session-local copy per endpoint. Neither copy
    // belongs to the root when the source and consumer are sibling workers.
    fn announce_child(r: &mut Reducer, root: &str, child: &str, title: &str) {
        send(
            r,
            root,
            json!({"sessionUpdate":"subagent_update", "sessionId":child, "title":title}),
        )
        .unwrap();
    }

    fn sibling_copy(
        source: &str,
        consumer: &str,
        source_id: &str,
        consumer_id: &str,
        source_copy: bool,
        content: &str,
    ) -> Value {
        let mut frame = json!({
            "sessionUpdate":"session_message",
            "messageId":if source_copy { source_id } else { consumer_id },
            "senderSessionId":source,
            "recipientSessionId":consumer,
            "content":[{"type":"text", "text":content}],
        });
        if source_copy {
            frame["recipientMessageId"] = json!(consumer_id);
        } else {
            frame["senderMessageId"] = json!(source_id);
        }
        frame
    }

    fn sibling_reducer(root: &str, replay: bool) -> Reducer {
        let mut r = Reducer::new(root.into(), replay);
        announce_child(&mut r, root, "source", "Source worker");
        announce_child(&mut r, root, "consumer", "Consumer worker");
        r
    }

    // It is also safe to reject an unowned observation at apply time.
    fn send_unowned(r: &mut Reducer, owner: &str, update: Value) {
        let result = send(r, owner, update);
        assert!(
            matches!(
                result,
                Ok(Applied::Live | Applied::Ignored)
                    | Err(Invalid::Ownership | Invalid::UnknownSession)
            ),
            "unexpected result: {result:?}"
        );
    }

    // A sibling handoff is not sent by or received by the parent. The
    // existing one-child AgentCommunication chip would make that false claim
    // and cannot name both endpoints, so use an unlinked, generic tool row.
    // Endpoint labels must be in the call itself: doc folding drops results.
    fn assert_sibling_row(
        events: &[harness_proto::AgentEvent],
        source: &str,
        consumer: &str,
        content: &str,
    ) -> String {
        use harness_proto::{AgentEvent, ToolCall};
        assert_eq!(events.len(), 2, "one call/result pair: {events:?}");
        let (id, label) = match &events[0] {
            AgentEvent::ToolCall {
                id,
                call: call @ ToolCall::Unknown { name, input: None },
            } if !call.is_subagent_spawn() => (id, name),
            event => panic!("expected an unlinked generic communication row, got {event:?}"),
        };
        let output = match &events[1] {
            AgentEvent::ToolResult {
                id: result_id,
                is_error: false,
                output: Some(output),
                diff: None,
            } if result_id == id => output,
            event => panic!("expected its successful result, got {event:?}"),
        };
        let from = label.find(source).expect("show the source in the call");
        let to = label.find(consumer).expect("show the consumer in the call");
        assert!(
            from < to,
            "show endpoints in their actual direction: {label:?}"
        );
        assert!(
            label[from + source.len()..to].contains('→'),
            "show the handoff direction: {label:?}"
        );
        // The result carries the field in the local journal; it is not
        // doc-visible because the ordinary tool-result fold strips outputs.
        assert!(
            output.contains(content),
            "preserve the delivered field locally"
        );
        id.clone()
    }

    fn check_sibling_handoff_order(source_first: bool) {
        use super::super::display::Display;
        let content = r#"{"ticket":"R7:abc-1"}"#;
        let mut r = sibling_reducer("root", false);
        let mut display = Display::default();
        let mut events = Vec::new();
        for source_copy in [source_first, !source_first, source_first, !source_first] {
            let owner = if source_copy { "source" } else { "consumer" };
            let update = sibling_copy("source", "consumer", "out-1", "in-1", source_copy, content);
            assert_eq!(send(&mut r, owner, update), Ok(Applied::Live));
            events.extend(display.communications(&r, "root", false));
        }
        assert_sibling_row(&events, "Source worker", "Consumer worker", content);
    }

    #[test]
    fn sibling_handoff_source_copy_first_renders_once() {
        check_sibling_handoff_order(true);
    }

    #[test]
    fn sibling_handoff_consumer_copy_first_renders_once() {
        check_sibling_handoff_order(false);
    }

    #[test]
    fn sibling_handoff_replay_and_root_scoped_ids_do_not_republish_or_collide() {
        use super::super::display::Display;
        let content = r#"{"ticket":"replayed"}"#;
        let mut r = sibling_reducer("root-a", true);
        for source_copy in [true, false] {
            let owner = if source_copy { "source" } else { "consumer" };
            assert_eq!(
                send(
                    &mut r,
                    owner,
                    sibling_copy("source", "consumer", "out-1", "in-1", source_copy, content)
                ),
                Ok(Applied::History)
            );
        }
        let mut display = Display::default();
        assert!(display.communications(&r, "root-a", true).is_empty());
        for owner in ["root-a", "source", "consumer"] {
            assert_eq!(mark(&mut r, owner), Ok(Applied::ReplayMarker));
        }
        assert_eq!(r.finish_replay(true), 0);
        for source_copy in [false, true] {
            let owner = if source_copy { "source" } else { "consumer" };
            send(
                &mut r,
                owner,
                sibling_copy("source", "consumer", "out-1", "in-1", source_copy, content),
            )
            .unwrap();
            assert!(display.communications(&r, "root-a", false).is_empty());
        }
        let live_content = r#"{"ticket":"live"}"#;
        let mut live = Vec::new();
        for source_copy in [true, false] {
            let owner = if source_copy { "source" } else { "consumer" };
            send(
                &mut r,
                owner,
                sibling_copy(
                    "source",
                    "consumer",
                    "out-2",
                    "in-2",
                    source_copy,
                    live_content,
                ),
            )
            .unwrap();
            live.extend(display.communications(&r, "root-a", false));
        }
        let first_id = assert_sibling_row(&live, "Source worker", "Consumer worker", live_content);

        // The same local session and message IDs are legal in another root.
        let other_content = r#"{"ticket":"other-root"}"#;
        let mut other = sibling_reducer("root-b", false);
        let mut second = Vec::new();
        for source_copy in [false, true] {
            let owner = if source_copy { "source" } else { "consumer" };
            send(
                &mut other,
                owner,
                sibling_copy(
                    "source",
                    "consumer",
                    "out-2",
                    "in-2",
                    source_copy,
                    other_content,
                ),
            )
            .unwrap();
            second.extend(display.communications(&other, "root-b", false));
        }
        let second_id =
            assert_sibling_row(&second, "Source worker", "Consumer worker", other_content);
        assert_ne!(first_id, second_id, "row IDs must include the root");
        assert!(display.communications(&r, "root-a", false).is_empty());
    }

    #[test]
    fn sibling_handoff_ids_are_scoped_to_each_endpoint_session() {
        use super::super::display::Display;
        let mut r = sibling_reducer("root", false);
        announce_child(&mut r, "root", "source-2", "Second source");
        announce_child(&mut r, "root", "consumer-2", "Second consumer");
        let mut display = Display::default();
        let mut events = Vec::new();
        // The two sender and recipient IDs deliberately collide across
        // different sessions. Both pairs must survive as different rows.
        for (source, consumer, content) in [
            ("source", "consumer", r#"{"ticket":"first"}"#),
            ("source-2", "consumer-2", r#"{"ticket":"second"}"#),
        ] {
            for source_copy in [true, false, true, false] {
                let owner = if source_copy { source } else { consumer };
                send(
                    &mut r,
                    owner,
                    sibling_copy(
                        source,
                        consumer,
                        "local-out",
                        "local-in",
                        source_copy,
                        content,
                    ),
                )
                .unwrap();
                events.extend(display.communications(&r, "root", false));
            }
        }
        assert_eq!(
            events.len(),
            4,
            "two distinct call/result pairs: {events:?}"
        );
        let first = assert_sibling_row(
            &events[0..2],
            "Source worker",
            "Consumer worker",
            r#"{"ticket":"first"}"#,
        );
        let second = assert_sibling_row(
            &events[2..4],
            "Second source",
            "Second consumer",
            r#"{"ticket":"second"}"#,
        );
        assert_ne!(
            first, second,
            "session-local IDs must not collapse sibling pairs"
        );
    }

    #[test]
    fn sibling_handoff_rejects_unowned_or_non_sibling_endpoints() {
        use super::super::display::Display;
        let mut r = sibling_reducer("root", false);
        announce_child(&mut r, "root", "other", "Other worker");
        announce_child(&mut r, "other", "nested", "Nested worker");
        let mut display = Display::default();
        for (owner, source, consumer, source_copy, secret) in [
            ("source", "source", "foreign", true, "unknown destination"),
            ("consumer", "foreign", "consumer", false, "unknown source"),
            ("source", "source", "nested", true, "different parent"),
            ("nested", "source", "nested", false, "nested copy"),
            ("other", "source", "consumer", true, "unrelated owner"),
        ] {
            send_unowned(
                &mut r,
                owner,
                sibling_copy(source, consumer, "out", "in", source_copy, secret),
            );
            assert!(
                display.communications(&r, "root", false).is_empty(),
                "leaked {secret}"
            );
        }
        assert_eq!(
            send(
                &mut r,
                "foreign",
                sibling_copy("foreign", "consumer", "out", "in", true, "foreign root")
            ),
            Err(Invalid::UnknownSession)
        );
        assert!(display.communications(&r, "root", false).is_empty());

        // A separately owned endpoint is no more trusted on its own root:
        // its peer from the first root is unknown there as well.
        let mut foreign = Reducer::new("foreign-root".into(), false);
        announce_child(&mut foreign, "foreign-root", "foreign", "Foreign worker");
        send_unowned(
            &mut foreign,
            "foreign",
            sibling_copy("foreign", "consumer", "out", "in", true, "cross-root body"),
        );
        assert!(
            display
                .communications(&foreign, "foreign-root", false)
                .is_empty()
        );

        // A later local announcement with the same ID must not retroactively
        // authorize a message that arrived with an unknown destination.
        let mut delayed = sibling_reducer("delayed-root", false);
        send_unowned(
            &mut delayed,
            "source",
            sibling_copy("source", "late", "out", "in", true, "pre-announcement body"),
        );
        assert!(
            display
                .communications(&delayed, "delayed-root", false)
                .is_empty()
        );
        announce_child(&mut delayed, "delayed-root", "late", "Late worker");
        assert!(
            display
                .communications(&delayed, "delayed-root", false)
                .is_empty()
        );
    }

    #[test]
    fn sibling_handoff_unowned_observations_do_not_suppress_a_valid_pair() {
        use super::super::display::Display;
        let mut r = sibling_reducer("root", false);
        announce_child(&mut r, "root", "other", "Other worker");
        let mut display = Display::default();
        // Same session-local message IDs, but an unrelated observer: these
        // cannot reserve either endpoint's eventual communication row.
        send_unowned(
            &mut r,
            "other",
            sibling_copy("source", "consumer", "out", "in", true, "forged"),
        );
        assert!(display.communications(&r, "root", false).is_empty());
        let content = r#"{"ticket":"allowed"}"#;
        let mut events = Vec::new();
        for source_copy in [true, false] {
            let owner = if source_copy { "source" } else { "consumer" };
            send(
                &mut r,
                owner,
                sibling_copy("source", "consumer", "out", "in", source_copy, content),
            )
            .unwrap();
            events.extend(display.communications(&r, "root", false));
        }
        assert_sibling_row(&events, "Source worker", "Consumer worker", content);
    }

    #[test]
    fn sibling_handoff_requires_matching_reciprocal_links_and_content() {
        use super::super::display::Display;
        let mut r = sibling_reducer("root", false);
        let mut display = Display::default();
        let content = "delivered";
        send(
            &mut r,
            "source",
            sibling_copy("source", "consumer", "out", "in", true, content),
        )
        .unwrap();
        let mut incoming = sibling_copy("source", "consumer", "out", "in", false, content);
        incoming["senderMessageId"] = json!("stale-out");
        send(&mut r, "consumer", incoming.clone()).unwrap();
        assert!(display.communications(&r, "root", false).is_empty());
        incoming["senderMessageId"] = json!("out");
        incoming["content"] = json!([{"type":"text", "text":"different payload"}]);
        send(&mut r, "consumer", incoming.clone()).unwrap();
        assert!(display.communications(&r, "root", false).is_empty());
        incoming["content"] = json!([{"type":"text", "text":content}]);
        send(&mut r, "consumer", incoming).unwrap();
        assert_sibling_row(
            &display.communications(&r, "root", false),
            "Source worker",
            "Consumer worker",
            content,
        );
    }

    #[test]
    fn sibling_handoff_rebinding_metadata_cannot_reuse_old_endpoint_content() {
        use super::super::display::Display;
        let mut r = sibling_reducer("root", false);
        announce_child(&mut r, "root", "other", "Other worker");
        send(
            &mut r,
            "source",
            sibling_copy("source", "other", "out", "old-in", true, "stale body"),
        )
        .unwrap();
        let mut rebound = sibling_copy("source", "consumer", "out", "new-in", true, "stale body");
        rebound.as_object_mut().unwrap().remove("content");
        send(&mut r, "source", rebound).unwrap();
        send(
            &mut r,
            "consumer",
            sibling_copy("source", "consumer", "out", "new-in", false, "stale body"),
        )
        .unwrap();
        let mut display = Display::default();
        assert!(display.communications(&r, "root", false).is_empty());
        for source_copy in [true, false] {
            let owner = if source_copy { "source" } else { "consumer" };
            send(
                &mut r,
                owner,
                sibling_copy(
                    "source",
                    "consumer",
                    "out",
                    "new-in",
                    source_copy,
                    "fresh body",
                ),
            )
            .unwrap();
        }
        assert_sibling_row(
            &display.communications(&r, "root", false),
            "Source worker",
            "Consumer worker",
            "fresh body",
        );
    }

    #[test]
    fn sibling_handoff_accepts_matching_text_across_different_chunk_boundaries() {
        use super::super::display::Display;
        let mut r = sibling_reducer("root", false);
        let mut display = Display::default();
        for text in ["delivered ", "message"] {
            send(&mut r, "source", json!({"sessionUpdate":"session_message_chunk", "messageId":"out", "content":{"type":"text", "text":text}})).unwrap();
        }
        let mut metadata =
            sibling_copy("source", "consumer", "out", "in", true, "delivered message");
        metadata.as_object_mut().unwrap().remove("content");
        send(&mut r, "source", metadata).unwrap();
        assert!(display.communications(&r, "root", false).is_empty());
        send(
            &mut r,
            "consumer",
            sibling_copy(
                "source",
                "consumer",
                "out",
                "in",
                false,
                "delivered message",
            ),
        )
        .unwrap();
        assert_sibling_row(
            &display.communications(&r, "root", false),
            "Source worker",
            "Consumer worker",
            "delivered message",
        );
    }

    #[test]
    fn sibling_handoff_foreign_endpoint_content_cannot_be_laundered() {
        use super::super::display::Display;
        let mut r = sibling_reducer("root", false);
        // A chunk that was staged without endpoint metadata must also wait
        // for a new content snapshot after an ownership check fails.
        send(&mut r, "source", json!({"sessionUpdate":"session_message_chunk", "messageId":"out", "content":{"type":"text", "text":"foreign secret"}})).unwrap();
        let forged = sibling_copy("foreign", "consumer", "out", "in", true, "foreign secret");
        assert_eq!(send(&mut r, "source", forged), Err(Invalid::Ownership));
        let mut partial = sibling_copy("source", "consumer", "out", "in", true, "foreign secret");
        partial.as_object_mut().unwrap().remove("content");
        send(&mut r, "source", partial).unwrap();
        send(
            &mut r,
            "consumer",
            sibling_copy("source", "consumer", "out", "in", false, "foreign secret"),
        )
        .unwrap();
        let mut display = Display::default();
        assert!(display.communications(&r, "root", false).is_empty());
        send(
            &mut r,
            "source",
            sibling_copy("source", "consumer", "out", "in", true, "foreign secret"),
        )
        .unwrap();
        assert_sibling_row(
            &display.communications(&r, "root", false),
            "Source worker",
            "Consumer worker",
            "foreign secret",
        );
    }

    #[test]
    fn sibling_handoff_preannouncement_chunks_cannot_be_laundered_by_late_metadata() {
        use super::super::display::Display;
        let mut r = Reducer::new("root".into(), false);
        announce_child(&mut r, "root", "source", "Source worker");
        send(&mut r, "source", json!({"sessionUpdate":"session_message_chunk", "messageId":"old", "content":{"type":"text", "text":"stale secret"}})).unwrap();
        announce_child(&mut r, "root", "consumer", "Consumer worker");
        let mut metadata = sibling_copy("source", "consumer", "old", "in", true, "stale secret");
        metadata.as_object_mut().unwrap().remove("content");
        send(&mut r, "source", metadata).unwrap();
        send(
            &mut r,
            "consumer",
            sibling_copy("source", "consumer", "old", "in", false, "stale secret"),
        )
        .unwrap();
        let mut display = Display::default();
        assert!(display.communications(&r, "root", false).is_empty());
        for source_copy in [true, false] {
            let owner = if source_copy { "source" } else { "consumer" };
            send(
                &mut r,
                owner,
                sibling_copy(
                    "source",
                    "consumer",
                    "new-out",
                    "new-in",
                    source_copy,
                    "fresh",
                ),
            )
            .unwrap();
        }
        assert_sibling_row(
            &display.communications(&r, "root", false),
            "Source worker",
            "Consumer worker",
            "fresh",
        );
    }

    #[test]
    fn sibling_handoff_incomplete_replay_never_becomes_a_live_row() {
        use super::super::display::Display;
        let mut r = sibling_reducer("root", true);
        send(
            &mut r,
            "source",
            sibling_copy("source", "consumer", "out", "in", true, "history"),
        )
        .unwrap();
        let mut display = Display::default();
        assert!(display.communications(&r, "root", true).is_empty());
        for owner in ["root", "source", "consumer"] {
            mark(&mut r, owner).unwrap();
        }
        assert_eq!(r.finish_replay(true), 0);
        send(
            &mut r,
            "consumer",
            sibling_copy("source", "consumer", "out", "in", false, "history"),
        )
        .unwrap();
        assert!(display.communications(&r, "root", false).is_empty());
    }

    #[test]
    fn sibling_handoff_reused_endpoint_ids_do_not_create_false_pairs() {
        use super::super::display::Display;
        let mut r = sibling_reducer("root", false);
        announce_child(&mut r, "root", "consumer-2", "Second consumer");
        let mut display = Display::default();
        for source_copy in [true, false] {
            let owner = if source_copy { "source" } else { "consumer" };
            send(
                &mut r,
                owner,
                sibling_copy("source", "consumer", "out", "in", source_copy, "first"),
            )
            .unwrap();
        }
        assert_sibling_row(
            &display.communications(&r, "root", false),
            "Source worker",
            "Consumer worker",
            "first",
        );
        for source_copy in [true, false] {
            let owner = if source_copy { "source" } else { "consumer-2" };
            send(
                &mut r,
                owner,
                sibling_copy(
                    "source",
                    "consumer-2",
                    "out",
                    "in",
                    source_copy,
                    "stale reuse",
                ),
            )
            .unwrap();
        }
        assert!(display.communications(&r, "root", false).is_empty());
        for source_copy in [true, false] {
            let owner = if source_copy { "source" } else { "consumer-2" };
            send(
                &mut r,
                owner,
                sibling_copy(
                    "source",
                    "consumer-2",
                    "new-out",
                    "in",
                    source_copy,
                    "fresh",
                ),
            )
            .unwrap();
        }
        assert_sibling_row(
            &display.communications(&r, "root", false),
            "Source worker",
            "Second consumer",
            "fresh",
        );
    }

    #[test]
    fn sibling_handoff_labels_and_payload_are_sanitized_bounded_and_unlinked() {
        use super::super::display::Display;
        use harness_proto::{AgentEvent, ToolCall};
        let mut r = Reducer::new("root".into(), false);
        announce_child(
            &mut r,
            "root",
            "source",
            &format!("Source\u{202e}\n\u{2028}→{}", "x".repeat(200)),
        );
        announce_child(&mut r, "root", "consumer", "Consumer\u{2066}\r");
        let body = format!("start\u{202e}\u{0007}{}", "z".repeat(9000));
        for source_copy in [true, false] {
            let owner = if source_copy { "source" } else { "consumer" };
            send(
                &mut r,
                owner,
                sibling_copy(
                    "source",
                    "consumer",
                    "secret-out-id",
                    "secret-in-id",
                    source_copy,
                    &body,
                ),
            )
            .unwrap();
        }
        let mut display = Display::default();
        let events = display.communications(&r, "root", false);
        assert_eq!(events.len(), 2);
        match (&events[0], &events[1]) {
            (
                AgentEvent::ToolCall {
                    id,
                    call: ToolCall::Unknown { name, input: None },
                },
                AgentEvent::ToolResult {
                    output: Some(text), ..
                },
            ) => {
                assert!(name.contains("Source") && name.contains("Consumer") && name.contains('→'));
                assert!(
                    name.chars().count() < 200
                        && !name.contains(['\n', '\r', '\u{2028}', '\u{202e}', '\u{2066}'])
                );
                assert_eq!(
                    name.matches('→').count(),
                    1,
                    "only the real direction is shown"
                );
                assert!(
                    text.starts_with("start")
                        && text.chars().count() <= 8192
                        && !text.contains(['\u{202e}', '\u{0007}'])
                );
                assert!(!id.contains("secret-out-id") && !id.contains("secret-in-id"));
            }
            _ => panic!("expected unlinked row and result: {events:?}"),
        }
    }

    #[test]
    fn replay_barriers_follow_the_reporting_session_not_the_root() {
        let mut r = Reducer::new("root".into(), true);
        assert_eq!(
            send(
                &mut r,
                "root",
                json!({"sessionUpdate":"subagent_update", "sessionId":"child", "state":{"state":"idle"}, "capabilities":{"cancel":{}}})
            ),
            Ok(Applied::History)
        );
        assert!(
            r.session("child")
                .unwrap()
                .announcement
                .get("capabilities")
                .is_none()
        );
        assert!(r.session("child").unwrap().state.is_none());
        assert_eq!(
            send(
                &mut r,
                "child",
                json!({"sessionUpdate":"state_update", "state":"idle"})
            ),
            Ok(Applied::Ignored)
        );
        assert_eq!(mark(&mut r, "child"), Ok(Applied::ReplayMarker));
        assert_eq!(
            send(
                &mut r,
                "child",
                json!({"sessionUpdate":"state_update", "state":"running"})
            ),
            Ok(Applied::Live)
        );
        assert_eq!(r.session("root").unwrap().replay, Replay::Pending);
        assert_eq!(mark(&mut r, "root"), Ok(Applied::ReplayMarker));
        assert_eq!(mark(&mut r, "root"), Err(Invalid::UnexpectedMarker));
        send(
            &mut r,
            "root",
            json!({"sessionUpdate":"subagent_update", "sessionId":"child", "state":null}),
        )
        .unwrap();
        assert!(r.session("child").unwrap().state.is_none());
        assert_eq!(r.finish_replay(true), 0);
        assert!(r.session("root").unwrap().state.is_none());
    }

    #[test]
    fn replay_loss_and_missing_markers_do_not_invent_state() {
        let mut r = Reducer::new("root".into(), true);
        mark(&mut r, "root").unwrap();
        send(
            &mut r,
            "root",
            json!({"sessionUpdate":"subagent_update", "sessionId":"child"}),
        )
        .unwrap();
        r.finish_replay(false);
        assert_eq!(r.session("root").unwrap().replay, Replay::Marked);
        assert_eq!(r.session("child").unwrap().replay, Replay::Truncated);
        assert_eq!(mark(&mut r, "child"), Ok(Applied::Ignored));
        let mut r = Reducer::new("root".into(), true);
        assert_eq!(r.finish_replay(true), 1);
        assert_eq!(
            r.session("root").unwrap().replay,
            Replay::ConfirmedWithoutMarker
        );
        assert!(r.session("root").unwrap().state.is_none());
    }

    #[test]
    fn ownership_requires_announcement_and_ids_are_session_local() {
        let mut r = Reducer::new("root".into(), false);
        send(&mut r, "root", json!({"sessionUpdate":"session_message", "messageId":"shared", "recipientSessionId":"child"})).unwrap();
        let tool = json!({"sessionUpdate":"tool_call_update", "toolCallId":"shared", "status":"completed"});
        assert_eq!(
            send(&mut r, "child", tool.clone()),
            Err(Invalid::UnknownSession)
        );
        send(
            &mut r,
            "root",
            json!({"sessionUpdate":"subagent_update", "sessionId":"child"}),
        )
        .unwrap();
        send(
            &mut r,
            "child",
            json!({"sessionUpdate":"subagent_update", "sessionId":"nested"}),
        )
        .unwrap();
        assert_eq!(
            send(
                &mut r,
                "root",
                json!({"sessionUpdate":"subagent_update", "sessionId":"nested"})
            ),
            Err(Invalid::Ownership)
        );
        assert_eq!(
            send(
                &mut r,
                "nested",
                json!({"sessionUpdate":"subagent_update", "sessionId":"root"})
            ),
            Err(Invalid::Ownership)
        );
        send(&mut r, "child", tool).unwrap();
        send(
            &mut r,
            "root",
            json!({"sessionUpdate":"tool_call_update", "toolCallId":"shared"}),
        )
        .unwrap();
        assert!(
            entity(&r, "root", EntityKind::Tool, "shared")
                .fields
                .get("status")
                .is_none()
        );
        assert_eq!(
            entity(&r, "child", EntityKind::Tool, "shared").fields["status"],
            "completed"
        );
    }

    #[test]
    fn interleaved_chunks_patch_by_id_and_malformed_updates_are_atomic() {
        let mut r = Reducer::new("root".into(), true);
        for (id, text) in [("a", "1"), ("b", "2"), ("a", "3")] {
            send(&mut r, "root", json!({"sessionUpdate":"agent_message_chunk", "messageId":id, "content":{"type":"text", "text":text}, "_meta":{"transient":true}})).unwrap();
        }
        mark(&mut r, "root").unwrap();
        fn a(r: &Reducer) -> &Entity {
            entity(r, "root", EntityKind::AgentMessage, "a")
        }
        assert_eq!(a(&r).fields["content"].as_array().unwrap().len(), 2);
        assert!(a(&r).fields.get("_meta").is_none());
        assert_eq!(
            send(
                &mut r,
                "root",
                json!({"sessionUpdate":"agent_message", "messageId":"a", "content":[{"type":"text"}], "_meta":{"bad":true}})
            ),
            Err(Invalid::Shape)
        );
        assert!(a(&r).fields.get("_meta").is_none());
        send(&mut r, "root", json!({"sessionUpdate":"agent_message", "messageId":"a", "content":null, "_meta":{"a":{"old":true},"b":2}})).unwrap();
        send(&mut r, "root", json!({"sessionUpdate":"agent_message", "messageId":"a", "_meta":{"a":{"new":true},"b":null}})).unwrap();
        assert_eq!(a(&r).fields["_meta"], json!({"a":{"new":true}}));
        assert!(a(&r).fields.get("content").is_none());
        send(&mut r, "root", json!({"sessionUpdate":"agent_message_chunk", "messageId":"a", "content":{"type":"text", "text":"4"}})).unwrap();
        assert_eq!(
            a(&r).fields["content"],
            json!([{"type":"text", "text":"4"}])
        );
        assert_eq!(
            r.session("root").unwrap().order,
            vec![
                (EntityKind::AgentMessage, "a".into()),
                (EntityKind::AgentMessage, "b".into())
            ]
        );
    }

    #[test]
    fn terminal_snapshots_replace_independently_decoded_chunks() {
        let mut r = Reducer::new("root".into(), false);
        fn terminal(r: &Reducer) -> &Entity {
            entity(r, "root", EntityKind::Terminal, "t")
        }
        for data in ["/w==", "YQ=="] {
            send(
                &mut r,
                "root",
                json!({"sessionUpdate":"terminal_output_chunk", "terminalId":"t", "data":data}),
            )
            .unwrap();
        }
        assert_eq!(
            terminal(&r).terminal_bytes.as_deref(),
            Some(&[255, b'a'][..])
        );
        send(
            &mut r,
            "root",
            json!({"sessionUpdate":"terminal_update", "terminalId":"t", "output":{"data":"Yg=="}}),
        )
        .unwrap();
        assert_eq!(
            send(
                &mut r,
                "root",
                json!({"sessionUpdate":"terminal_output_chunk", "terminalId":"t", "data":"not base64"})
            ),
            Err(Invalid::Shape)
        );
        assert_eq!(terminal(&r).terminal_bytes.as_deref(), Some(&b"b"[..]));
        send(
            &mut r,
            "root",
            json!({"sessionUpdate":"terminal_update", "terminalId":"t", "output":null}),
        )
        .unwrap();
        assert!(terminal(&r).terminal_bytes.is_none());
    }
}

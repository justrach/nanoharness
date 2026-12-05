//! An agent's proposal of an MCP server (`ProposeMcpServer`, behind the
//! `propose_mcp_server` tool on Harness's own tool server). The engine reads
//! the text with Settings' parser and preview (`mcp_servers::preview_add`),
//! raises a human-only question in the agent's own chat carrying the same
//! masked preview, and waits. Only the person's exact Add, answered in this
//! computer's app, writes it, through Settings' write (`mcp_servers::add`),
//! using the drafts read when the question was raised.
//!
//! `docs/test-plans/mcp-propose-tool.md` has the rules (P1 to P15, O6);
//! `protocol/desktop/mcp-propose.json` the words. Nothing here logs the
//! agent's text: it can hold secrets.

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use harness_proto::mcp_paste::{McpAddPreviewReply, McpServerScope, parse_mcp_paste};
use harness_proto::mcp_propose::{
    ADD_LABEL, CLOSES_BEFORE_PAUSE, DECLINE_LABEL, HEADER, McpProposalCard, McpProposalProblem,
    McpProposalReply, McpProposalServer, QUESTION_ID, REQUEST_PREFIX, WAIT_MS, answer_adds,
    clean_reason, codes, proposal_key, proposal_words, wait_ms, words,
};
use harness_proto::{HarnessId, UserInputQuestion};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use tokio::sync::{Notify, watch};

use crate::mcp_servers::PendingAdds;
use crate::sessions::SessionsEngine;
use crate::{EngineError, new_id};

/// After every call waiting on a proposal went away, how long it stays open
/// for the same call to come back (the tool server redials and resends its
/// call once when its connection drops) before it is closed.
pub const CALLER_GRACE: Duration = Duration::from_secs(3);

/// `ProposeMcpServer`'s params. Where it is saved comes from the chat, never
/// from the caller: `cwd`, `previewId` and `targetDeviceId` are unknown.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ProposeParams {
    pub chat_id: String,
    /// The tool call's id: a resent call with the same id joins the open
    /// proposal instead of asking twice.
    pub id: String,
    pub text: String,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub scope: Option<McpServerScope>,
    #[serde(default)]
    pub reason: Option<String>,
    /// Shortens the wait for the person (tests); never lengthens it.
    #[serde(default)]
    pub wait_ms: Option<u64>,
}

const FIELDS: [&str; 7] = ["chatId", "id", "text", "name", "scope", "reason", "waitMs"];

/// Reads the params. A refusal names the field or the shape, never serde's
/// words, which can quote a value (the text holds secrets).
pub fn params(params: serde_json::Value) -> Result<ProposeParams, String> {
    if let Some(obj) = params.as_object()
        && let Some(key) = obj.keys().find(|k| !FIELDS.contains(&k.as_str()))
    {
        let shown: String = key
            .chars()
            .take(64)
            .map(|c| if c.is_control() { '?' } else { c })
            .collect();
        return Err(format!("ProposeMcpServer: unknown field `{shown}`."));
    }
    let p: ProposeParams = serde_json::from_value(params).map_err(|_| shape())?;
    if p.id.is_empty() || p.id.chars().count() > 128 || p.id.chars().any(char::is_control) {
        return Err(shape());
    }
    Ok(p)
}

fn shape() -> String {
    r#"ProposeMcpServer takes { "chatId": string, "id": string, "text": string, "name"?: string, "scope"?: "project" | "user", "reason"?: string, "waitMs"?: number }."#
        .to_string()
}

/// Where a proposal from this chat is saved: the chat's working folder (its
/// project's, or the worktree its agent runs in, O6), and whether it has a
/// project at all.
pub struct Place {
    pub has_project: bool,
    /// The folder the chat's agent works in; its `.mcp.json` is the one
    /// graff reads.
    pub folder: Option<PathBuf>,
    /// That folder is a worktree other than the project's main folder.
    pub in_worktree: bool,
}

impl Place {
    /// From the chat's working folder and its project's folder.
    pub fn of(chat_cwd: Option<&str>, project_path: Option<&str>) -> Self {
        let project = project_path.map(PathBuf::from);
        let folder = chat_cwd.map(PathBuf::from).or_else(|| project.clone());
        let in_worktree = match (&folder, &project) {
            (Some(folder), Some(project)) => !same_folder(folder, project) && is_worktree(folder),
            _ => false,
        };
        Self {
            has_project: project.is_some(),
            folder,
            in_worktree,
        }
    }
}

fn same_folder(a: &Path, b: &Path) -> bool {
    a == b
        || matches!(
            (std::fs::canonicalize(a), std::fs::canonicalize(b)),
            (Ok(a), Ok(b)) if a == b
        )
}

/// A linked git worktree (its `.git` is a file pointing at the main
/// repository), or one of graff's own worktrees.
fn is_worktree(folder: &Path) -> bool {
    folder.join(".git").is_file()
        || harness_proto::graff_worktree::GraffWorktree::from_path(&folder.to_string_lossy())
            .is_some()
}

/// Every chat's open proposal and repeat rule. In memory, per engine: a
/// restart clears it (and closes any open proposal's question).
#[derive(Default)]
pub struct Proposals {
    chats: Mutex<HashMap<String, ChatProposals>>,
}

#[derive(Default)]
struct ChatProposals {
    open: Option<Arc<Open>>,
    /// Keys (`proposal_key`) of proposals that ended without an add.
    not_added: HashSet<String>,
    /// How many proposals ended in the person's no or a timeout since the
    /// person last wrote.
    ended: usize,
    /// The last few finished calls' outcomes, for their resends.
    finished: FinishedCalls,
}

/// A proposal waiting for the person.
struct Open {
    call_id: String,
    /// What the call asked ([`fingerprint`]): only the same call joins.
    fingerprint: String,
    callers: AtomicUsize,
    gone: Notify,
    outcome: watch::Sender<Option<McpProposalReply>>,
}

/// One call waiting on a proposal; the proposal closes once none is left.
struct Caller(Arc<Open>);

impl Caller {
    fn new(open: Arc<Open>) -> Self {
        open.callers.fetch_add(1, Ordering::SeqCst);
        Self(open)
    }

    async fn outcome(self) -> McpProposalReply {
        let mut rx = self.0.outcome.subscribe();
        loop {
            if let Some(reply) = rx.borrow_and_update().clone() {
                return reply;
            }
            if rx.changed().await.is_err() {
                return McpProposalReply::Withdrawn {
                    message: words::TURN_ENDED.into(),
                };
            }
        }
    }
}

impl Drop for Caller {
    fn drop(&mut self) {
        if self.0.callers.fetch_sub(1, Ordering::SeqCst) == 1 {
            self.0.gone.notify_one();
        }
    }
}

impl Proposals {
    fn with<T>(&self, chat_id: &str, f: impl FnOnce(&mut ChatProposals) -> T) -> T {
        let mut chats = self.chats.lock().unwrap_or_else(|e| e.into_inner());
        f(chats.entry(chat_id.to_string()).or_default())
    }

    /// The person sent or queued a message in `chat_id`: proposals not
    /// added there may be asked again, and a pause lifts.
    pub fn person_wrote(&self, chat_id: &str) {
        let mut chats = self.chats.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(chat) = chats.get_mut(chat_id) {
            chat.not_added.clear();
            chat.ended = 0;
        }
    }
}

/// What a call asked, all of it (text, name, scope, reason), hashed: a
/// call joins an open proposal, or hears a finished one's outcome, only
/// when its id and this match. Kept in memory only, never shown or logged
/// (it is derived from the text, which can hold secrets).
fn fingerprint(p: &ProposeParams) -> String {
    let scope = match p.scope {
        None => "",
        Some(McpServerScope::Project) => "project",
        Some(McpServerScope::User) => "user",
    };
    let mut hash = Sha256::new();
    for part in [
        Some(p.text.as_str()),
        p.name.as_deref(),
        Some(scope),
        p.reason.as_deref(),
    ] {
        match part {
            Some(part) => {
                hash.update([1u8]);
                hash.update((part.len() as u64).to_le_bytes());
                hash.update(part.as_bytes());
            }
            None => hash.update([0u8]),
        }
    }
    hash.finalize().iter().map(|b| format!("{b:02x}")).collect()
}

/// The parser's (or Settings' name-in-use) problem, in its own code and
/// words.
fn paste_problem(problem: harness_proto::mcp_paste::McpPasteError) -> McpProposalReply {
    let code = serde_json::to_value(problem.code)
        .ok()
        .and_then(|v| v.as_str().map(str::to_string))
        .unwrap_or_default();
    McpProposalReply::Refused {
        problem: McpProposalProblem {
            code,
            message: problem.message,
        },
    }
}

fn refused(code: &str, message: &str) -> McpProposalReply {
    McpProposalReply::Refused {
        problem: McpProposalProblem {
            code: code.into(),
            message: message.into(),
        },
    }
}

/// `ProposeMcpServer`: asks the person in `p.chat_id` and returns how it
/// ended. The chat has been checked to be this device's.
///
/// `agent` is the chat's run's agent. One Harness hands servers in its
/// frame (Grok, Devin, Hermes, Antigravity) saves for all projects unless
/// it asks for the project (mcp-agents B1): Harness hands those agents
/// only user-level servers, so a project save would never reach the agent
/// that asked. graff (and the test agent) are unchanged.
pub async fn propose(
    sessions: &SessionsEngine,
    graff_home: PathBuf,
    place: Place,
    agent: Option<HarnessId>,
    p: ProposeParams,
) -> Result<McpProposalReply, EngineError> {
    let state = sessions.mcp_proposals();
    let chat_id = p.chat_id.clone();
    let fingerprint = fingerprint(&p);

    // The same call resent (the tool server's retry) joins the open one, or
    // hears how it ended if the person already answered (BR-P3). A
    // different proposal under the same id is not that call (BR-P4).
    let (open, kept) = state.with(&chat_id, |c| {
        (
            c.open.clone(),
            c.finished.find(&p.id, &fingerprint, Instant::now()),
        )
    });
    if let Some(open) = &open
        && open.call_id == p.id
        && open.fingerprint == fingerprint
    {
        return Ok(Caller::new(open.clone()).outcome().await);
    }
    if let Some(reply) = kept {
        return Ok(reply);
    }
    if !sessions.turn_in_flight(&chat_id) {
        return Ok(refused(codes::NO_TURN, words::NO_TURN));
    }
    if open.is_some() {
        return Ok(refused(codes::PROPOSAL_OPEN, words::PROPOSAL_OPEN));
    }
    if state.with(&chat_id, |c| c.ended >= CLOSES_BEFORE_PAUSE) {
        return Ok(refused(codes::PAUSED_HERE, words::PAUSED_HERE));
    }
    let reason = match clean_reason(p.reason.as_deref()) {
        Ok(reason) => reason,
        Err(problem) => return Ok(McpProposalReply::Refused { problem }),
    };
    let handed_in_frame = agent.is_some_and(harness_proto::mcp_agents::hands_in_frame);
    let scope = p.scope.unwrap_or(if place.has_project && !handed_in_frame {
        McpServerScope::Project
    } else {
        McpServerScope::User
    });
    if scope == McpServerScope::Project && (!place.has_project || place.folder.is_none()) {
        return Ok(refused(codes::NEEDS_PROJECT, words::NEEDS_PROJECT));
    }
    let name = p.name.as_deref();
    let drafts = match parse_mcp_paste(&p.text, name) {
        Ok(drafts) => drafts,
        Err(problem) => {
            return Ok(paste_problem(problem));
        }
    };
    let key = proposal_key(&drafts);
    drop(drafts);
    if state.with(&chat_id, |c| c.not_added.contains(&key)) {
        return Ok(refused(codes::DECLINED_HERE, words::DECLINED_HERE));
    }

    // Settings' own preview, kept apart from Settings' pending adds so
    // Settings can't confirm it and its eviction can't drop it.
    let pending = PendingAdds::new();
    let preview = match crate::mcp_servers::preview_add(
        &graff_home,
        place.folder.as_deref(),
        &p.text,
        name,
        scope,
        &pending,
    )
    .await?
    {
        McpAddPreviewReply::Preview(preview) => preview,
        McpAddPreviewReply::Problem { problem } => {
            return Ok(paste_problem(problem));
        }
    };
    let card = McpProposalCard {
        scope,
        saved_to: preview.saved_to.clone(),
        servers: preview.servers.clone(),
        notes: preview.notes.clone(),
        reason,
        in_worktree: scope == McpServerScope::Project && place.in_worktree,
    };
    let question = UserInputQuestion {
        id: QUESTION_ID.into(),
        header: HEADER.into(),
        question: proposal_words(&card),
        options: vec![ADD_LABEL.into(), DECLINE_LABEL.into()],
        multi_select: false,
        prefill: None,
        multiline: false,
        requires_human_ui: true,
        mcp_proposal: Some(card),
    };
    let request_id = format!("{REQUEST_PREFIX}{}", new_id());

    // Claim the chat's one open slot, then raise the question.
    let (outcome, _) = watch::channel(None);
    let open = Arc::new(Open {
        call_id: p.id.clone(),
        fingerprint: fingerprint.clone(),
        callers: AtomicUsize::new(0),
        gone: Notify::new(),
        outcome,
    });
    let caller = Caller::new(open.clone());
    let claimed = state.with(&chat_id, |c| match &c.open {
        Some(other) if other.call_id == p.id && other.fingerprint == fingerprint => {
            Err(Some(other.clone()))
        }
        Some(_) => Err(None),
        None => {
            c.open = Some(open.clone());
            Ok(())
        }
    });
    match claimed {
        Ok(()) => {}
        Err(Some(other)) => {
            drop(caller);
            return Ok(Caller::new(other).outcome().await);
        }
        Err(None) => return Ok(refused(codes::PROPOSAL_OPEN, words::PROPOSAL_OPEN)),
    }
    let Some(question) = sessions.raise_engine_question(&chat_id, &request_id, vec![question])
    else {
        state.with(&chat_id, |c| {
            if c.open.as_ref().is_some_and(|o| Arc::ptr_eq(o, &open)) {
                c.open = None;
            }
        });
        return Ok(refused(codes::NO_TURN, words::NO_TURN));
    };

    let wait = Duration::from_millis(wait_ms(p.wait_ms, WAIT_MS));
    tokio::spawn(drive(
        sessions.clone(),
        graff_home,
        chat_id,
        request_id,
        key,
        preview.preview_id,
        pending,
        scope,
        preview.saved_to,
        question,
        open,
        wait,
        agent.zip(Some(place.folder)),
    ));
    Ok(caller.outcome().await)
}

/// Waits for the person (or the end of the wait, the turn, or every caller),
/// adds on an exact Add, closes the question, applies the repeat rule and
/// tells every caller.
#[allow(clippy::too_many_arguments)]
async fn drive(
    sessions: SessionsEngine,
    graff_home: PathBuf,
    chat_id: String,
    request_id: String,
    key: String,
    preview_id: String,
    pending: PendingAdds,
    scope: McpServerScope,
    saved_to: String,
    question: crate::sessions::EngineQuestion,
    open: Arc<Open>,
    wait: Duration,
    agent: Option<(HarnessId, Option<PathBuf>)>,
) {
    let mut question = question;
    let ended = tokio::select! {
        answers = &mut question.answers => Ended::Answers(answers.ok()),
        _ = tokio::time::sleep(wait) => Ended::TimedOut,
        _ = callers_gone(&open) => Ended::Gone,
    };
    let reply = match ended {
        Ended::TimedOut => {
            sessions.close_engine_question(&chat_id, &request_id);
            McpProposalReply::TimedOut
        }
        // Nobody is left to hear it: close it, as if withdrawn.
        Ended::Gone => {
            sessions.close_engine_question(&chat_id, &request_id);
            McpProposalReply::Withdrawn {
                message: words::TURN_ENDED.into(),
            }
        }
        Ended::Answers(Some(answers)) if !answers.is_empty() => {
            if answer_adds(&answers) {
                let added = crate::mcp_servers::add(&graff_home, &preview_id, &pending).await;
                if let Some(sets) = sessions.mcp_agents() {
                    sets.forget_states();
                }
                match added {
                    Ok(rows) => McpProposalReply::Added {
                        scope,
                        saved_to,
                        reach: match (agent, sessions.mcp_agents()) {
                            (Some((agent, folder)), Some(sets)) => {
                                sets.reach(agent, &rows, folder.as_deref()).await
                            }
                            _ => None,
                        },
                        servers: rows
                            .into_iter()
                            .map(|row| McpProposalServer {
                                name: row.name,
                                state: row.state,
                            })
                            .collect(),
                    },
                    Err(err) => McpProposalReply::Failed {
                        message: err.to_string(),
                    },
                }
            } else {
                McpProposalReply::Declined
            }
        }
        // The turn ended or was stopped under it (empty answers), or the
        // run went away.
        Ended::Answers(_) => {
            let message = if question.stopped() {
                words::STOPPED
            } else {
                words::TURN_ENDED
            };
            sessions.close_engine_question(&chat_id, &request_id);
            McpProposalReply::Withdrawn {
                message: message.into(),
            }
        }
    };
    // Answered too: the transcript shows it closed before the agent hears.
    sessions.close_engine_question(&chat_id, &request_id);
    // Only the person's no (Don't add, a dismissal) and a timeout count
    // against the server and toward the pause; a call that went away, a
    // stop or the turn ending don't (P7), nor does a yes.
    let counts = matches!(
        reply,
        McpProposalReply::Declined | McpProposalReply::TimedOut
    );
    // What the person (or the wait) decided is kept for the call's resend;
    // a withdrawal isn't: a resend after it is asked again (or refused).
    let kept = !matches!(reply, McpProposalReply::Withdrawn { .. });
    sessions.mcp_proposals().with(&chat_id, |c| {
        if c.open.as_ref().is_some_and(|o| Arc::ptr_eq(o, &open)) {
            c.open = None;
        }
        if counts {
            c.not_added.insert(key);
            c.ended += 1;
        }
        if kept {
            c.finished.record(
                &open.call_id,
                &open.fingerprint,
                reply.clone(),
                Instant::now(),
            );
        }
    });
    let _ = open.outcome.send(Some(reply));
}

/// How a proposal's wait ended.
enum Ended {
    /// The person's answers; empty or none when the turn ended or was
    /// stopped, or the run went away.
    Answers(Option<Vec<harness_proto::UserInputAnswer>>),
    TimedOut,
    /// Every call waiting on it went away.
    Gone,
}

/// Resolves once no call has waited on `open` for [`CALLER_GRACE`].
async fn callers_gone(open: &Open) {
    loop {
        if open.callers.load(Ordering::SeqCst) == 0 {
            tokio::time::sleep(CALLER_GRACE).await;
            if open.callers.load(Ordering::SeqCst) == 0 {
                return;
            }
        }
        open.gone.notified().await;
    }
}

/// How long a finished call's outcome is kept for its resend (BR-P3).
pub const FINISHED_KEEP: Duration = Duration::from_secs(60);
/// How many finished calls' outcomes a chat keeps (BR-P3).
pub const FINISHED_MAX: usize = 8;

/// The outcomes of a chat's last few finished calls, by call id and what the
/// call asked, so a resend that comes after the person answered hears that
/// answer (BR-P3). Bounded: at most [`FINISHED_MAX`], each for
/// [`FINISHED_KEEP`].
#[derive(Default)]
pub struct FinishedCalls {
    calls: VecDeque<Finished>,
}

struct Finished {
    call_id: String,
    fingerprint: String,
    at: Instant,
    reply: McpProposalReply,
}

impl FinishedCalls {
    /// Keeps `reply` for the call `call_id` that asked `fingerprint`.
    pub fn record(
        &mut self,
        call_id: &str,
        fingerprint: &str,
        reply: McpProposalReply,
        now: Instant,
    ) {
        self.forget_before(now);
        while self.calls.len() >= FINISHED_MAX {
            self.calls.pop_front();
        }
        self.calls.push_back(Finished {
            call_id: call_id.to_string(),
            fingerprint: fingerprint.to_string(),
            at: now,
            reply,
        });
    }

    /// The kept outcome of the same call (same id, same ask), if it is
    /// still kept at `now`.
    pub fn find(
        &mut self,
        call_id: &str,
        fingerprint: &str,
        now: Instant,
    ) -> Option<McpProposalReply> {
        self.forget_before(now);
        self.calls
            .iter()
            .find(|f| f.call_id == call_id && f.fingerprint == fingerprint)
            .map(|f| f.reply.clone())
    }

    /// Drops every outcome kept for `FINISHED_KEEP` or longer at `now`.
    fn forget_before(&mut self, now: Instant) {
        self.calls
            .retain(|f| now.saturating_duration_since(f.at) < FINISHED_KEEP);
    }
}

/// Whether `request_id` is an agent's MCP server proposal question.
pub fn is_proposal(request_id: &str) -> bool {
    request_id.starts_with(REQUEST_PREFIX)
}

/// The answer a dismissal of a proposal stands for: Don't add.
pub fn dismissal_answer() -> Vec<harness_proto::UserInputAnswer> {
    vec![harness_proto::UserInputAnswer {
        question_id: QUESTION_ID.into(),
        labels: vec![DECLINE_LABEL.into()],
    }]
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    fn added() -> McpProposalReply {
        McpProposalReply::Added {
            scope: McpServerScope::Project,
            saved_to: "/synthetic/fieldnotes/.mcp.json".into(),
            servers: Vec::new(),
            reach: None,
        }
    }

    /// BR-P3 (bounded in time): a finished call's outcome is there for its
    /// resend for `FINISHED_KEEP`, and gone from then on.
    #[test]
    fn a_finished_calls_outcome_is_kept_for_its_while_then_forgotten() {
        let t0 = Instant::now();
        let mut kept = FinishedCalls::default();
        kept.record("call-1", "fp-1", added(), t0);
        assert_eq!(kept.find("call-1", "fp-1", t0), Some(added()));
        assert_eq!(
            kept.find(
                "call-1",
                "fp-1",
                t0 + FINISHED_KEEP - Duration::from_millis(1)
            ),
            Some(added())
        );
        assert_eq!(kept.find("call-1", "fp-1", t0 + FINISHED_KEEP), None);
        assert_eq!(kept.find("call-1", "fp-1", t0), None, "forgotten for good");
    }

    /// BR-P4 for a finished call: another call, or a different proposal
    /// under the same id, learns nothing of it.
    #[test]
    fn only_the_same_call_hears_a_finished_calls_outcome() {
        let t0 = Instant::now();
        let mut kept = FinishedCalls::default();
        kept.record("call-1", "fp-1", McpProposalReply::Declined, t0);
        assert_eq!(kept.find("call-1", "fp-2", t0), None);
        assert_eq!(kept.find("call-2", "fp-1", t0), None);
        assert_eq!(
            kept.find("call-1", "fp-1", t0),
            Some(McpProposalReply::Declined)
        );
    }

    /// BR-P3 (bounded in count): only the last `FINISHED_MAX` are kept.
    #[test]
    fn only_the_last_few_finished_calls_are_kept() {
        let t0 = Instant::now();
        let mut kept = FinishedCalls::default();
        for i in 0..=FINISHED_MAX {
            kept.record(&format!("call-{i}"), "fp", added(), t0);
        }
        assert_eq!(kept.find("call-0", "fp", t0), None, "the oldest is gone");
        for i in 1..=FINISHED_MAX {
            assert_eq!(
                kept.find(&format!("call-{i}"), "fp", t0),
                Some(added()),
                "call-{i}"
            );
        }
    }
}

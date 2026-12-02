//! Computer use: the permission gate in front of nanocua.
//!
//! Every call an agent makes through Harness's `nanocua` MCP server
//! (`harness mcp computer`) asks here first (`ComputerUseRequest`). Seeing an
//! app (its tree, a picture of its window, which apps are open) and acting in
//! one (clicking, typing, opening) are different risks, so they are granted
//! separately, per chat and per app:
//!
//! - Acting always asks, unless the person chose "Always allow in <app>" for
//!   that app in this chat. Nothing is allowed by default.
//! - Seeing asks once per app in a chat ("Allow reading <app> in this chat").
//!   An app the person let the agent act in may also be read.
//! - The whole screen (the real pointer and keyboard, a picture of the whole
//!   display) and a call whose app isn't known ask every time, and can't be
//!   remembered.
//! - Off, or not macOS: every call is refused.
//!
//! The question is a human-only approval (`requires_human_ui`), so an agent
//! can't answer it with `respond_to_input`. Grants live in memory: a restart
//! starts from nothing. Which tool sees or acts is decided here from its name,
//! never from what the caller says.

use std::collections::{BTreeSet, HashMap};
use std::sync::Mutex;

use harness_proto::UserInputQuestion;
use serde::{Deserialize, Serialize};

/// The question's header in the chat.
pub const HEADER: &str = "Computer use";
pub const ALLOW_ONCE: &str = "Allow once";
pub const DENY: &str = "Deny";
/// How long a question waits for the person before the call is refused. Below
/// `harness mcp`'s 90 s call deadline, so the agent hears why.
pub const ANSWER_TIMEOUT_SECS: u64 = 85;
/// How long after its last action an agent still shows as using the Mac.
pub const ACTIVE_FOR_MS: u64 = 15_000;

pub const OFF: &str = "Computer use is off in Harness (Settings › MCP servers › Computer use). Tell the user once and carry on without it.";
pub const NOT_MACOS: &str = "Computer use is only available on macOS.";
pub const DENIED: &str = "The user denied this. Don't try it again unless they ask you to.";
pub const NO_ANSWER: &str = "The user didn't answer in time, so nothing was done. Ask them in your reply instead of retrying.";
pub const CANT_ASK: &str =
    "Harness couldn't ask the user (this chat has no live turn), so nothing was done.";

/// What a tool does to the Mac.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Level {
    /// Reads: `list_apps`, `get_ui_tree`, `screenshot`.
    See,
    /// Changes something: clicks, keys, text, scrolling, values, opening apps.
    Act,
}

/// nanocua's tools and what each does. Unknown names are refused.
pub fn level_of(tool: &str) -> Option<Level> {
    match tool {
        "list_apps" | "get_ui_tree" | "screenshot" => Some(Level::See),
        "click" | "type_text" | "press_key" | "scroll" | "move_mouse" | "set_value"
        | "open_app" => Some(Level::Act),
        _ => None,
    }
}

pub const UNKNOWN_TOOL: &str = "Not a computer-use tool.";

/// An app's name as grants hold it, or None for a blank one.
fn app_key(app: Option<&str>) -> Option<String> {
    app.map(str::trim)
        .filter(|a| !a.is_empty())
        .map(str::to_lowercase)
}

/// The app's name as the person sees it, or None for a blank one.
fn app_name(req: &Request) -> Option<&str> {
    req.app.as_deref().map(str::trim).filter(|a| !a.is_empty())
}

/// `text` on one line, cut to at most `max` characters, with an ellipsis when cut.
fn cut(text: &str, max: usize) -> String {
    let one_line: String = text
        .chars()
        .map(|c| if shown_as_space(c) { ' ' } else { c })
        .collect();
    if one_line.chars().count() <= max {
        return one_line;
    }
    let mut out: String = one_line.chars().take(max).collect();
    out.push('…');
    out
}

/// Characters that would break the question's line or reorder what it says:
/// controls, line and paragraph separators, and bidirectional marks,
/// embeddings, overrides and isolates.
fn shown_as_space(c: char) -> bool {
    c.is_control()
        || matches!(
            c,
            '\u{2028}'
                | '\u{2029}'
                | '\u{200E}'
                | '\u{200F}'
                | '\u{061C}'
                | '\u{202A}'..='\u{202E}'
                | '\u{2066}'..='\u{2069}'
                | '\u{FEFF}'
        )
}

/// One call, as `harness mcp computer` describes it.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Request {
    pub chat_id: String,
    pub tool: String,
    /// The app it targets, by name, when known.
    #[serde(default)]
    pub app: Option<String>,
    #[serde(default)]
    pub whole_screen: bool,
    /// What `type_text` types, `set_value` sets, or `press_key` presses, shown
    /// in the question.
    #[serde(default)]
    pub text: Option<String>,
}

/// What one chat has been allowed.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Grants {
    pub list_apps: bool,
    /// Apps it may read, lower-cased.
    pub see: BTreeSet<String>,
    /// Apps it may act in (and read), lower-cased.
    pub act: BTreeSet<String>,
}

/// The question to put to the person, and the option that remembers.
#[derive(Debug, Clone, PartialEq)]
pub struct Prompt {
    pub question: UserInputQuestion,
    /// The option that also remembers the grant, when one may be remembered.
    pub remember: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Decision {
    Allow,
    Ask(Prompt),
    Refuse(&'static str),
}

/// The reply to `ComputerUseRequest`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Verdict {
    pub allowed: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

impl Verdict {
    pub fn allow() -> Self {
        Self {
            allowed: true,
            message: None,
        }
    }
    pub fn refuse(message: &str) -> Self {
        Self {
            allowed: false,
            message: Some(message.to_owned()),
        }
    }
}

/// Whether the call may go ahead now, must ask, or is refused. `id` names the
/// question.
pub fn decide(enabled: bool, macos: bool, req: &Request, grants: &Grants, id: &str) -> Decision {
    if !macos {
        return Decision::Refuse(NOT_MACOS);
    }
    if !enabled {
        return Decision::Refuse(OFF);
    }
    let Some(level) = level_of(&req.tool) else {
        return Decision::Refuse(UNKNOWN_TOOL);
    };
    let key = app_key(req.app.as_deref());
    let allowed = !req.whole_screen
        && match (level, req.tool.as_str(), key.as_deref()) {
            (Level::See, "list_apps", _) => grants.list_apps,
            (Level::See, _, Some(app)) => grants.see.contains(app) || grants.act.contains(app),
            (Level::Act, _, Some(app)) => grants.act.contains(app),
            _ => false,
        };
    if allowed {
        return Decision::Allow;
    }
    // What may be remembered: never the whole screen or an app with no name.
    let remember = if req.whole_screen {
        None
    } else if req.tool == "list_apps" {
        Some("Allow in this chat".to_owned())
    } else {
        app_name(req).map(|app| match level {
            Level::See => format!("Allow reading {} in this chat", cut(app, 60)),
            Level::Act => format!("Always allow in {} in this chat", cut(app, 60)),
        })
    };
    let mut options = vec![ALLOW_ONCE.to_owned()];
    options.extend(remember.clone());
    options.push(DENY.to_owned());
    Decision::Ask(Prompt {
        question: UserInputQuestion {
            id: format!("permission:computer-use:{id}"),
            header: HEADER.into(),
            question: question_text(req),
            options,
            multi_select: false,
            prefill: None,
            multiline: false,
            requires_human_ui: true,
        },
        remember,
    })
}

/// The words of the question.
pub fn question_text(req: &Request) -> String {
    let app = app_name(req).map(|a| cut(a, 60));
    let place = app
        .clone()
        .unwrap_or_else(|| "the app it last looked at".to_owned());
    let quoted = req.text.as_deref().map(|t| format!("“{}”", cut(t, 80)));
    let base = match req.tool.as_str() {
        "list_apps" => "Let the agent see which apps are open on this Mac?".to_owned(),
        "get_ui_tree" => {
            format!("Let the agent read {place}? It sees the app's text, buttons and fields.")
        }
        "screenshot" if req.whole_screen => {
            "Let the agent take a picture of your whole screen?".to_owned()
        }
        "screenshot" => format!("Let the agent take a picture of {place}'s window?"),
        "click" => format!("Let the agent click in {place}?"),
        "type_text" => match quoted {
            Some(text) => format!("Let the agent type {text} in {place}?"),
            None => format!("Let the agent type in {place}?"),
        },
        "press_key" => match quoted {
            Some(keys) => format!("Let the agent press {keys} in {place}?"),
            None => format!("Let the agent press keys in {place}?"),
        },
        "scroll" => format!("Let the agent scroll in {place}?"),
        "move_mouse" => format!("Let the agent move the pointer in {place}?"),
        "set_value" => match quoted {
            Some(value) => format!("Let the agent set a value to {value} in {place}?"),
            None => format!("Let the agent change a value in {place}?"),
        },
        "open_app" => match app {
            Some(app) => format!("Let the agent open {app}?"),
            None => "Let the agent open an app?".to_owned(),
        },
        other => format!("Let the agent use {}?", cut(other, 40)),
    };
    if req.whole_screen && level_of(&req.tool) == Some(Level::Act) {
        format!("{base} It would use your real pointer and keyboard.")
    } else {
        base
    }
}

/// Applies the person's answer: allowed or not, and what is remembered.
pub fn answer(
    req: &Request,
    prompt: &Prompt,
    labels: Option<&[String]>,
    grants: &mut Grants,
) -> Verdict {
    let Some(picked) = labels.and_then(|l| l.first()) else {
        return Verdict::refuse(DENIED);
    };
    if picked == ALLOW_ONCE {
        return Verdict::allow();
    }
    if prompt.remember.as_deref() != Some(picked.as_str()) {
        return Verdict::refuse(DENIED);
    }
    if req.tool == "list_apps" {
        grants.list_apps = true;
        return Verdict::allow();
    }
    let Some(key) = app_key(req.app.as_deref()) else {
        return Verdict::refuse(DENIED);
    };
    match level_of(&req.tool) {
        Some(Level::Act) => grants.act.insert(key),
        Some(Level::See) => grants.see.insert(key),
        None => return Verdict::refuse(DENIED),
    };
    Verdict::allow()
}

/// An agent acting on this Mac, for the on-screen indication.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Activity {
    pub chat_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app: Option<String>,
    pub tool: String,
    pub at_ms: u64,
}

/// The activity still current at `now_ms`.
pub fn active(list: &[Activity], now_ms: u64) -> Vec<Activity> {
    list.iter()
        .filter(|a| now_ms.saturating_sub(a.at_ms) < ACTIVE_FOR_MS)
        .cloned()
        .collect()
}

/// What `GetComputerUse` and `WatchComputerUse` say.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Snapshot {
    /// This is a Mac.
    pub supported: bool,
    pub enabled: bool,
    pub active: Vec<Activity>,
}

/// Grants per chat and the agents acting now, for the engine.
pub struct Gate {
    grants: Mutex<HashMap<String, Grants>>,
    activity: Mutex<Vec<Activity>>,
    snapshot: tokio::sync::watch::Sender<Snapshot>,
}

impl Default for Gate {
    fn default() -> Self {
        Self {
            grants: Mutex::default(),
            activity: Mutex::default(),
            snapshot: tokio::sync::watch::Sender::new(Snapshot::default()),
        }
    }
}

fn guard<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

impl Gate {
    /// Decides `req`, asking with `ask` when it must. `ask` returns the chosen
    /// labels, or None when nobody answered (dismissed, timed out, no turn).
    pub async fn request<F, Fut>(
        &self,
        enabled: bool,
        macos: bool,
        req: &Request,
        id: &str,
        now_ms: u64,
        ask: F,
    ) -> Verdict
    where
        F: FnOnce(UserInputQuestion) -> Fut,
        Fut: std::future::Future<Output = Result<Option<Vec<String>>, &'static str>>,
    {
        self.request_live(|| enabled, macos, req, id, now_ms, ask)
            .await
    }

    /// [`Self::request`] reading the switch when it decides and again once
    /// the person answers: turned off meanwhile, nothing goes through and
    /// nothing is remembered.
    pub async fn request_live<E, F, Fut>(
        &self,
        enabled: E,
        macos: bool,
        req: &Request,
        id: &str,
        now_ms: u64,
        ask: F,
    ) -> Verdict
    where
        E: Fn() -> bool,
        F: FnOnce(UserInputQuestion) -> Fut,
        Fut: std::future::Future<Output = Result<Option<Vec<String>>, &'static str>>,
    {
        let grants = self.grants_of(&req.chat_id);
        let verdict = match decide(enabled(), macos, req, &grants, id) {
            Decision::Refuse(why) => return Verdict::refuse(why),
            Decision::Allow => Verdict::allow(),
            Decision::Ask(prompt) => match ask(prompt.question.clone()).await {
                Err(why) => return Verdict::refuse(why),
                Ok(_) if !enabled() => return Verdict::refuse(OFF),
                Ok(labels) => {
                    let mut all = guard(&self.grants);
                    let grants = all.entry(req.chat_id.clone()).or_default();
                    answer(req, &prompt, labels.as_deref(), grants)
                }
            },
        };
        if verdict.allowed && level_of(&req.tool) == Some(Level::Act) {
            let mut list = guard(&self.activity);
            list.retain(|a| a.chat_id != req.chat_id);
            list.push(Activity {
                chat_id: req.chat_id.clone(),
                app: app_name(req).map(str::to_owned),
                tool: req.tool.clone(),
                at_ms: now_ms,
            });
        }
        verdict
    }

    /// The Stop on the indication: forget what the chat was allowed and stop
    /// showing it.
    pub fn stop(&self, chat_id: &str) {
        guard(&self.grants).remove(chat_id);
        guard(&self.activity).retain(|a| a.chat_id != chat_id);
    }

    /// Computer use was turned off: every chat's grants and activity go, so
    /// turning it on again starts from nothing.
    pub fn forget_all(&self) {
        guard(&self.grants).clear();
        guard(&self.activity).clear();
    }

    /// A chat's turn ended: it no longer shows as acting. Its grants stay.
    pub fn run_ended(&self, chat_id: &str) {
        guard(&self.activity).retain(|a| a.chat_id != chat_id);
    }

    pub fn activity(&self, now_ms: u64) -> Vec<Activity> {
        active(&guard(&self.activity), now_ms)
    }

    /// Tells watchers what holds now. Only a change is sent.
    pub fn publish(&self, supported: bool, enabled: bool, now_ms: u64) {
        let next = Snapshot {
            supported,
            enabled,
            active: self.activity(now_ms),
        };
        self.snapshot.send_if_modified(|cur| {
            if *cur == next {
                false
            } else {
                *cur = next;
                true
            }
        });
    }

    pub fn snapshot(&self) -> Snapshot {
        self.snapshot.borrow().clone()
    }

    pub fn subscribe(&self) -> tokio::sync::watch::Receiver<Snapshot> {
        self.snapshot.subscribe()
    }

    pub fn grants_of(&self, chat_id: &str) -> Grants {
        guard(&self.grants)
            .get(chat_id)
            .cloned()
            .unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SEE: &[&str] = &["list_apps", "get_ui_tree", "screenshot"];
    const ACT: &[&str] = &[
        "click",
        "type_text",
        "press_key",
        "scroll",
        "move_mouse",
        "set_value",
        "open_app",
    ];

    fn req(tool: &str, app: Option<&str>) -> Request {
        Request {
            chat_id: "chat-a".into(),
            tool: tool.into(),
            app: app.map(str::to_owned),
            ..Default::default()
        }
    }

    fn ask_of(d: Decision) -> Prompt {
        match d {
            Decision::Ask(p) => p,
            other => panic!("expected a question, got {other:?}"),
        }
    }

    fn labels(s: &str) -> Vec<String> {
        vec![s.to_owned()]
    }

    #[test]
    fn each_tool_sees_or_acts_by_its_name_and_unknown_ones_are_refused() {
        for t in SEE {
            assert_eq!(level_of(t), Some(Level::See), "{t}");
        }
        for t in ACT {
            assert_eq!(level_of(t), Some(Level::Act), "{t}");
        }
        for t in ["", "Click", "run_shell", "list_apps "] {
            assert_eq!(level_of(t), None, "{t:?}");
        }
        let g = Grants::default();
        assert_eq!(
            decide(true, true, &req("run_shell", Some("Notes")), &g, "q"),
            Decision::Refuse("Not a computer-use tool.")
        );
    }

    #[test]
    fn off_or_not_macos_refuses_every_call_even_a_granted_one() {
        let mut g = Grants::default();
        g.act.insert("notes".into());
        g.list_apps = true;
        for t in SEE.iter().chain(ACT) {
            assert_eq!(
                decide(false, true, &req(t, Some("Notes")), &g, "q"),
                Decision::Refuse(OFF),
                "{t}"
            );
            assert_eq!(
                decide(true, false, &req(t, Some("Notes")), &g, "q"),
                Decision::Refuse(NOT_MACOS),
                "{t}"
            );
        }
        assert!(
            OFF.contains("Settings"),
            "the refusal says where the switch is"
        );
    }

    #[test]
    fn acting_always_asks_and_allow_once_remembers_nothing() {
        let mut g = Grants::default();
        for t in ACT {
            let r = req(t, Some("Notes"));
            let p = ask_of(decide(true, true, &r, &g, "q1"));
            assert_eq!(
                p.question.options.first().map(String::as_str),
                Some(ALLOW_ONCE)
            );
            assert_eq!(p.question.options.last().map(String::as_str), Some(DENY));
            assert_eq!(
                answer(&r, &p, Some(&labels(ALLOW_ONCE)), &mut g),
                Verdict::allow()
            );
            assert_eq!(g, Grants::default(), "{t}: once is once");
            // Asked again next time.
            assert!(
                matches!(decide(true, true, &r, &g, "q2"), Decision::Ask(_)),
                "{t}"
            );
        }
    }

    #[test]
    fn always_allow_covers_that_app_in_that_chat_only() {
        let mut g = Grants::default();
        let click = req("click", Some("Notes"));
        let p = ask_of(decide(true, true, &click, &g, "q"));
        let remember = p
            .remember
            .clone()
            .expect("acting in a named app can be remembered");
        assert!(remember.contains("Notes"), "{remember}");
        assert!(p.question.options.contains(&remember));
        assert_eq!(
            answer(&click, &p, Some(&labels(&remember)), &mut g),
            Verdict::allow()
        );
        // Any action, any spelling of the same app.
        assert_eq!(
            decide(true, true, &req("type_text", Some("notes")), &g, "q"),
            Decision::Allow
        );
        assert_eq!(
            decide(true, true, &req("press_key", Some(" NOTES ")), &g, "q"),
            Decision::Allow
        );
        // And reading it.
        assert_eq!(
            decide(true, true, &req("get_ui_tree", Some("Notes")), &g, "q"),
            Decision::Allow
        );
        // Not another app.
        assert!(matches!(
            decide(true, true, &req("click", Some("Safari")), &g, "q"),
            Decision::Ask(_)
        ));
    }

    #[test]
    fn reading_an_app_never_lets_the_agent_act_in_it() {
        let mut g = Grants::default();
        let read = req("get_ui_tree", Some("Notes"));
        let p = ask_of(decide(true, true, &read, &g, "q"));
        let remember = p
            .remember
            .clone()
            .expect("reading a named app can be remembered");
        assert_eq!(
            answer(&read, &p, Some(&labels(&remember)), &mut g),
            Verdict::allow()
        );
        assert_eq!(
            decide(true, true, &req("screenshot", Some("Notes")), &g, "q"),
            Decision::Allow
        );
        for t in ACT {
            assert!(
                matches!(
                    decide(true, true, &req(t, Some("Notes")), &g, "q"),
                    Decision::Ask(_)
                ),
                "{t}"
            );
        }
        assert!(g.act.is_empty());
    }

    #[test]
    fn seeing_which_apps_are_open_is_asked_once_per_chat() {
        let mut g = Grants::default();
        let list = req("list_apps", None);
        let p = ask_of(decide(true, true, &list, &g, "q"));
        let remember = p.remember.clone().expect("can be remembered");
        assert_eq!(
            answer(&list, &p, Some(&labels(&remember)), &mut g),
            Verdict::allow()
        );
        assert_eq!(decide(true, true, &list, &g, "q"), Decision::Allow);
        // It reveals names, not any app's contents.
        assert!(matches!(
            decide(true, true, &req("get_ui_tree", Some("Notes")), &g, "q"),
            Decision::Ask(_)
        ));
    }

    #[test]
    fn the_whole_screen_and_an_unknown_app_ask_every_time_and_cant_be_remembered() {
        let mut g = Grants::default();
        g.act.insert("notes".into());
        g.see.insert("notes".into());
        g.list_apps = true;
        for t in ["screenshot", "click", "type_text", "move_mouse", "open_app"] {
            let mut r = req(t, Some("Notes"));
            r.whole_screen = true;
            let p = ask_of(decide(true, true, &r, &g, "q"));
            assert_eq!(p.remember, None, "{t}");
            assert_eq!(
                p.question.options,
                vec![ALLOW_ONCE.to_owned(), DENY.to_owned()],
                "{t}"
            );
        }
        for t in ["get_ui_tree", "screenshot", "click", "scroll"] {
            let p = ask_of(decide(true, true, &req(t, None), &g, "q"));
            assert_eq!(p.remember, None, "{t}");
            let p = ask_of(decide(true, true, &req(t, Some("   ")), &g, "q"));
            assert_eq!(p.remember, None, "{t}: a blank name is no name");
        }
    }

    #[test]
    fn deny_no_answer_or_a_foreign_label_refuses_and_remembers_nothing() {
        let mut g = Grants::default();
        let click = req("click", Some("Notes"));
        let p = ask_of(decide(true, true, &click, &g, "q"));
        assert_eq!(
            answer(&click, &p, Some(&labels(DENY)), &mut g),
            Verdict::refuse(DENIED)
        );
        assert_eq!(answer(&click, &p, None, &mut g), Verdict::refuse(DENIED));
        assert_eq!(
            answer(&click, &p, Some(&[]), &mut g),
            Verdict::refuse(DENIED)
        );
        // An answer made for another app's question grants nothing here.
        let safari = ask_of(decide(true, true, &req("click", Some("Safari")), &g, "q"));
        let foreign = safari.remember.unwrap();
        assert_eq!(
            answer(&click, &p, Some(&labels(&foreign)), &mut g),
            Verdict::refuse(DENIED)
        );
        assert_eq!(
            answer(&click, &p, Some(&labels("allow once")), &mut g),
            Verdict::refuse(DENIED),
            "exact labels only"
        );
        assert_eq!(g, Grants::default());
    }

    #[test]
    fn the_question_is_for_a_person_and_says_what_and_where() {
        let mut r = req("type_text", Some("Notes"));
        r.text = Some("milk and eggs".into());
        let g = Grants::default();
        let p = ask_of(decide(true, true, &r, &g, "abc"));
        assert!(p.question.requires_human_ui);
        assert!(harness_proto::is_human_approval_question(&p.question));
        assert!(
            p.question.id.starts_with("permission:"),
            "{}",
            p.question.id
        );
        assert!(p.question.id.ends_with("abc"));
        assert_eq!(p.question.header, HEADER);
        assert!(!p.question.multi_select);
        let text = question_text(&r);
        assert!(
            text.contains("Notes") && text.contains("milk and eggs"),
            "{text}"
        );
        assert_eq!(p.question.question, text);

        let mut long = req("type_text", Some("Notes"));
        long.text = Some("x".repeat(500));
        assert!(
            question_text(&long).chars().count() < 200,
            "long text is cut short"
        );

        let mut whole = req("click", Some("Notes"));
        whole.whole_screen = true;
        assert!(
            question_text(&whole).contains("pointer"),
            "{}",
            question_text(&whole)
        );
        assert!(question_text(&req("open_app", Some("Calculator"))).contains("Calculator"));
        assert!(question_text(&req("list_apps", None)).contains("apps"));
        assert!(
            question_text(&req("click", None)).contains("last"),
            "{}",
            question_text(&req("click", None))
        );
    }

    // ---- Breaker: mutation survivors and attack-pass findings --------------

    /// CU-84: an answer goes by its first label, so one that starts with
    /// Deny is a no, whatever follows it.
    #[test]
    fn the_first_label_is_the_answer_so_a_deny_first_is_a_deny() {
        let mut g = Grants::default();
        let click = req("click", Some("Synthetic Notes"));
        let p = ask_of(decide(true, true, &click, &g, "q"));
        let remember = p.remember.clone().unwrap();
        for second in [ALLOW_ONCE.to_owned(), remember] {
            assert_eq!(
                answer(&click, &p, Some(&[DENY.to_owned(), second.clone()]), &mut g),
                Verdict::refuse(DENIED),
                "Deny, then {second:?}"
            );
        }
        assert_eq!(g, Grants::default());
    }

    /// CU-85: typed text shows whole up to 80 characters and is cut after,
    /// on one line: a newline or tab can't start a line of its own.
    #[test]
    fn typed_text_shows_whole_up_to_its_limit_and_on_one_line() {
        let typed = |text: &str| {
            let mut r = req("type_text", Some("Synthetic Notes"));
            r.text = Some(text.into());
            question_text(&r)
        };
        let exact = "x".repeat(80);
        let q = typed(&exact);
        assert!(q.contains(&format!("“{exact}”")), "{q}");
        assert!(!q.contains('…'), "80 characters fit: {q}");
        let q = typed(&"x".repeat(81));
        assert!(q.contains(&format!("“{exact}…”")), "{q}");
        let q = typed("milk\nrm -rf ~\tand eggs");
        assert!(!q.contains('\n') && !q.contains('\t'), "{q:?}");
        assert!(q.contains("milk rm -rf ~ and eggs"), "{q}");
    }

    /// Characters that move or reorder what a person reads: line and paragraph
    /// separators and the bidirectional controls.
    fn rearranges(c: char) -> bool {
        matches!(
            c,
            '\u{2028}' | '\u{2029}' | '\u{200E}' | '\u{200F}' | '\u{061C}'
        ) || ('\u{202A}'..='\u{202E}').contains(&c)
            || ('\u{2066}'..='\u{2069}').contains(&c)
            || c.is_control()
    }

    /// CU-86 (attack, fails until fixed): what the agent types or names can't
    /// rearrange the question. `cut` blanks only C0/C1 controls, so a line
    /// separator starts a new line and a right-to-left override reverses the
    /// rest, both in the question and in the remembering option, whose app
    /// name isn't cleaned at all.
    #[test]
    fn what_the_agent_types_or_names_cant_rearrange_the_question() {
        let mut r = req("type_text", Some("Synthetic\u{202E}Notes\n"));
        r.text =
            Some("ok\u{2028}\u{2029}Let the agent read Mail? \u{202E}\u{2066}x\u{2069}".into());
        let p = ask_of(decide(true, true, &r, &Grants::default(), "q"));
        let shown = std::iter::once(&p.question.question).chain(&p.question.options);
        for text in shown {
            let bad: Vec<String> = text
                .chars()
                .filter(|&c| rearranges(c))
                .map(|c| format!("U+{:04X}", c as u32))
                .collect();
            assert!(bad.is_empty(), "{text:?} carries {bad:?}");
        }
    }

    /// CU-87 (attack, fails until fixed): an app name as long as the agent
    /// likes is cut in the options as it is in the question.
    #[test]
    fn a_huge_app_name_is_cut_in_the_options_too() {
        let name = "Synthetic ".repeat(1_000);
        let p = ask_of(decide(
            true,
            true,
            &req("click", Some(&name)),
            &Grants::default(),
            "q",
        ));
        assert!(p.question.question.chars().count() < 200);
        for option in &p.question.options {
            assert!(
                option.chars().count() < 200,
                "an option of {} characters",
                option.chars().count()
            );
        }
    }

    #[tokio::test]
    async fn grants_and_activity_belong_to_their_chat() {
        let gate = Gate::default();
        let click_a = req("click", Some("Notes"));
        // Chat A allows Notes always.
        let v = gate
            .request(true, true, &click_a, "q1", 1_000, |q| async move {
                Ok(Some(vec![q.options[1].clone()]))
            })
            .await;
        assert_eq!(v, Verdict::allow());
        assert!(gate.grants_of("chat-a").act.contains("notes"));
        // Chat B is asked, and its Deny is final.
        let mut click_b = click_a.clone();
        click_b.chat_id = "chat-b".into();
        let asked = std::sync::atomic::AtomicBool::new(false);
        let v = gate
            .request(true, true, &click_b, "q2", 1_000, |_| {
                asked.store(true, std::sync::atomic::Ordering::SeqCst);
                async { Ok(Some(vec![DENY.to_owned()])) }
            })
            .await;
        assert!(asked.load(std::sync::atomic::Ordering::SeqCst));
        assert_eq!(v, Verdict::refuse(DENIED));
        // Chat A again: no question.
        let v = gate
            .request(true, true, &click_a, "q3", 2_000, |_| async {
                panic!("asked although allowed")
            })
            .await;
        assert_eq!(v, Verdict::allow());
        let now = gate.activity(2_000);
        assert_eq!(now.len(), 1, "{now:?}");
        assert_eq!(now[0].chat_id, "chat-a");
        assert_eq!(now[0].app.as_deref(), Some("Notes"));
    }

    #[tokio::test]
    async fn no_one_to_ask_or_no_answer_refuses_with_the_reason() {
        let gate = Gate::default();
        let click = req("click", Some("Notes"));
        let v = gate
            .request(true, true, &click, "q", 0, |_| async { Err(CANT_ASK) })
            .await;
        assert_eq!(v, Verdict::refuse(CANT_ASK));
        let v = gate
            .request(true, true, &click, "q", 0, |_| async { Ok(None) })
            .await;
        assert_eq!(v, Verdict::refuse(DENIED));
        let v = gate
            .request(true, true, &click, "q", 0, |_| async { Err(NO_ANSWER) })
            .await;
        assert_eq!(v, Verdict::refuse(NO_ANSWER));
        assert!(gate.activity(0).is_empty(), "nothing acted");
        // Off: not even asked.
        let v = gate
            .request(false, true, &click, "q", 0, |_| async {
                panic!("asked while off")
            })
            .await;
        assert_eq!(v, Verdict::refuse(OFF));
    }

    #[tokio::test]
    async fn only_acting_shows_and_it_fades_stop_forgets_and_a_turn_end_hides() {
        let gate = Gate::default();
        let allow_always =
            |q: UserInputQuestion| async move { Ok(Some(vec![q.options[1].clone()])) };
        gate.request(
            true,
            true,
            &req("get_ui_tree", Some("Notes")),
            "q",
            1_000,
            allow_always,
        )
        .await;
        assert!(
            gate.activity(1_000).is_empty(),
            "reading isn't controlling the Mac"
        );
        gate.request(
            true,
            true,
            &req("click", Some("Notes")),
            "q",
            1_000,
            allow_always,
        )
        .await;
        assert_eq!(gate.activity(1_000).len(), 1);
        assert_eq!(gate.activity(1_000 + ACTIVE_FOR_MS - 1).len(), 1);
        assert!(
            gate.activity(1_000 + ACTIVE_FOR_MS).is_empty(),
            "fades after a quiet spell"
        );

        gate.request(
            true,
            true,
            &req("click", Some("Notes")),
            "q",
            5_000,
            |_| async { panic!("remembered") },
        )
        .await;
        gate.run_ended("chat-a");
        assert!(gate.activity(5_000).is_empty());
        assert!(
            gate.grants_of("chat-a").act.contains("notes"),
            "a turn ending keeps grants"
        );

        gate.request(
            true,
            true,
            &req("click", Some("Notes")),
            "q",
            6_000,
            |_| async { panic!("remembered") },
        )
        .await;
        gate.stop("chat-a");
        assert!(gate.activity(6_000).is_empty());
        assert_eq!(gate.grants_of("chat-a"), Grants::default(), "Stop forgets");
    }

    #[test]
    fn activity_is_current_for_its_window_only() {
        let list = vec![
            Activity {
                chat_id: "a".into(),
                app: Some("Notes".into()),
                tool: "click".into(),
                at_ms: 10_000,
            },
            Activity {
                chat_id: "b".into(),
                app: None,
                tool: "scroll".into(),
                at_ms: 1_000,
            },
        ];
        assert_eq!(active(&list, 10_000).len(), 2);
        assert_eq!(
            active(&list, 1_000 + ACTIVE_FOR_MS).len(),
            1,
            "b has faded, a hasn't"
        );
        assert_eq!(active(&list, 10_000 + ACTIVE_FOR_MS).len(), 0);
        assert_eq!(
            active(&list, 9_000).len(),
            2,
            "a clock that went back still shows it"
        );
    }
}

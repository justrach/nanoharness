//! Terminals — PTY sessions owned by this device (feature-inventory §3.4; port of
//! harness's `terminals.ts` over `portable-pty`).
//!
//! - `open` spawns the user's login shell in the chat's cwd; `subscribe` replays a
//!   bounded 1MB window (resumable via `afterSeq`) then tails live output, batched
//!   at [`TERMINAL_OUTPUT_BATCH_MS`]; data rides base64 (PTY bytes ≠ UTF-8).
//! - Live shells survive subscriber detach — a detached session is the user's
//!   running process, kept until its tab is explicitly closed or the engine exits.
//!   Only EXITED sessions expire (30min TTL on their inert replay buffers), and
//!   [`MAX_TERMINALS`] bounds leakage from renderers that lost their tab state.
//! - Ownership: M5 is single-user local — every IPC/relay caller is the device
//!   owner, so the per-user owner re-checks from harness's Router land with real
//!   multi-account auth in M6.
//! - Memory is bounded on the output path: the reader thread buffers at most
//!   [`PTY_PIPE_CAP`] ahead of the pump (then waits, back-pressuring the shell),
//!   and each subscriber queues at most [`MAX_SUBSCRIBER_BACKLOG_BYTES`] (then
//!   loses its oldest output, with a notice in its stream).
//! - Unix teardown escalates SIGHUP → SIGTERM → SIGKILL with short bounded waits
//!   and reaps the shell; the shell is waited on by a dedicated thread, never
//!   Tokio's blocking pool, so a runtime can always shut down.

use std::collections::{HashMap, VecDeque};
use std::io::{Read, Write};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError, Weak};
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use portable_pty::PtySize;
#[cfg(not(windows))]
use portable_pty::{CommandBuilder, native_pty_system};
mod staging;
#[cfg(windows)]
mod windows;

use harness_doc::TERMINAL_OUTPUT_BATCH_MS;
use harness_proto::{TerminalEvent, TerminalSession};

use crate::{EngineError, new_id};

const MAX_TERMINALS: usize = 32;
const MAX_INPUT_BYTES: usize = 64 * 1024;
const MAX_REPLAY_BYTES: usize = 1024 * 1024;
const EXITED_TTL: Duration = Duration::from_secs(30 * 60);
const REAPER_INTERVAL: Duration = Duration::from_secs(60);
/// Raw PTY bytes the reader thread may buffer ahead of the output pump. A chunk
/// that would go past it is refused, and the reader waits for the pump to drain,
/// so a flood back-pressures the shell instead of growing memory.
const PTY_PIPE_CAP: usize = 256 * 1024;
const PTY_READ_CHUNK: usize = 64 * 1024;
const _: () = assert!(PTY_READ_CHUNK <= PTY_PIPE_CAP);
/// Base64 bytes queued for one subscriber that is not reading. Twice the replay
/// window, so a full replay plus live output never trips it on subscribe.
const MAX_SUBSCRIBER_BACKLOG_BYTES: usize = 2 * MAX_REPLAY_BYTES;
/// Unix teardown: how long a shell gets after SIGHUP, then after SIGTERM, and
/// how long to wait for the reap after SIGKILL.
#[cfg(not(windows))]
const HANGUP_GRACE: Duration = Duration::from_millis(500);
#[cfg(not(windows))]
const TERMINATE_GRACE: Duration = Duration::from_millis(500);
#[cfg(not(windows))]
const KILL_WAIT: Duration = Duration::from_secs(2);

/// A staged initial command (see [`staging`]), deleted when dropped. Unix
/// keeps a private (0600) temp file; Windows keeps the file in its own
/// owner-only directory, which also holds nothing else.
struct InitialScript {
    path: std::path::PathBuf,
    #[cfg(not(windows))]
    _file: tempfile::NamedTempFile,
    #[cfg(windows)]
    _dir: windows::PrivateDir,
}

impl InitialScript {
    #[cfg(not(windows))]
    fn create(suffix: &str, contents: &[u8]) -> std::io::Result<Self> {
        let mut file = tempfile::Builder::new()
            .prefix("harness-action-")
            .suffix(suffix)
            .tempfile()?;
        file.write_all(contents)?;
        file.flush()?;
        Ok(Self {
            path: file.path().to_path_buf(),
            _file: file,
        })
    }

    #[cfg(windows)]
    fn create(suffix: &str, contents: &[u8]) -> std::io::Result<Self> {
        let dir = windows::PrivateDir::create(&std::env::temp_dir())?;
        let path = dir.path().join(format!("action{suffix}"));
        let mut file = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)?;
        file.write_all(contents)?;
        file.flush()?;
        Ok(Self { path, _dir: dir })
    }

    fn path(&self) -> &std::path::Path {
        &self.path
    }
}

struct LiveTerminal {
    // Keep the private action script alive until the shell exits or the tab is closed.
    initial_script: Option<InitialScript>,
    master: Option<Box<dyn portable_pty::MasterPty + Send>>,
    writer: Option<Box<dyn Write + Send>>,
    #[cfg(windows)]
    killer: Box<dyn portable_pty::ChildKiller + Send + Sync>,
    #[cfg(not(windows))]
    child: Arc<ChildWatch>,
    #[cfg(windows)]
    reader_thread: Option<std::thread::JoinHandle<()>>,
    #[cfg(windows)]
    cleanup: Option<Arc<windows::Cleanup>>,
    subscribers: Vec<SubscriberTx>,
    replay: VecDeque<TerminalEvent>,
    replay_bytes: usize,
    seq: u64,
    last_active_at: std::time::Instant,
    exited: bool,
    /// The folder the shell started in (the worktree cache sweep keeps it).
    cwd: std::path::PathBuf,
}

impl LiveTerminal {
    /// Stamp a seq, append to the bounded replay window, and fan out to live
    /// subscribers. On `Exit` the subscriber senders are dropped so every
    /// attached stream ends after delivering the event.
    fn emit(&mut self, event: TerminalEvent) {
        self.last_active_at = std::time::Instant::now();
        let bytes = match &event {
            TerminalEvent::Data { data, .. } => data.len(),
            TerminalEvent::Exit { .. } => 16,
        };
        self.replay.push_back(event.clone());
        self.replay_bytes += bytes;
        while self.replay_bytes > MAX_REPLAY_BYTES && self.replay.len() > 1 {
            if let Some(dropped) = self.replay.pop_front() {
                self.replay_bytes -= match &dropped {
                    TerminalEvent::Data { data, .. } => data.len(),
                    TerminalEvent::Exit { .. } => 16,
                };
            }
        }
        self.subscribers.retain(|tx| tx.send(event.clone()));
        if matches!(event, TerminalEvent::Exit { .. }) {
            self.initial_script.take();
            self.exited = true;
            self.subscribers.clear();
        }
    }

    fn next_seq(&mut self) -> u64 {
        self.seq += 1;
        self.seq
    }
}

/// What one queued event costs a subscriber: its base64 payload.
fn event_cost(event: &TerminalEvent) -> usize {
    match event {
        TerminalEvent::Data { data, .. } => data.len(),
        TerminalEvent::Exit { .. } => 16,
    }
}

fn event_seq(event: &TerminalEvent) -> u64 {
    match event {
        TerminalEvent::Data { seq, .. } | TerminalEvent::Exit { seq, .. } => *seq,
    }
}

/// Raw byte length of a base64 payload.
fn decoded_len(data: &str) -> usize {
    let padding = data.bytes().rev().take_while(|&b| b == b'=').count();
    (data.len() / 4 * 3).saturating_sub(padding)
}

/// Output a lagging subscriber lost; its notice stands at the front of the queue.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct OutputGap {
    dropped_bytes: usize,
    last_seq: u64,
}

impl OutputGap {
    /// A `Data` event in the gap's place, so the loss shows in that viewer's
    /// terminal. It carries the last dropped seq: seqs stay increasing, and a
    /// resume from it continues after the gap.
    fn notice(self) -> TerminalEvent {
        let text = format!(
            "\r\n\x1b[0m\x1b[2m[{} bytes of output dropped: this view fell behind]\x1b[0m\r\n",
            self.dropped_bytes
        );
        TerminalEvent::Data {
            seq: self.last_seq,
            data: BASE64.encode(text),
        }
    }
}

/// One subscriber's queue. A subscriber that falls behind loses its OLDEST
/// output rather than blocking the PTY or growing memory, and a notice takes
/// the gap's place in its stream. The newest event, and so `Exit`, is never
/// dropped.
#[derive(Default)]
struct SubscriberState {
    events: VecDeque<TerminalEvent>,
    bytes: usize,
    /// Set exactly while `events[0]` is this gap's notice.
    gap: Option<OutputGap>,
    closed: bool,
    receiver_gone: bool,
}

impl SubscriberState {
    fn push(&mut self, event: TerminalEvent, cap: usize) {
        self.bytes += event_cost(&event);
        self.events.push_back(event);
        if self.bytes <= cap {
            return;
        }
        // An earlier notice is rebuilt below to cover the whole gap.
        let mut gap = self.gap.take();
        if gap.is_some()
            && let Some(notice) = self.events.pop_front()
        {
            self.bytes -= event_cost(&notice);
        }
        while self.bytes > cap && self.events.len() > 1 {
            let Some(old) = self.events.pop_front() else {
                break;
            };
            self.bytes -= event_cost(&old);
            let lost = gap.get_or_insert(OutputGap {
                dropped_bytes: 0,
                last_seq: 0,
            });
            if let TerminalEvent::Data { data, .. } = &old {
                lost.dropped_bytes += decoded_len(data);
            }
            lost.last_seq = event_seq(&old);
        }
        if let Some(gap) = gap {
            let notice = gap.notice();
            self.bytes += event_cost(&notice);
            self.events.push_front(notice);
            self.gap = Some(gap);
        }
    }

    fn pop(&mut self) -> Option<TerminalEvent> {
        let event = self.events.pop_front()?;
        self.bytes -= event_cost(&event);
        // The notice is always first: once it is out, the gap is reported.
        self.gap = None;
        Some(event)
    }
}

struct SubscriberQueue {
    state: Mutex<SubscriberState>,
    ready: tokio::sync::Notify,
}

/// The engine's end of one subscription. Dropping it ends the stream after
/// the queued events.
struct SubscriberTx(Arc<SubscriberQueue>);

impl SubscriberTx {
    /// Queue an event without ever blocking; false once the subscriber is gone.
    fn send(&self, event: TerminalEvent) -> bool {
        {
            let mut state = lock(&self.0.state);
            if state.receiver_gone {
                return false;
            }
            state.push(event, MAX_SUBSCRIBER_BACKLOG_BYTES);
        }
        // A single receiver: notify_one stores a permit if it is not waiting.
        self.0.ready.notify_one();
        true
    }
}

impl Drop for SubscriberTx {
    fn drop(&mut self) {
        lock(&self.0.state).closed = true;
        self.0.ready.notify_one();
    }
}

/// A `SubscribeTerminal` stream: replay, then live output, then `Exit`.
pub struct TerminalSubscription(Arc<SubscriberQueue>);

impl TerminalSubscription {
    /// The next event, or `None` once the stream has ended.
    pub async fn recv(&mut self) -> Option<TerminalEvent> {
        loop {
            {
                let mut state = lock(&self.0.state);
                if let Some(event) = state.pop() {
                    return Some(event);
                }
                if state.closed {
                    return None;
                }
            }
            self.0.ready.notified().await;
        }
    }
}

impl Drop for TerminalSubscription {
    fn drop(&mut self) {
        let mut state = lock(&self.0.state);
        state.receiver_gone = true;
        state.events.clear();
        state.bytes = 0;
    }
}

fn subscription() -> (SubscriberTx, TerminalSubscription) {
    let queue = Arc::new(SubscriberQueue {
        state: Mutex::new(SubscriberState::default()),
        ready: tokio::sync::Notify::new(),
    });
    (SubscriberTx(queue.clone()), TerminalSubscription(queue))
}

#[cfg(not(windows))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ChildState {
    Running,
    /// Exited but not yet reaped: the pid is still ours, but needs no signal.
    Exited,
    Reaped,
}

/// A Unix shell's lifetime, shared by its wait thread and teardown. The wait
/// thread waits for exit WITHOUT reaping (`WNOWAIT`) and marks the shell exited
/// under the lock that signalling takes, then reaps it; so teardown never
/// signals a pid that could have been reused by another process.
#[cfg(not(windows))]
struct ChildWatch {
    pid: Option<libc::pid_t>,
    state: Mutex<ChildState>,
    changed: Condvar,
}

#[cfg(not(windows))]
impl ChildWatch {
    fn new(pid: Option<u32>) -> Arc<Self> {
        Arc::new(Self {
            pid: pid.and_then(|pid| libc::pid_t::try_from(pid).ok()),
            state: Mutex::new(ChildState::Running),
            changed: Condvar::new(),
        })
    }

    fn set(&self, state: ChildState) {
        *lock(&self.state) = state;
        self.changed.notify_all();
    }

    fn reaped(&self) -> bool {
        *lock(&self.state) == ChildState::Reaped
    }

    /// Send `signal` if the shell has not exited.
    fn signal(&self, signal: libc::c_int) {
        let state = lock(&self.state);
        if *state != ChildState::Running {
            return;
        }
        if let Some(pid) = self.pid {
            // SAFETY: plain kill(2). The shell is unreaped while `state` is
            // Running under this lock, so `pid` still names it.
            if unsafe { libc::kill(pid, signal) } != 0 {
                tracing::debug!(
                    error = %std::io::Error::last_os_error(),
                    signal,
                    "terminal signal failed"
                );
            }
        }
    }

    fn wait_reaped_until(&self, deadline: std::time::Instant) -> bool {
        let mut state = lock(&self.state);
        while *state != ChildState::Reaped {
            let now = std::time::Instant::now();
            if now >= deadline {
                return false;
            }
            state = self
                .changed
                .wait_timeout(state, deadline - now)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
        true
    }

    /// The wait thread's body: see [`ChildWatch`].
    fn wait(
        &self,
        child: &mut (dyn portable_pty::Child + Send + Sync),
    ) -> std::io::Result<portable_pty::ExitStatus> {
        if let Some(pid) = self.pid {
            loop {
                // SAFETY: waitid(2) with a zeroed out-parameter it fills in.
                let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
                let rc = unsafe {
                    libc::waitid(
                        libc::P_PID,
                        pid as libc::id_t,
                        &mut info,
                        libc::WEXITED | libc::WNOWAIT,
                    )
                };
                if rc == 0
                    || std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted
                {
                    break;
                }
            }
        }
        self.set(ChildState::Exited);
        let status = child.wait();
        self.set(ChildState::Reaped);
        status
    }
}

/// Terminate Unix shells: SIGHUP, then SIGTERM, then SIGKILL, each followed by
/// a short bounded wait for the reap. A shell may ignore SIGHUP (a `trap`), and
/// interactive shells ignore SIGTERM by default, so a single SIGHUP is not
/// enough. Shells are signalled together, so the bound does not grow with
/// their number.
#[cfg(not(windows))]
fn terminate_shells(shells: &[Arc<ChildWatch>]) -> bool {
    for (signal, grace) in [
        (libc::SIGHUP, HANGUP_GRACE),
        (libc::SIGTERM, TERMINATE_GRACE),
        (libc::SIGKILL, KILL_WAIT),
    ] {
        let live: Vec<_> = shells.iter().filter(|shell| !shell.reaped()).collect();
        if live.is_empty() {
            return true;
        }
        for shell in &live {
            shell.signal(signal);
        }
        let deadline = std::time::Instant::now() + grace;
        for shell in &live {
            shell.wait_reaped_until(deadline);
        }
    }
    let reaped = shells.iter().all(|shell| shell.reaped());
    if !reaped {
        tracing::warn!("terminal shell was not reaped after SIGKILL");
    }
    reaped
}

struct TerminalsInner {
    sessions: Mutex<HashMap<String, Arc<Mutex<LiveTerminal>>>>,
}

impl Drop for TerminalsInner {
    fn drop(&mut self) {
        let sessions = self
            .sessions
            .get_mut()
            .unwrap_or_else(PoisonError::into_inner)
            .drain()
            .map(|(_, session)| session)
            .collect::<Vec<_>>();
        dispose(sessions);
    }
}

/// Once per engine: remove staged scripts a crashed engine left behind.
#[cfg(windows)]
fn sweep_stale_scripts() {
    static SWEEP: std::sync::Once = std::sync::Once::new();
    SWEEP.call_once(|| {
        let _ = std::thread::Builder::new()
            .name("harness-action-sweep".into())
            .spawn(|| {
                staging::sweep_stale_script_dirs(
                    &std::env::temp_dir(),
                    std::process::id(),
                    windows::process_is_alive,
                )
            });
    });
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

#[derive(Clone)]
pub struct Terminals {
    inner: Arc<TerminalsInner>,
}

impl Default for Terminals {
    fn default() -> Self {
        Self::new()
    }
}

fn clamp_size(cols: u16, rows: u16) -> PtySize {
    PtySize {
        cols: cols.clamp(2, 500),
        rows: rows.clamp(1, 300),
        pixel_width: 0,
        pixel_height: 0,
    }
}

/// The user's interactive shell: `$SHELL`, else the platform default.
fn selected_shell() -> String {
    if cfg!(windows) {
        return std::env::var("COMSPEC").unwrap_or_else(|_| "powershell.exe".into());
    }
    std::env::var("SHELL")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| {
            if cfg!(target_os = "macos") {
                "/bin/zsh".into()
            } else {
                "/bin/bash".into()
            }
        })
}

impl Terminals {
    /// Requires a tokio runtime (spawns the exited-session reaper).
    pub fn new() -> Self {
        let terminals = Self {
            inner: Arc::new(TerminalsInner {
                sessions: Mutex::new(HashMap::new()),
            }),
        };
        tokio::spawn(reaper_task(Arc::downgrade(&terminals.inner)));
        #[cfg(windows)]
        sweep_stale_scripts();
        terminals
    }

    /// Open a login shell in `cwd`. The PTY outlives every subscriber; it dies on
    /// [`Self::close`], shell exit + TTL, or engine shutdown.
    pub fn open(&self, cwd: &str, cols: u16, rows: u16) -> Result<TerminalSession, EngineError> {
        self.open_with_environment(cwd, cols, rows, &HashMap::new())
    }

    /// Open a login shell with host-resolved environment overrides.
    pub fn open_with_environment(
        &self,
        cwd: &str,
        cols: u16,
        rows: u16,
        environment: &HashMap<String, String>,
    ) -> Result<TerminalSession, EngineError> {
        self.open_with_shell_and_environment(cwd, cols, rows, None, environment)
    }

    /// Explicit shell override (tests use `/bin/sh`).
    pub fn open_with_shell(
        &self,
        cwd: &str,
        cols: u16,
        rows: u16,
        shell: Option<&str>,
    ) -> Result<TerminalSession, EngineError> {
        self.open_with_shell_and_environment(cwd, cols, rows, shell, &HashMap::new())
    }

    /// Explicit shell and environment override for focused integration tests.
    pub fn open_with_shell_and_environment(
        &self,
        cwd: &str,
        cols: u16,
        rows: u16,
        shell: Option<&str>,
        environment: &HashMap<String, String>,
    ) -> Result<TerminalSession, EngineError> {
        self.open_session(cwd, cols, rows, shell, environment, None)
    }

    /// Run an exact command in a fresh interactive login shell. The command is
    /// staged in a private script (see `staging`): on Unix only a short
    /// bootstrap crosses the PTY's limited initial canonical line buffer, and
    /// cmd.exe and PowerShell are started with fixed arguments that run it.
    pub fn open_with_command(
        &self,
        cwd: &str,
        cols: u16,
        rows: u16,
        environment: &HashMap<String, String>,
        command: &str,
    ) -> Result<TerminalSession, EngineError> {
        self.open_session(cwd, cols, rows, None, environment, Some(command))
    }

    #[cfg(unix)]
    pub(crate) fn open_transcript_command(
        &self,
        cwd: &str,
        cols: u16,
        rows: u16,
        shell: &str,
        command: &str,
    ) -> Result<TerminalSession, EngineError> {
        let shell = match shell {
            "sh" => Some("/bin/sh"),
            "bash" => Some("bash"),
            "zsh" => Some("zsh"),
            "fish" => Some("fish"),
            "shell" => None,
            _ => return Err(EngineError::Other("Unsupported command shell".into())),
        };
        self.open_session(cwd, cols, rows, shell, &HashMap::new(), Some(command))
    }

    #[allow(clippy::too_many_arguments)]
    fn open_session(
        &self,
        cwd: &str,
        cols: u16,
        rows: u16,
        shell: Option<&str>,
        environment: &HashMap<String, String>,
        command: Option<&str>,
    ) -> Result<TerminalSession, EngineError> {
        self.check_room(cwd)?;

        let shell = shell.map(str::to_string).unwrap_or_else(selected_shell);
        let shell_name = std::path::Path::new(&shell)
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_else(|| shell.clone());

        // Stage the command in a private script the shell runs (see `staging`);
        // only a short fixed bootstrap, if anything, crosses the PTY.
        #[cfg(windows)]
        let console_code_page = windows::console_code_page();
        #[cfg(not(windows))]
        let console_code_page = 0;
        let plan = command.map(|command| {
            staging::plan_initial_command(&shell_name, cfg!(windows), command, console_code_page)
        });
        let (initial_script, launch_arguments, bootstrap) = match plan {
            None => (None, None, None),
            Some(staging::InitialCommand::Typed(input)) => (None, None, Some(input)),
            Some(staging::InitialCommand::Script {
                suffix,
                contents,
                launch,
            }) => {
                let script = InitialScript::create(suffix, &contents)?;
                match launch {
                    staging::Launch::Typed(bootstrap) => {
                        (Some(script), None, Some(bootstrap.to_string()))
                    }
                    staging::Launch::Arguments(arguments) => (Some(script), Some(arguments), None),
                }
            }
        };

        #[cfg(windows)]
        let (master, child) = {
            let mut environment = environment.clone();
            if let Some(script) = initial_script.as_ref() {
                let path = script.path().to_str().ok_or_else(|| {
                    EngineError::Other("The temporary folder's path is not valid Unicode".into())
                })?;
                environment.insert(staging::SCRIPT_ENV.to_string(), path.to_string());
            }
            windows::open(
                &shell,
                cwd,
                clamp_size(cols, rows),
                &environment,
                launch_arguments,
            )
            .map_err(|e| EngineError::Other(format!("could not open Windows terminal: {e}")))?
        };
        // A Unix shell is never started with arguments (see `staging::Launch`).
        #[cfg(not(windows))]
        debug_assert!(launch_arguments.is_none());
        #[cfg(not(windows))]
        let (master, child) = {
            let pty = native_pty_system();
            let pair = pty
                .openpty(clamp_size(cols, rows))
                .map_err(|e| EngineError::Other(format!("could not open a pty: {e}")))?;
            let mut cmd = CommandBuilder::new(&shell);
            if !cfg!(windows) {
                cmd.arg("-l"); // login shell — the user's real PATH/profile
            }
            cmd.cwd(cwd);
            cmd.env_remove("HARNESS_IPC_TOKEN");
            cmd.env_remove("HARNESS_AGENT_TERMINAL_TOKEN");
            cmd.env_remove("HARNESS_SANDBOX_TOKEN_FILE");
            cmd.env_remove("HARNESS_EDGE_TOKEN");
            cmd.env("TERM", "xterm-256color");
            cmd.env("COLORTERM", "truecolor");
            cmd.env("TERM_PROGRAM", "Harness");
            for (name, value) in environment {
                cmd.env(name, value);
            }
            if let Some(script) = initial_script.as_ref() {
                cmd.env(staging::SCRIPT_ENV, script.path());
            }
            let child = pair
                .slave
                .spawn_command(cmd)
                .map_err(|e| EngineError::Other(format!("could not spawn {shell_name}: {e}")))?;
            drop(pair.slave);
            (pair.master, child)
        };
        self.attach(cwd, shell_name, master, child, initial_script, bootstrap)
    }

    fn check_room(&self, cwd: &str) -> Result<(), EngineError> {
        if lock(&self.inner.sessions).len() >= MAX_TERMINALS {
            return Err(EngineError::Other(format!(
                "Too many open terminals (maximum {MAX_TERMINALS})"
            )));
        }
        if !std::fs::metadata(cwd).map(|m| m.is_dir()).unwrap_or(false) {
            return Err(EngineError::Other(
                "Session working directory is unavailable".into(),
            ));
        }

        Ok(())
    }

    /// Spawn the reviewed argv directly, without a login shell or inherited
    /// credentials. The caller owns the local-only approval and access policy.
    #[cfg(unix)]
    pub(crate) fn open_agent_command(
        &self,
        cwd: &str,
        argv: &[String],
    ) -> Result<TerminalSession, EngineError> {
        self.check_room(cwd)?;
        let pair = native_pty_system()
            .openpty(clamp_size(80, 24))
            .map_err(|e| EngineError::Other(format!("could not open a pty: {e}")))?;
        let mut cmd = CommandBuilder::new(&argv[0]);
        cmd.args(&argv[1..]);
        cmd.cwd(cwd);
        cmd.env_clear();
        if let Some(home) = std::env::var_os("HOME") {
            cmd.env("HOME", home);
        }
        cmd.env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin");
        cmd.env("TERM", "xterm-256color");
        let child = pair.slave.spawn_command(cmd).map_err(|e| {
            EngineError::Other(format!("Could not start the approved command: {e}"))
        })?;
        drop(pair.slave);
        self.attach(cwd, "agent".into(), pair.master, child, None, None)
    }

    pub(crate) fn contains(&self, id: &str) -> bool {
        lock(&self.inner.sessions).contains_key(id)
    }

    fn attach(
        &self,
        cwd: &str,
        shell_name: String,
        master: Box<dyn portable_pty::MasterPty + Send>,
        mut child: Box<dyn portable_pty::Child + Send + Sync>,
        initial_script: Option<InitialScript>,
        bootstrap: Option<String>,
    ) -> Result<TerminalSession, EngineError> {
        #[cfg(windows)]
        let killer = child.clone_killer();
        #[cfg(not(windows))]
        let watch = ChildWatch::new(child.process_id());
        let reader = master
            .try_clone_reader()
            .map_err(|e| EngineError::Other(format!("pty reader: {e}")))?;
        let writer = master
            .take_writer()
            .map_err(|e| EngineError::Other(format!("pty writer: {e}")))?;

        let id = new_id();
        let session = Arc::new(Mutex::new(LiveTerminal {
            initial_script,
            master: Some(master),
            writer: Some(writer),
            #[cfg(windows)]
            killer,
            #[cfg(not(windows))]
            child: watch.clone(),
            #[cfg(windows)]
            reader_thread: None,
            #[cfg(windows)]
            cleanup: None,
            subscribers: Vec::new(),
            replay: VecDeque::new(),
            replay_bytes: 0,
            seq: 0,
            last_active_at: std::time::Instant::now(),
            exited: false,
            cwd: std::path::PathBuf::from(cwd),
        }));
        lock(&self.inner.sessions).insert(id.clone(), session.clone());

        // Raw PTY bytes: blocking reader thread → batcher task (12ms windows).
        let (raw_tx, raw_rx) = pty_pipe();
        let reader_thread = std::thread::Builder::new()
            .name(format!("pty-read-{id}"))
            .spawn(move || read_pty(reader, raw_tx))
            .map_err(|e| {
                #[cfg(windows)]
                {
                    lock(&self.inner.sessions).remove(&id);
                    dispose([session.clone()]);
                }
                EngineError::Other(format!("pty reader thread: {e}"))
            })?;
        #[cfg(windows)]
        {
            lock(&session).reader_thread = Some(reader_thread);
        }
        #[cfg(not(windows))]
        drop(reader_thread);
        // A dedicated thread, never Tokio's blocking pool: a shell can outlive
        // every request, and a pool worker parked on it would hold runtime
        // shutdown (and other process pipes) until the shell exits.
        let wait = {
            let (tx, rx) = tokio::sync::oneshot::channel();
            std::thread::Builder::new()
                .name(format!("pty-wait-{id}"))
                .spawn(move || {
                    #[cfg(not(windows))]
                    let status = watch.wait(child.as_mut());
                    #[cfg(windows)]
                    let status = child.wait();
                    let _ = tx.send(status);
                })
                .map_err(|e| {
                    lock(&self.inner.sessions).remove(&id);
                    dispose([session.clone()]);
                    EngineError::Other(format!("pty wait thread: {e}"))
                })?;
            tokio::spawn(async move { rx.await.map_err(std::io::Error::other)? })
        };
        tokio::spawn(pump_output(Arc::downgrade(&session), raw_rx, wait));

        if let Some(bootstrap) = bootstrap
            && let Err(err) = self.write_bytes(&id, bootstrap.as_bytes())
        {
            let _ = self.close(&id);
            return Err(err);
        }

        Ok(TerminalSession {
            id,
            cwd: cwd.to_string(),
            shell: shell_name,
        })
    }

    fn session(&self, terminal_id: &str) -> Result<Arc<Mutex<LiveTerminal>>, EngineError> {
        lock(&self.inner.sessions)
            .get(terminal_id)
            .cloned()
            .ok_or_else(|| EngineError::Other("Terminal not found".into()))
    }

    /// Replay (from `after_seq`, bounded 1MB window) then live tail. The stream
    /// ends after `Exit`; detaching (dropping the stream) leaves the PTY running.
    /// A subscriber that falls more than [`MAX_SUBSCRIBER_BACKLOG_BYTES`] behind
    /// loses its oldest output and is shown a notice where it was dropped.
    pub fn subscribe(
        &self,
        terminal_id: &str,
        after_seq: Option<u64>,
    ) -> Result<TerminalSubscription, EngineError> {
        let session = self.session(terminal_id)?;
        let mut session = lock(&session);
        session.last_active_at = std::time::Instant::now();
        let (tx, rx) = subscription();
        let after = after_seq.unwrap_or(0);
        for event in &session.replay {
            if event_seq(event) > after {
                tx.send(event.clone());
            }
        }
        if !session.exited {
            session.subscribers.push(tx);
        }
        // On an exited session `tx` drops here: the stream ends after the replay.
        Ok(rx)
    }

    /// Write input bytes; `data` is base64 (matching `Data` events), with a plain
    /// UTF-8 fallback for lenient callers.
    pub fn write(&self, terminal_id: &str, data: &str) -> Result<(), EngineError> {
        let bytes = BASE64
            .decode(data)
            .unwrap_or_else(|_| data.as_bytes().to_vec());
        self.write_bytes(terminal_id, &bytes)
    }

    /// Write trusted host-side bytes without applying the RPC base64 decoder.
    pub fn write_bytes(&self, terminal_id: &str, bytes: &[u8]) -> Result<(), EngineError> {
        if bytes.len() > MAX_INPUT_BYTES {
            return Err(EngineError::Other("Terminal input is too large".into()));
        }
        let session = self.session(terminal_id)?;
        let mut session = lock(&session);
        if session.exited {
            return Err(EngineError::Other("Terminal has exited".into()));
        }
        session.last_active_at = std::time::Instant::now();
        let writer = session
            .writer
            .as_mut()
            .ok_or_else(|| EngineError::Other("Terminal has exited".into()))?;
        writer
            .write_all(&bytes)
            .and_then(|_| writer.flush())
            .map_err(|e| EngineError::Other(format!("Terminal write failed: {e}")))
    }

    pub fn resize(&self, terminal_id: &str, cols: u16, rows: u16) -> Result<(), EngineError> {
        let session = self.session(terminal_id)?;
        let mut session = lock(&session);
        session.last_active_at = std::time::Instant::now();
        if session.exited {
            return Ok(());
        }
        let Some(master) = session.master.as_ref() else {
            return Ok(());
        };
        master
            .resize(clamp_size(cols, rows))
            .map_err(|e| EngineError::Other(format!("Terminal resize failed: {e}")))
    }

    /// Kill the shell (if still running) and drop the session + replay buffer.
    /// On Unix this returns once the shell is reaped, or after a bounded
    /// escalation to SIGKILL (about three seconds at most).
    pub fn close(&self, terminal_id: &str) -> Result<(), EngineError> {
        let session = lock(&self.inner.sessions)
            .remove(terminal_id)
            .ok_or_else(|| EngineError::Other("Terminal not found".into()))?;
        if dispose([session]) {
            Ok(())
        } else {
            Err(EngineError::Other(
                "Windows terminal reader did not finish cleanup".into(),
            ))
        }
    }

    /// Any live PTY (the reaper prunes exited ones) — restarts kill shells, so
    /// the auto-updater waits for none.
    pub fn any_open(&self) -> bool {
        !lock(&self.inner.sessions).is_empty()
    }

    /// The start folder of every terminal this engine holds, exited ones the
    /// reaper hasn't pruned yet included.
    pub fn open_cwds(&self) -> Vec<std::path::PathBuf> {
        let sessions: Vec<_> = lock(&self.inner.sessions).values().cloned().collect();
        sessions
            .iter()
            .map(|session| lock(session).cwd.clone())
            .collect()
    }

    /// Engine shutdown: kill every live shell.
    pub fn shutdown(&self) {
        let sessions: Vec<_> = lock(&self.inner.sessions).drain().map(|(_, s)| s).collect();
        dispose(sessions);
    }
}

/// End sessions already removed from the map: detach their subscribers, drop
/// their action scripts and kill their shells. On Unix the shells are
/// terminated together with bounded escalation and reaped (see
/// [`terminate_shells`]). False when Windows cleanup did not finish.
fn dispose(sessions: impl IntoIterator<Item = Arc<Mutex<LiveTerminal>>>) -> bool {
    #[cfg(not(windows))]
    let mut shells = Vec::new();
    #[allow(unused_mut)]
    let mut finished = true;
    for session in sessions {
        let mut session = lock(&session);
        session.subscribers.clear();
        #[cfg(windows)]
        {
            if !session.exited
                && let Err(err) = session.killer.kill()
            {
                tracing::debug!(error = %err, "terminal kill failed (already exited?)");
            }
        }
        #[cfg(not(windows))]
        {
            session.initial_script.take();
            shells.push(session.child.clone());
        }
        #[cfg(windows)]
        {
            // Delete the script once the shell is gone: cmd.exe reopens a
            // batch file for each line, and an open file cannot be removed.
            let script = session.initial_script.take();
            let cleanup = windows::Cleanup::start(&mut session);
            drop(session);
            if !cleanup.wait(Duration::from_secs(5)) {
                tracing::warn!("Windows terminal cleanup did not acknowledge completion");
                finished = false;
            }
            drop(script);
        }
    }
    #[cfg(not(windows))]
    terminate_shells(&shells);
    finished
}

/// Blocking PTY reader: forwards raw chunks until EOF. A closed PTY reads as an
/// error on some platforms (EIO on Linux once the shell exits) — both end the loop.
/// PTY output handed from the blocking reader thread to the async pump. A
/// flood arrives as many small reads (the macOS PTY returns ~1KB at a time);
/// rather than one channel message and cross-thread wakeup per read, the
/// reader appends to a single buffer and wakes the pump only when that buffer
/// goes from empty to non-empty. The pump takes everything at once.
/// The buffer holds at most [`PTY_PIPE_CAP`] bytes; past that the reader waits.
struct PtyPipe {
    state: Mutex<PtyPipeState>,
    ready: tokio::sync::Notify,
    /// Signalled when the pump drains the buffer or goes away.
    room: Condvar,
}

#[derive(Default)]
struct PtyPipeState {
    buf: Vec<u8>,
    closed: bool,
    receiver_gone: bool,
    /// Set while the pump cannot drain (Windows ConPTY close waits on the reader).
    uncapped: bool,
}

#[derive(Debug, PartialEq, Eq)]
enum PushError {
    /// The chunk would take the buffer past [`PTY_PIPE_CAP`]; nothing was buffered.
    Full,
    /// The pump is gone.
    Closed,
}

struct PtyWriter(Arc<PtyPipe>);
struct PtyReceiver(Arc<PtyPipe>);

fn pty_pipe() -> (PtyWriter, PtyReceiver) {
    let pipe = Arc::new(PtyPipe {
        state: Mutex::new(PtyPipeState::default()),
        ready: tokio::sync::Notify::new(),
        room: Condvar::new(),
    });
    (PtyWriter(pipe.clone()), PtyReceiver(pipe))
}

impl PtyWriter {
    /// Append output, or refuse the whole chunk if it does not fit under the cap.
    fn push(&self, bytes: &[u8]) -> Result<(), PushError> {
        let wake = {
            let mut state = lock(&self.0.state);
            if state.receiver_gone {
                return Err(PushError::Closed);
            }
            if !state.uncapped && state.buf.len() + bytes.len() > PTY_PIPE_CAP {
                return Err(PushError::Full);
            }
            let wake = state.buf.is_empty();
            state.buf.extend_from_slice(bytes);
            wake
        };
        if wake {
            // notify_one stores a permit when nobody waits yet: never lost.
            self.0.ready.notify_one();
        }
        Ok(())
    }

    /// Block until `len` more bytes fit; false once the pump is gone.
    fn wait_for_room(&self, len: usize) -> bool {
        let state = self
            .0
            .room
            .wait_while(lock(&self.0.state), |state| {
                !state.receiver_gone && !state.uncapped && state.buf.len() + len > PTY_PIPE_CAP
            })
            .unwrap_or_else(PoisonError::into_inner);
        !state.receiver_gone
    }
}

impl Drop for PtyWriter {
    fn drop(&mut self) {
        lock(&self.0.state).closed = true;
        self.0.ready.notify_one();
    }
}

impl PtyReceiver {
    /// Everything buffered since the last call, or `None` once the reader
    /// has finished and the buffer is drained.
    async fn recv(&mut self) -> Option<Vec<u8>> {
        loop {
            {
                let mut state = lock(&self.0.state);
                if !state.buf.is_empty() {
                    let chunk = std::mem::take(&mut state.buf);
                    self.0.room.notify_all();
                    return Some(chunk);
                }
                if state.closed {
                    return None;
                }
            }
            self.0.ready.notified().await;
        }
    }

    /// Lift the cap for good: the pump is about to stop draining while
    /// something it waits for depends on the reader finishing.
    #[cfg(windows)]
    fn uncap(&self) {
        lock(&self.0.state).uncapped = true;
        self.0.room.notify_all();
    }
}

impl Drop for PtyReceiver {
    fn drop(&mut self) {
        lock(&self.0.state).receiver_gone = true;
        self.0.room.notify_all();
    }
}

fn read_pty(mut reader: Box<dyn Read + Send>, tx: PtyWriter) {
    let mut buf = vec![0u8; PTY_READ_CHUNK];
    loop {
        let n = match reader.read(&mut buf) {
            Ok(0) | Err(_) => break,
            Ok(n) => n,
        };
        // A full pipe refuses the chunk: wait for the pump to drain instead of
        // dropping output or growing the buffer. The shell then blocks on its
        // own writes, which is the backpressure.
        let delivered = loop {
            match tx.push(&buf[..n]) {
                Ok(()) => break true,
                Err(PushError::Full) => {
                    if !tx.wait_for_room(n) {
                        break false;
                    }
                }
                Err(PushError::Closed) => break false,
            }
        };
        if !delivered {
            // ConPTY must finish writing even when the output pump is
            // gone; stopping this reader can deadlock ClosePseudoConsole.
            #[cfg(not(windows))]
            break;
        }
    }
}

/// Batches raw chunks into `Data` events every [`TERMINAL_OUTPUT_BATCH_MS`].
/// ConPTY keeps its output pipe open while the pseudoconsole handle is alive, even after
/// the child exits, so child wait and output reads must be driven concurrently. Once the
/// child is gone we close the PTY handles, drain its final buffered output, then emit `Exit`.
/// Holds only a weak session handle so a closed terminal tears this task down.
async fn pump_output(
    session: Weak<Mutex<LiveTerminal>>,
    mut raw_rx: PtyReceiver,
    mut wait: tokio::task::JoinHandle<Result<portable_pty::ExitStatus, std::io::Error>>,
) {
    let batch = Duration::from_millis(TERMINAL_OUTPUT_BATCH_MS);
    let emit = |buffer: Vec<u8>| -> bool {
        let Some(session) = session.upgrade() else {
            return false;
        };
        let mut session = lock(&session);
        let seq = session.next_seq();
        session.emit(TerminalEvent::Data {
            seq,
            data: BASE64.encode(&buffer),
        });
        true
    };

    // Start a batch only when output arrives; idle terminals need no timer.
    let flush = tokio::time::sleep(batch);
    tokio::pin!(flush);
    let mut buffer = Vec::new();
    let mut raw_open = true;
    let mut exit_code = None;

    while raw_open || exit_code.is_none() {
        tokio::select! {
            chunk = raw_rx.recv(), if raw_open => match chunk {
                Some(chunk) => {
                    if buffer.is_empty() {
                        flush.as_mut().reset(tokio::time::Instant::now() + batch);
                        buffer = chunk;
                    } else {
                        buffer.extend_from_slice(&chunk);
                    }
                    // A flood fills a batch before its timer: emit now, so one
                    // event stays small next to a subscriber's backlog cap.
                    if buffer.len() >= PTY_PIPE_CAP && !emit(std::mem::take(&mut buffer)) {
                        return;
                    }
                },
                None => raw_open = false,
            },
            result = &mut wait, if exit_code.is_none() => {
                exit_code = Some(match result {
                    Ok(Ok(status)) => status.exit_code() as i32,
                    Ok(Err(err)) => {
                        tracing::debug!(error = %err, "terminal wait failed");
                        -1
                    }
                    Err(err) => {
                        tracing::debug!(error = %err, "terminal wait task failed");
                        -1
                    }
                });

                let Some(session) = session.upgrade() else {
                    return;
                };
                #[cfg(windows)]
                {
                    // ConPTY close below waits for the reader, and this task
                    // stops draining while it waits: the reader must not wait
                    // for room meanwhile. The remaining output is finite.
                    raw_rx.uncap();
                    let cleanup = windows::Cleanup::start(&mut lock(&session));
                    if !cleanup.wait_async().await {
                        tracing::warn!("Windows terminal cleanup failed");
                    }
                }
                #[cfg(not(windows))]
                {
                    let (master, writer) = {
                        let mut session = lock(&session);
                        (session.master.take(), session.writer.take())
                    };
                    let _ = tokio::task::spawn_blocking(move || {
                        drop(writer);
                        drop(master);
                    }).await;
                }
            }
            _ = &mut flush, if !buffer.is_empty() => {
                if !emit(std::mem::take(&mut buffer)) {
                    return;
                }
            }
        }
    }

    if !buffer.is_empty() && !emit(buffer) {
        return;
    }
    if let Some(session) = session.upgrade() {
        let mut session = lock(&session);
        let seq = session.next_seq();
        session.emit(TerminalEvent::Exit {
            seq,
            exit_code: exit_code.unwrap_or(-1),
            signal: None,
        });
    }
}

/// Live shells never expire on idleness — a detached session is the user's running
/// process. Only EXITED sessions are swept after [`EXITED_TTL`]: they're inert
/// replay buffers held so a returning viewer can show the tail + exit status.
async fn reaper_task(inner: Weak<TerminalsInner>) {
    let mut tick = tokio::time::interval(REAPER_INTERVAL);
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    tick.tick().await; // consume the immediate first tick
    loop {
        tick.tick().await;
        let Some(inner) = inner.upgrade() else { break };
        let mut sessions = lock(&inner.sessions);
        sessions.retain(|_, session| {
            let session = lock(session);
            !(session.exited && session.last_active_at.elapsed() > EXITED_TTL)
        });
    }
}

#[cfg(all(test, windows))]
mod windows_tests {
    use std::path::{Path, PathBuf};
    use std::time::Duration;

    use base64::Engine as _;
    use base64::engine::general_purpose::STANDARD as BASE64;
    use harness_proto::TerminalEvent;

    use super::Terminals;

    const EVENT_TIMEOUT: Duration = Duration::from_secs(30);
    const PROCESS_TIMEOUT: Duration = Duration::from_secs(10);

    #[test]
    fn conpty_close_joins_natural_cleanup_without_blocking_pool_capacity() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .max_blocking_threads(1)
            .build()
            .unwrap();
        runtime.block_on(async {
            // Hold the entire blocking pool before launch. Windows shell launch,
            // exit observation, console close and reader join must still progress.
            let (release_pool, pool_gate) = std::sync::mpsc::channel();
            let (started, pool_started) = tokio::sync::oneshot::channel();
            let blocker = tokio::task::spawn_blocking(move || {
                let _ = started.send(());
                let _ = pool_gate.recv_timeout(Duration::from_secs(20));
            });
            pool_started.await.unwrap();
            let tmp = tempfile::tempdir().unwrap();
            let terminals = Terminals::new();
            let terminal = terminals
                .open_with_shell(
                    tmp.path().to_str().unwrap(),
                    80,
                    24,
                    Some(powershell().to_str().unwrap()),
                )
                .unwrap();
            let session = terminals.session(&terminal.id).unwrap();
            let (release_reader, reader_gate) = std::sync::mpsc::channel();
            let (drained, reader_drained) = tokio::sync::oneshot::channel();
            {
                let mut live = super::lock(&session);
                let reader = live.reader_thread.take().unwrap();
                // Keep reader completion pending after real ConPTY EOF. This
                // exposes the resource-transferred-but-not-finished interval.
                live.reader_thread = Some(std::thread::spawn(move || {
                    reader.join().unwrap();
                    let _ = drained.send(());
                    let _ = reader_gate.recv_timeout(Duration::from_secs(20));
                }));
            }
            write_line(&terminals, &terminal.id, "exit 0");
            tokio::time::timeout(EVENT_TIMEOUT, reader_drained)
                .await
                .unwrap()
                .unwrap();
            {
                let live = super::lock(&session);
                assert!(
                    live.master.is_none() && live.writer.is_none() && live.reader_thread.is_none()
                );
                assert!(!live.cleanup.as_ref().unwrap().wait(Duration::ZERO));
            }
            let (close_started, close_start) = tokio::sync::oneshot::channel();
            let (done, mut closed) = tokio::sync::oneshot::channel();
            let close_thread = std::thread::spawn(move || {
                let _ = close_started.send(());
                let _ = done.send(terminals.close(&terminal.id));
            });
            close_start.await.unwrap();
            let premature = tokio::time::timeout(Duration::from_millis(250), &mut closed).await;
            // Release gates before asserting, including on the regression path.
            release_reader.send(()).unwrap();
            release_pool.send(()).unwrap();
            blocker.await.unwrap();
            assert!(
                premature.is_err(),
                "close acknowledged an unfinished reader join"
            );
            tokio::time::timeout(Duration::from_secs(5), closed)
                .await
                .unwrap()
                .unwrap()
                .unwrap();
            close_thread.join().unwrap();
        });
    }

    fn powershell() -> PathBuf {
        let path = PathBuf::from(std::env::var_os("SystemRoot").expect("SystemRoot is set"))
            .join("System32")
            .join("WindowsPowerShell")
            .join("v1.0")
            .join("powershell.exe");
        assert!(
            path.is_file(),
            "PowerShell fixture missing: {}",
            path.display()
        );
        path
    }

    fn decoded(events: &[TerminalEvent]) -> String {
        let mut output = Vec::new();
        for event in events {
            if let TerminalEvent::Data { data, .. } = event {
                output.extend(BASE64.decode(data).expect("terminal data is base64"));
            }
        }
        String::from_utf8_lossy(&output).into_owned()
    }

    async fn collect_until(
        rx: &mut super::TerminalSubscription,
        events: &mut Vec<TerminalEvent>,
        predicate: impl Fn(&[TerminalEvent]) -> bool,
    ) {
        let deadline = tokio::time::Instant::now() + EVENT_TIMEOUT;
        while !predicate(events) {
            let event = match tokio::time::timeout_at(deadline, rx.recv()).await {
                Ok(Some(event)) => event,
                Ok(None) => panic!(
                    "terminal stream closed before predicate; transcript: {:?}",
                    decoded(events)
                ),
                Err(_) => panic!(
                    "terminal event timed out; transcript: {:?}",
                    decoded(events)
                ),
            };
            events.push(event);
        }
    }

    fn write_line(terminals: &Terminals, terminal_id: &str, command: &str) {
        terminals
            .write(terminal_id, &BASE64.encode(format!("{command}\r")))
            .expect("write PowerShell command");
    }

    fn event_seq(event: &TerminalEvent) -> u64 {
        match event {
            TerminalEvent::Data { seq, .. } | TerminalEvent::Exit { seq, .. } => *seq,
        }
    }

    fn pid_from(events: &[TerminalEvent]) -> Option<u32> {
        let transcript = decoded(events);
        transcript.rsplit("PID:").find_map(|suffix| {
            let digits = suffix
                .chars()
                .take_while(char::is_ascii_digit)
                .collect::<String>();
            (!digits.is_empty() && suffix[digits.len()..].starts_with(":END"))
                .then(|| digits.parse().expect("numeric PowerShell pid"))
        })
    }

    async fn process_exists(pid: u32) -> bool {
        let command = format!(
            "if (Get-Process -Id {pid} -ErrorAction SilentlyContinue) {{ exit 0 }} else {{ exit 1 }}"
        );
        tokio::time::timeout(
            Duration::from_secs(3),
            tokio::process::Command::new(powershell())
                .args([
                    "-NoLogo",
                    "-NoProfile",
                    "-NonInteractive",
                    "-Command",
                    &command,
                ])
                .status(),
        )
        .await
        .expect("process probe completed before deadline")
        .expect("process probe launched")
        .success()
    }

    async fn wait_for_process_exit(pid: u32) {
        let deadline = tokio::time::Instant::now() + PROCESS_TIMEOUT;
        while process_exists(pid).await {
            assert!(
                tokio::time::Instant::now() < deadline,
                "PowerShell child {pid} survived terminal cleanup"
            );
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    }

    /// Wait until PowerShell finishes printing its interactive prompt before
    /// writing commands into ConPTY stdin. Writing immediately after launch can
    /// race PSReadLine initialization on busy runners and drop the first line.
    async fn wait_for_powershell_prompt(
        rx: &mut super::TerminalSubscription,
        events: &mut Vec<TerminalEvent>,
    ) {
        collect_until(rx, events, |events| {
            let output = decoded(events);
            output.contains("PS ") && output.contains('>')
        })
        .await;
    }

    async fn open_pid_fixture(cwd: &Path) -> (Terminals, String, u32) {
        let terminals = Terminals::new();
        let shell = powershell();
        let session = terminals
            .open_with_shell(
                &cwd.to_string_lossy(),
                80,
                24,
                Some(&shell.to_string_lossy()),
            )
            .expect("open PowerShell in ConPTY");
        let mut rx = terminals.subscribe(&session.id, None).expect("subscribe");
        let mut events = Vec::new();
        wait_for_powershell_prompt(&mut rx, &mut events).await;
        write_line(
            &terminals,
            &session.id,
            "[Console]::WriteLine(('PID:{0}:END' -f $PID))",
        );
        collect_until(&mut rx, &mut events, |events| pid_from(events).is_some()).await;
        let pid = pid_from(&events).expect("PowerShell reported its pid");
        assert!(process_exists(pid).await, "PowerShell child is running");
        (terminals, session.id, pid)
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn conpty_unicode_cwd_resize_replay_and_exit() {
        let tmp = tempfile::tempdir().expect("tempdir");
        let cwd = tmp.path().join("conpty-cwd-雪");
        std::fs::create_dir(&cwd).expect("Unicode cwd");
        let terminals = Terminals::new();
        let shell = powershell();
        let session = terminals
            .open_with_shell(
                &cwd.to_string_lossy(),
                80,
                24,
                Some(&shell.to_string_lossy()),
            )
            .expect("open PowerShell in ConPTY");
        assert_eq!(session.cwd, cwd.to_string_lossy());
        assert_eq!(session.shell.to_ascii_lowercase(), "powershell.exe");

        let mut live = terminals.subscribe(&session.id, None).expect("subscribe");
        let mut first_events = Vec::new();
        wait_for_powershell_prompt(&mut live, &mut first_events).await;
        write_line(
            &terminals,
            &session.id,
            "[Console]::OutputEncoding = [Text.UTF8Encoding]::new(); [Console]::WriteLine(('UNICODE:{0}{1}' -f [char]0x96EA,[char]0x2603)); [Console]::WriteLine(('CWD:{0}' -f (Split-Path -Leaf (Get-Location))))",
        );
        collect_until(&mut live, &mut first_events, |events| {
            let output = decoded(events);
            output.contains("UNICODE:雪☃") && output.contains("CWD:conpty-cwd-雪")
        })
        .await;

        terminals
            .resize(&session.id, 111, 37)
            .expect("resize ConPTY");
        write_line(
            &terminals,
            &session.id,
            "[Console]::WriteLine(('SIZE:{0}x{1}' -f [Console]::WindowWidth,[Console]::WindowHeight))",
        );
        collect_until(&mut live, &mut first_events, |events| {
            decoded(events).contains("SIZE:111x37")
        })
        .await;
        let last_seen = first_events
            .iter()
            .map(event_seq)
            .max()
            .expect("at least one terminal event");

        drop(live);
        let mut replay = terminals
            .subscribe(&session.id, None)
            .expect("full replay subscribe");
        let mut replayed = Vec::new();
        collect_until(&mut replay, &mut replayed, |events| {
            let output = decoded(events);
            output.contains("UNICODE:雪☃")
                && output.contains("CWD:conpty-cwd-雪")
                && output.contains("SIZE:111x37")
        })
        .await;
        assert_eq!(event_seq(replayed.first().expect("replayed event")), 1);
        drop(replay);

        let mut resumed = terminals
            .subscribe(&session.id, Some(last_seen))
            .expect("resume subscribe");
        write_line(
            &terminals,
            &session.id,
            "[Console]::WriteLine(('AFTER:{0}' -f (6 * 7)))",
        );
        let mut resumed_events = Vec::new();
        collect_until(&mut resumed, &mut resumed_events, |events| {
            decoded(events).contains("AFTER:42")
        })
        .await;
        assert!(
            resumed_events
                .iter()
                .all(|event| event_seq(event) > last_seen)
        );
        assert!(!decoded(&resumed_events).contains("UNICODE:雪☃"));

        write_line(&terminals, &session.id, "exit 7");
        collect_until(&mut resumed, &mut resumed_events, |events| {
            events
                .iter()
                .any(|event| matches!(event, TerminalEvent::Exit { .. }))
        })
        .await;
        assert!(matches!(
            resumed_events.last(),
            Some(TerminalEvent::Exit { exit_code: 7, .. })
        ));
        assert!(
            tokio::time::timeout(EVENT_TIMEOUT, resumed.recv())
                .await
                .expect("stream closure before deadline")
                .is_none(),
            "stream closes after Exit"
        );
        terminals
            .close(&session.id)
            .expect("remove exited terminal");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn close_and_final_owner_drop_kill_conpty_children() {
        let tmp = tempfile::tempdir().expect("tempdir");

        let (terminals, terminal_id, close_pid) = open_pid_fixture(tmp.path()).await;
        terminals.close(&terminal_id).expect("close live terminal");
        wait_for_process_exit(close_pid).await;

        let (terminals, _terminal_id, drop_pid) = open_pid_fixture(tmp.path()).await;
        drop(terminals);
        wait_for_process_exit(drop_pid).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn conpty_cleanup_kills_descendants_on_close_shutdown_and_drop() {
        for operation in ["close", "shutdown", "drop"] {
            let tmp = tempfile::tempdir().unwrap();
            let (terminals, id, root) = open_pid_fixture(tmp.path()).await;
            let path = tmp.path().join("descendants.txt");
            let script = format!(
                "$leaf = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList '-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 20' -WindowStyle Hidden -PassThru; [IO.File]::WriteAllText('{}', ('{{0}},{{1}}' -f $PID,$leaf.Id)); Start-Sleep -Seconds 20",
                path.to_string_lossy().replace('\'', "''")
            );
            let encoded = BASE64.encode(
                script
                    .encode_utf16()
                    .flat_map(u16::to_le_bytes)
                    .collect::<Vec<_>>(),
            );
            write_line(
                &terminals,
                &id,
                &format!(
                    "Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList '-NoProfile','-NonInteractive','-EncodedCommand','{encoded}' -WindowStyle Hidden | Out-Null"
                ),
            );
            let descendants = tokio::time::timeout(EVENT_TIMEOUT, async {
                loop {
                    if let Ok(text) = std::fs::read_to_string(&path) {
                        if let Ok(pids) = text
                            .split(',')
                            .map(str::parse::<u32>)
                            .collect::<Result<Vec<_>, _>>()
                        {
                            if pids.len() == 2 {
                                break pids;
                            }
                        }
                    }
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
            })
            .await
            .expect("terminal descendant startup");
            for &pid in &descendants {
                assert!(process_exists(pid).await);
            }
            // Keep another session alive to prove cleanup targets only this job.
            let (unrelated, other_id, other_pid) = open_pid_fixture(tmp.path()).await;
            match operation {
                "close" => terminals.close(&id).unwrap(),
                "shutdown" => terminals.shutdown(),
                _ => drop(terminals),
            }
            wait_for_process_exit(root).await;
            for pid in descendants {
                wait_for_process_exit(pid).await;
            }
            assert!(
                process_exists(other_pid).await,
                "cleanup killed an unrelated terminal"
            );
            unrelated.close(&other_id).unwrap();
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn conpty_final_output_is_drained_before_exit() {
        let tmp = tempfile::tempdir().unwrap();
        let (terminals, id, _) = open_pid_fixture(tmp.path()).await;
        let mut rx = terminals.subscribe(&id, None).unwrap();
        write_line(
            &terminals,
            &id,
            "[Console]::Write(('Z' * 131072)); [Console]::WriteLine(('FINAL' + '-TAIL')); exit 9",
        );
        let mut events = Vec::new();
        collect_until(&mut rx, &mut events, |events| {
            events
                .iter()
                .any(|e| matches!(e, TerminalEvent::Exit { .. }))
        })
        .await;
        let output = decoded(&events);
        assert!(
            output.matches('Z').count() >= 131072,
            "buffered terminal output was lost"
        );
        assert!(output.contains("FINAL-TAIL"));
        assert!(matches!(
            events.last(),
            Some(TerminalEvent::Exit { exit_code: 9, .. })
        ));
        assert!(rx.recv().await.is_none());
        terminals.close(&id).unwrap();
    }

    fn cmd() -> PathBuf {
        let path = PathBuf::from(std::env::var_os("SystemRoot").expect("SystemRoot is set"))
            .join("System32")
            .join("cmd.exe");
        assert!(
            path.is_file(),
            "cmd.exe fixture missing: {}",
            path.display()
        );
        path
    }

    /// Wait for a file the staged command writes, collecting terminal output
    /// meanwhile so a failure shows what the shell printed.
    async fn until_file(
        rx: &mut super::TerminalSubscription,
        events: &mut Vec<TerminalEvent>,
        path: &Path,
    ) -> String {
        let deadline = tokio::time::Instant::now() + EVENT_TIMEOUT;
        loop {
            if let Ok(text) = std::fs::read_to_string(path)
                && !text.is_empty()
            {
                return text;
            }
            assert!(
                tokio::time::Instant::now() < deadline,
                "{} never appeared; transcript: {:?}",
                path.display(),
                decoded(events)
            );
            match tokio::time::timeout(Duration::from_millis(100), rx.recv()).await {
                Ok(Some(event)) => events.push(event),
                Ok(None) => panic!(
                    "terminal ended before {} appeared; transcript: {:?}",
                    path.display(),
                    decoded(events)
                ),
                Err(_) => {}
            }
        }
    }

    fn staged_script(terminals: &Terminals, id: &str) -> PathBuf {
        super::lock(&terminals.session(id).unwrap())
            .initial_script
            .as_ref()
            .expect("the command was staged")
            .path()
            .to_path_buf()
    }

    /// Longer than cmd.exe's 8191-character line, as the old typed command
    /// had to be, in lines a batch file accepts.
    fn long_lines(count: usize, line: impl Fn(usize) -> String) -> String {
        let text = (0..count).map(line).collect::<Vec<_>>().join("\n");
        assert!(text.len() > 8191);
        text
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn cmd_runs_a_long_multiline_command_from_a_private_batch_file() {
        let tmp = tempfile::tempdir().unwrap();
        let cwd = tmp.path();
        let lines = long_lines(250, |i| {
            format!(">>lines.txt echo line {i:03} {}", "x".repeat(30))
        });
        let command = format!(
            "set \"HARNESS_TEST_META=a&b|c<d>e^f\"\n\
             set \"HARNESS_TEST_PERCENT=100%%\"\n\
             set \"HARNESS_TEST_BANG=wow!\"\n\
             set \"HARNESS_TEST_QUOTE=say \"hi\"\"\n\
             >\"uni-雪☃.txt\" echo snow\n\
             {lines}\n\
             set HARNESS_TEST_ > vars.txt\n\
             >done.txt echo done"
        );
        let terminals = Terminals::new();
        let session = terminals
            .open_session(
                &cwd.to_string_lossy(),
                120,
                30,
                Some(&cmd().to_string_lossy()),
                &std::collections::HashMap::new(),
                Some(&command),
            )
            .expect("open cmd.exe with a staged command");
        let script = staged_script(&terminals, &session.id);
        let dir = script.parent().unwrap().to_path_buf();
        assert_eq!(
            super::staging::script_dir_owner(&dir.file_name().unwrap().to_string_lossy()),
            Some(std::process::id())
        );
        assert_eq!(script.extension().unwrap(), "cmd");
        let mut rx = terminals.subscribe(&session.id, None).unwrap();
        let mut events = Vec::new();
        until_file(&mut rx, &mut events, &cwd.join("done.txt")).await;

        let vars = std::fs::read_to_string(cwd.join("vars.txt")).unwrap();
        for expected in [
            "HARNESS_TEST_META=a&b|c<d>e^f",
            "HARNESS_TEST_PERCENT=100%",
            "HARNESS_TEST_BANG=wow!",
            "HARNESS_TEST_QUOTE=say \"hi\"",
        ] {
            assert!(
                vars.lines().any(|line| line == expected),
                "{expected} missing from {vars:?}; transcript: {:?}",
                decoded(&events)
            );
        }
        let written = std::fs::read_to_string(cwd.join("lines.txt")).unwrap();
        assert_eq!(written.lines().count(), 250);
        assert!(written.lines().last().unwrap().starts_with("line 249 x"));
        assert!(cwd.join("uni-雪☃.txt").is_file(), "Unicode file name");
        assert!(!decoded(&events).contains("The input line is too long"));

        // The batch file ran in the interactive shell, which kept its state.
        write_line(
            &terminals,
            &session.id,
            "set HARNESS_TEST_META > persisted.txt",
        );
        let persisted = until_file(&mut rx, &mut events, &cwd.join("persisted.txt")).await;
        assert_eq!(persisted.trim_end(), "HARNESS_TEST_META=a&b|c<d>e^f");

        assert!(script.is_file());
        terminals.close(&session.id).unwrap();
        assert!(
            !script.exists() && !dir.exists(),
            "close removes the script"
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn powershell_runs_a_long_multiline_command_and_deletes_its_script() {
        let tmp = tempfile::tempdir().unwrap();
        let cwd = tmp.path();
        let lines = long_lines(250, |i| format!("  'line {i:03} {}'", "x".repeat(30)));
        let command = format!(
            "$harnessMeta = 'a&b|c<d>e^f %PATH% !x! \"q\" 100%'\n\
             [IO.File]::WriteAllText((Join-Path (Get-Location) 'meta.txt'), $harnessMeta)\n\
             New-Item -ItemType File -Path 'uni-雪☃.txt' | Out-Null\n\
             $harnessLines = @(\n{lines}\n)\n\
             [IO.File]::WriteAllLines((Join-Path (Get-Location) 'lines.txt'), [string[]]$harnessLines)\n\
             [IO.File]::WriteAllText((Join-Path (Get-Location) 'done.txt'), 'done')"
        );
        let terminals = Terminals::new();
        let session = terminals
            .open_session(
                &cwd.to_string_lossy(),
                120,
                30,
                Some(&powershell().to_string_lossy()),
                &std::collections::HashMap::new(),
                Some(&command),
            )
            .expect("open PowerShell with a staged command");
        let script = staged_script(&terminals, &session.id);
        let dir = script.parent().unwrap().to_path_buf();
        assert_eq!(script.extension().unwrap(), "ps1");
        let mut rx = terminals.subscribe(&session.id, None).unwrap();
        let mut events = Vec::new();
        until_file(&mut rx, &mut events, &cwd.join("done.txt")).await;

        assert_eq!(
            std::fs::read_to_string(cwd.join("meta.txt")).unwrap(),
            "a&b|c<d>e^f %PATH% !x! \"q\" 100%"
        );
        let written = std::fs::read_to_string(cwd.join("lines.txt")).unwrap();
        assert_eq!(written.lines().count(), 250);
        assert!(cwd.join("uni-雪☃.txt").is_file(), "Unicode file name");
        assert!(
            !script.exists(),
            "PowerShell deletes the script once it has read it"
        );

        // Dot-sourced: the shell is interactive and kept the script's variables.
        wait_for_powershell_prompt(&mut rx, &mut events).await;
        write_line(
            &terminals,
            &session.id,
            "[IO.File]::WriteAllText((Join-Path (Get-Location) 'persisted.txt'), $harnessMeta)",
        );
        let persisted = until_file(&mut rx, &mut events, &cwd.join("persisted.txt")).await;
        assert_eq!(persisted, "a&b|c<d>e^f %PATH% !x! \"q\" 100%");

        terminals.close(&session.id).unwrap();
        assert!(!dir.exists(), "close removes the script directory");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn staged_script_directory_is_private_and_removed_on_drop() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = super::windows::PrivateDir::create(tmp.path()).unwrap();
        let path = dir.path().to_path_buf();
        assert!(path.is_dir());
        let file = path.join("action.cmd");
        std::fs::write(&file, "echo synthetic").unwrap();
        // Only OWNER RIGHTS and SYSTEM on the directory, nothing inherited
        // from the parent; the file inside grants nothing to broad groups
        // (Everyone, Users, Authenticated Users).
        // .NET Framework calls, not Get-Acl: Windows PowerShell started from
        // PowerShell 7 (CI's step shell) inherits a PSModulePath whose
        // Microsoft.PowerShell.Security module it cannot load.
        let quote = |path: &Path| path.to_string_lossy().replace('\'', "''");
        let probe = format!(
            "$sid = [Security.Principal.SecurityIdentifier]; \
             $dir = [IO.Directory]::GetAccessControl('{}'); \
             $dirSids = @($dir.GetAccessRules($true, $true, $sid) | ForEach-Object {{ $_.IdentityReference.Value }}); \
             $fileSids = @([IO.File]::GetAccessControl('{}').GetAccessRules($true, $true, $sid) | ForEach-Object {{ $_.IdentityReference.Value }}); \
             $private = $dir.AreAccessRulesProtected -and $dirSids.Count -gt 0 -and -not ($dirSids | Where-Object {{ $_ -notin 'S-1-3-4','S-1-5-18' }}); \
             $narrow = $fileSids.Count -gt 0 -and -not ($fileSids | Where-Object {{ $_ -in 'S-1-1-0','S-1-5-32-545','S-1-5-11' }}); \
             Write-Host ('dir: ' + ($dirSids -join ',') + ' file: ' + ($fileSids -join ',')); \
             if ($private -and $narrow) {{ exit 0 }} else {{ exit 1 }}",
            quote(&path),
            quote(&file)
        );
        let status = tokio::process::Command::new(powershell())
            .env_remove("PSModulePath")
            .args([
                "-NoLogo",
                "-NoProfile",
                "-NonInteractive",
                "-Command",
                &probe,
            ])
            .status()
            .await
            .unwrap();
        assert!(status.success(), "the directory must not inherit access");
        drop(dir);
        assert!(!path.exists());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn process_liveness_tells_a_running_engine_from_a_finished_one() {
        assert!(super::windows::process_is_alive(std::process::id()));
        let mut child = std::process::Command::new(cmd())
            .args(["/d", "/c", "exit 0"])
            .spawn()
            .unwrap();
        let pid = child.id();
        child.wait().unwrap();
        drop(child);
        assert!(!super::windows::process_is_alive(pid));
    }
}

#[cfg(all(test, unix))]
mod initial_command_tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[tokio::test]
    async fn long_command_survives_delayed_shell_startup_and_script_is_cleaned_up() {
        let root = tempfile::tempdir().unwrap();
        let terminals = Terminals::new();
        for shell in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            if !std::path::Path::new(shell).exists() {
                continue;
            }
            // Deliberately leave the PTY in canonical mode while the bootstrap
            // is written, instead of relying on a scheduler-dependent race.
            let wrapper = root.path().join("slow-shell");
            std::fs::write(
                &wrapper,
                format!("#!/bin/sh\nsleep 0.2\nexec {shell} \"$@\"\n"),
            )
            .unwrap();
            std::fs::set_permissions(&wrapper, std::fs::Permissions::from_mode(0o700)).unwrap();
            let output = root.path().join("result");
            let payload = "a".repeat(6000);
            let command = format!("printf '%s' '{payload}' > result");
            let session = terminals
                .open_session(
                    root.path().to_str().unwrap(),
                    80,
                    24,
                    wrapper.to_str(),
                    &HashMap::new(),
                    Some(&command),
                )
                .unwrap();
            let script = lock(&terminals.session(&session.id).unwrap())
                .initial_script
                .as_ref()
                .unwrap()
                .path()
                .to_path_buf();
            assert_eq!(std::fs::read_to_string(&script).unwrap(), command);
            assert_eq!(
                std::fs::metadata(&script).unwrap().permissions().mode() & 0o077,
                0
            );
            tokio::time::timeout(Duration::from_secs(10), async {
                loop {
                    if std::fs::read(&output).ok().as_deref() == Some(payload.as_bytes()) {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
            })
            .await
            .unwrap_or_else(|_| panic!("long command did not execute in {shell}"));
            terminals.close(&session.id).unwrap();
            assert!(
                !script.exists(),
                "closing the terminal must remove the script"
            );
            std::fs::remove_file(output).unwrap();
        }
        assert!(!terminals.any_open());
    }

    #[tokio::test]
    async fn initial_script_is_removed_on_shell_exit_and_spawn_failure() {
        let root = tempfile::tempdir().unwrap();
        let terminals = Terminals::new();
        let session = terminals
            .open_session(
                root.path().to_str().unwrap(),
                80,
                24,
                Some("/bin/sh"),
                &HashMap::new(),
                Some("sleep 0.1; exit 7"),
            )
            .unwrap();
        let script = lock(&terminals.session(&session.id).unwrap())
            .initial_script
            .as_ref()
            .unwrap()
            .path()
            .to_path_buf();
        let mut rx = terminals.subscribe(&session.id, None).unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            while let Some(event) = rx.recv().await {
                if matches!(event, TerminalEvent::Exit { .. }) {
                    break;
                }
            }
        })
        .await
        .unwrap();
        assert!(!script.exists());
        terminals.close(&session.id).unwrap();
        assert!(
            terminals
                .open_session(
                    root.path().to_str().unwrap(),
                    80,
                    24,
                    Some("/nonexistent/harness-test-shell"),
                    &HashMap::new(),
                    Some("echo test"),
                )
                .is_err()
        );
        assert!(!terminals.any_open());
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn pty_scrubs_engine_and_sandbox_tokens_from_shell_env() {
        let root = tempfile::tempdir().unwrap();
        let terminals = Terminals::new();
        let output = root.path().join("env.out");
        let mut env = HashMap::new();
        env.insert("HARNESS_SAFE_VAR".to_string(), "ok".to_string());
        // SAFETY: isolated test checking child PTY env scrubbing.
        unsafe {
            std::env::set_var("HARNESS_IPC_TOKEN", "secret-ipc-tok");
            std::env::set_var("HARNESS_SANDBOX_TOKEN_FILE", "/secret/tok");
            std::env::set_var("HARNESS_EDGE_TOKEN", "secret-edge-tok");
        }
        let session = terminals
            .open_session(
                root.path().to_str().unwrap(),
                80,
                24,
                Some("/bin/sh"),
                &env,
                Some("printf '%s|%s|%s|%s' \"$HARNESS_SAFE_VAR\" \"$HARNESS_IPC_TOKEN\" \"$HARNESS_SANDBOX_TOKEN_FILE\" \"$HARNESS_EDGE_TOKEN\" > env.out; exit 0"),
            )
            .unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                if let Ok(text) = std::fs::read_to_string(&output)
                    && !text.is_empty()
                {
                    break text;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .expect("pty command finished");
        assert_eq!(std::fs::read_to_string(&output).unwrap(), "ok|||");
        terminals.close(&session.id).unwrap();
    }
}

#[cfg(test)]
mod pty_pipe_tests {
    use super::*;

    #[tokio::test]
    async fn pty_pipe_coalesces_reads_and_closes_after_draining() {
        let (tx, mut rx) = pty_pipe();
        let reader = std::thread::spawn(move || {
            for chunk in [b"ab".as_slice(), b"cd", b"ef"] {
                assert_eq!(tx.push(chunk), Ok(()));
            }
            // tx drops here: the pipe closes after the buffered bytes.
        });
        reader.join().unwrap();
        assert_eq!(
            rx.recv().await.as_deref(),
            Some(b"abcdef".as_slice()),
            "one wake for three reads"
        );
        assert_eq!(rx.recv().await, None);
    }

    #[tokio::test]
    async fn pty_pipe_wakes_a_waiting_pump_and_stops_the_reader_when_it_goes() {
        let (tx, mut rx) = pty_pipe();
        let waiter = tokio::spawn(async move {
            let first = rx.recv().await;
            (first, rx)
        });
        tokio::task::yield_now().await;
        assert_eq!(tx.push(b"late"), Ok(()));
        let (first, rx) = waiter.await.unwrap();
        assert_eq!(first.as_deref(), Some(b"late".as_slice()));
        drop(rx);
        assert_eq!(
            tx.push(b"x"),
            Err(PushError::Closed),
            "the reader learns the pump is gone"
        );
        assert!(!tx.wait_for_room(1), "and never waits on a gone pump");
    }

    #[tokio::test]
    async fn pty_pipe_refuses_writes_past_its_cap() {
        let (tx, mut rx) = pty_pipe();
        let chunk = vec![b'x'; PTY_READ_CHUNK];
        let mut accepted = 0;
        for _ in 0..(PTY_PIPE_CAP / PTY_READ_CHUNK) * 4 {
            match tx.push(&chunk) {
                Ok(()) => accepted += chunk.len(),
                Err(error) => {
                    assert_eq!(error, PushError::Full);
                    break;
                }
            }
        }
        assert_eq!(
            accepted, PTY_PIPE_CAP,
            "the buffer fills exactly to the cap"
        );
        assert_eq!(
            tx.push(b"x"),
            Err(PushError::Full),
            "one byte more is refused"
        );
        assert_eq!(
            lock(&tx.0.state).buf.len(),
            PTY_PIPE_CAP,
            "nothing past the cap"
        );
        // Draining makes room again.
        assert_eq!(rx.recv().await.map(|b| b.len()), Some(PTY_PIPE_CAP));
        assert!(tx.wait_for_room(chunk.len()));
        assert_eq!(tx.push(&chunk), Ok(()));
    }

    /// Yields `total` bytes in reads of at most [`PTY_READ_CHUNK`].
    struct Flood {
        left: usize,
    }

    impl Read for Flood {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            let n = self.left.min(buf.len());
            buf[..n].fill(b'f');
            self.left -= n;
            Ok(n)
        }
    }

    #[tokio::test]
    async fn pty_reader_waits_for_room_instead_of_dropping_output() {
        let total = PTY_PIPE_CAP * 8;
        let (tx, mut rx) = pty_pipe();
        let pipe = tx.0.clone();
        let reader = std::thread::spawn(move || read_pty(Box::new(Flood { left: total }), tx));
        let mut received = 0;
        let mut peak = 0;
        while let Some(chunk) = rx.recv().await {
            peak = peak.max(chunk.len());
            received += chunk.len();
            // A slow pump: the reader must wait, not drop or overfill.
            tokio::time::sleep(Duration::from_millis(2)).await;
            peak = peak.max(lock(&pipe.state).buf.len());
        }
        reader.join().unwrap();
        assert_eq!(received, total, "no output lost under backpressure");
        assert!(
            peak <= PTY_PIPE_CAP,
            "buffered {peak} bytes, cap {PTY_PIPE_CAP}"
        );
    }
}

#[cfg(test)]
mod subscriber_queue_tests {
    use super::*;

    fn data(seq: u64, raw: usize) -> TerminalEvent {
        TerminalEvent::Data {
            seq,
            data: BASE64.encode(vec![b'o'; raw]),
        }
    }

    fn text(event: &TerminalEvent) -> String {
        match event {
            TerminalEvent::Data { data, .. } => {
                String::from_utf8(BASE64.decode(data).unwrap()).unwrap()
            }
            TerminalEvent::Exit { .. } => String::new(),
        }
    }

    #[test]
    fn decoded_len_matches_base64() {
        for raw in 0..10 {
            assert_eq!(decoded_len(&BASE64.encode(vec![0u8; raw])), raw);
        }
    }

    #[test]
    fn a_lagging_subscriber_loses_its_oldest_output_behind_one_notice() {
        // 300 raw bytes encode to 400 base64 bytes; the cap holds two events
        // (plus room for an Exit next to a notice).
        let cap = 850;
        let mut queue = SubscriberState::default();
        for seq in 1..=2 {
            queue.push(data(seq, 300), cap);
        }
        assert!(queue.gap.is_none(), "within the cap nothing is dropped");
        queue.push(data(3, 300), cap);
        queue.push(data(4, 300), cap);
        assert_eq!(
            queue.gap,
            Some(OutputGap {
                dropped_bytes: 600,
                last_seq: 2
            }),
        );
        // Further overflow widens the same gap instead of adding notices.
        queue.push(data(5, 300), cap);
        queue.push(
            TerminalEvent::Exit {
                seq: 6,
                exit_code: 0,
                signal: None,
            },
            cap,
        );
        let notices = queue
            .events
            .iter()
            .filter(|event| text(event).contains("output dropped"))
            .count();
        assert_eq!(notices, 1);
        assert!(queue.bytes <= cap + event_cost(&queue.gap.unwrap().notice()));

        let notice = queue.pop().unwrap();
        assert_eq!(
            event_seq(&notice),
            3,
            "the notice carries the last dropped seq"
        );
        assert!(text(&notice).contains("[900 bytes of output dropped"));
        assert!(queue.gap.is_none(), "reported once");
        let rest: Vec<_> = std::iter::from_fn(|| queue.pop()).collect();
        assert_eq!(
            rest.iter().map(event_seq).collect::<Vec<_>>(),
            vec![4, 5, 6]
        );
        assert!(matches!(rest.last(), Some(TerminalEvent::Exit { .. })));
        assert_eq!(queue.bytes, 0);
    }

    #[test]
    fn the_newest_event_is_kept_even_when_it_alone_exceeds_the_cap() {
        let mut queue = SubscriberState::default();
        queue.push(data(1, 30), 100);
        queue.push(data(2, 3000), 100);
        let events: Vec<_> = std::iter::from_fn(|| queue.pop()).collect();
        assert_eq!(events.iter().map(event_seq).collect::<Vec<_>>(), vec![1, 2]);
        assert!(text(&events[0]).contains("[30 bytes of output dropped"));
    }

    #[tokio::test]
    async fn a_reading_subscriber_gets_everything_in_order_and_the_stream_ends() {
        let (tx, mut rx) = subscription();
        for seq in 1..=3 {
            assert!(tx.send(data(seq, 10)));
        }
        drop(tx);
        let mut seqs = Vec::new();
        while let Some(event) = rx.recv().await {
            assert!(!text(&event).contains("output dropped"));
            seqs.push(event_seq(&event));
        }
        assert_eq!(seqs, vec![1, 2, 3]);
    }

    #[test]
    fn a_dropped_subscription_is_pruned_and_frees_its_queue() {
        let (tx, rx) = subscription();
        assert!(tx.send(data(1, 10)));
        drop(rx);
        assert!(!tx.send(data(2, 10)), "the engine stops sending");
        assert_eq!(lock(&tx.0.state).bytes, 0);
    }
}

/// #252 and #276: teardown of a shell that ignores hangup finishes in bounded
/// time and reaps the shell; a subscriber that stops reading cannot grow the
/// engine's memory without bound, and is told what it lost.
#[cfg(all(test, unix))]
mod teardown_and_bounds_tests {
    use super::*;
    use std::panic::AssertUnwindSafe;
    use std::sync::atomic::{AtomicI32, Ordering};

    /// Teardown of a stubborn shell must finish well inside this, escalation included.
    const TEARDOWN_BOUND: Duration = Duration::from_secs(5);
    /// Guard for the whole fixture, so a regression fails instead of hanging the run.
    const FIXTURE_DEADLINE: Duration = Duration::from_secs(20);
    /// A stalled subscriber's backlog: the queue cap plus one output batch
    /// (at most two pipe-fulls, base64-encoded) plus the notice.
    const STALLED_BACKLOG_LIMIT: usize = 3 * 1024 * 1024;
    const _: () = assert!(
        MAX_SUBSCRIBER_BACKLOG_BYTES + 2 * PTY_PIPE_CAP * 4 / 3 + 256 <= STALLED_BACKLOG_LIMIT
    );

    #[derive(Clone, Copy, Debug)]
    enum Teardown {
        Close,
        Shutdown,
        FinalOwnerDrop,
    }

    fn pid_alive(pid: i32) -> bool {
        // A zombie still answers signal 0: this also checks the shell was reaped.
        unsafe { libc::kill(pid, 0) == 0 }
    }

    fn kill_fixture(pid: &AtomicI32) {
        let pid = pid.load(Ordering::SeqCst);
        if pid > 0 {
            unsafe { libc::kill(pid, libc::SIGKILL) };
        }
    }

    /// A synthetic shell: `before` runs ahead of the line that reports `$$`,
    /// `after` behind it.
    #[derive(Clone, Copy)]
    struct Fixture {
        shell: &'static str,
        before: &'static str,
        after: &'static str,
    }

    /// Ignores SIGHUP and SIGTERM and stays busy without printing, so nothing
    /// but a signal it cannot ignore ends it.
    const STUBBORN: Fixture = Fixture {
        shell: "/bin/sh",
        before: "trap '' HUP TERM; ",
        after: "; while :; do sleep 1; done",
    };
    /// A plain shell at its prompt.
    const COOPERATIVE: Fixture = Fixture {
        shell: "/bin/sh",
        before: "",
        after: "",
    };

    /// Open `fixture` in a fresh runtime, tear it down by `op`, then drop the
    /// runtime. Returns how long teardown plus runtime drop took.
    fn shell_teardown(op: Teardown, fixture: Fixture, pid_slot: &AtomicI32) -> Duration {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let root = tempfile::tempdir().unwrap();
        let cwd = root.path().to_str().unwrap().to_string();
        let pid_file = root.path().join("shell.pid");
        // No real profile: the login shell starts from an empty home.
        let environment = HashMap::from([
            ("HOME".to_string(), cwd.clone()),
            ("ZDOTDIR".to_string(), cwd.clone()),
        ]);
        let started = runtime.block_on(async {
            let terminals = Terminals::new();
            let command = format!(
                "{}printf '%s' $$ > shell.pid.tmp; mv shell.pid.tmp shell.pid{}",
                fixture.before, fixture.after
            );
            let session = terminals
                .open_session(
                    &cwd,
                    80,
                    24,
                    Some(fixture.shell),
                    &environment,
                    Some(&command),
                )
                .unwrap();
            let pid = tokio::time::timeout(Duration::from_secs(10), async {
                loop {
                    if let Ok(text) = std::fs::read_to_string(&pid_file)
                        && let Ok(pid) = text.trim().parse::<i32>()
                    {
                        break pid;
                    }
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
            })
            .await
            .expect("the fixture shell reported its pid");
            pid_slot.store(pid, Ordering::SeqCst);
            assert!(pid_alive(pid), "fixture shell is running");
            let started = std::time::Instant::now();
            match op {
                Teardown::Close => terminals.close(&session.id).unwrap(),
                Teardown::Shutdown => terminals.shutdown(),
                Teardown::FinalOwnerDrop => drop(terminals),
            }
            started
        });
        // Runtime drop must not wait on the shell.
        drop(runtime);
        let elapsed = started.elapsed();
        let pid = pid_slot.load(Ordering::SeqCst);
        assert!(
            !pid_alive(pid),
            "{op:?}: the shell (pid {pid}) is still running or unreaped after teardown"
        );
        elapsed
    }

    /// Run the fixture on its own thread under [`FIXTURE_DEADLINE`]. On a hang,
    /// SIGKILL the shell so the stuck runtime unwinds, then fail.
    fn guarded_teardown(op: Teardown, fixture: Fixture) -> Duration {
        let pid = Arc::new(AtomicI32::new(0));
        let (done_tx, done_rx) = std::sync::mpsc::channel();
        let worker_pid = pid.clone();
        let worker = std::thread::spawn(move || {
            let result = std::panic::catch_unwind(AssertUnwindSafe(|| {
                shell_teardown(op, fixture, &worker_pid)
            }));
            let _ = done_tx.send(result.map_err(|panic| {
                panic
                    .downcast_ref::<String>()
                    .cloned()
                    .or_else(|| panic.downcast_ref::<&str>().map(|s| s.to_string()))
                    .unwrap_or_default()
            }));
        });
        match done_rx.recv_timeout(FIXTURE_DEADLINE) {
            Ok(Ok(elapsed)) => {
                worker.join().unwrap();
                elapsed
            }
            Ok(Err(message)) => {
                kill_fixture(&pid);
                let _ = worker.join();
                panic!("{op:?}: {message}");
            }
            Err(_) => {
                kill_fixture(&pid);
                let _ = done_rx.recv_timeout(Duration::from_secs(10));
                panic!(
                    "{op:?}: teardown of a shell that ignores SIGHUP did not finish within {FIXTURE_DEADLINE:?}"
                );
            }
        }
    }

    #[test]
    fn teardown_reaps_a_shell_that_ignores_hangup_within_a_bound() {
        for op in [
            Teardown::Close,
            Teardown::Shutdown,
            Teardown::FinalOwnerDrop,
        ] {
            let elapsed = guarded_teardown(op, STUBBORN);
            assert!(
                elapsed < TEARDOWN_BOUND,
                "{op:?}: teardown took {elapsed:?}, bound {TEARDOWN_BOUND:?}"
            );
        }
    }

    #[test]
    fn teardown_of_a_shell_that_honours_hangup_does_not_wait_for_escalation() {
        let elapsed = guarded_teardown(Teardown::Close, COOPERATIVE);
        assert!(
            elapsed < Duration::from_millis(450),
            "a cooperative shell waited for escalation: {elapsed:?}"
        );
    }

    fn base64_len(event: &TerminalEvent) -> usize {
        match event {
            TerminalEvent::Data { data, .. } => data.len(),
            TerminalEvent::Exit { .. } => 0,
        }
    }

    /// Print `volume` bytes to a subscriber that never reads; return what it
    /// was still holding when the shell exited.
    async fn stalled_subscriber_backlog(volume: usize) -> Vec<TerminalEvent> {
        let root = tempfile::tempdir().unwrap();
        let terminals = Terminals::new();
        let command = format!("head -c {volume} /dev/zero | tr '\\000' x; exit 0");
        let cwd = root.path().to_str().unwrap();
        let environment = HashMap::from([("HOME".to_string(), cwd.to_string())]);
        let session = terminals
            .open_session(cwd, 80, 24, Some("/bin/sh"), &environment, Some(&command))
            .unwrap();
        let mut stalled = terminals.subscribe(&session.id, None).unwrap();
        let live = terminals.session(&session.id).unwrap();
        tokio::time::timeout(Duration::from_secs(60), async {
            while !lock(&live).exited {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .expect("the flood finished and the shell exited");

        // The shell is gone; everything still queued for the stalled subscriber
        // is what it would have held in memory.
        let mut events = Vec::new();
        while let Some(event) = stalled.recv().await {
            events.push(event);
        }
        terminals.close(&session.id).unwrap();
        events
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn stalled_subscriber_backlog_is_capped_and_marks_dropped_output() {
        let small = stalled_subscriber_backlog(2_000_000).await;
        let large = stalled_subscriber_backlog(8_000_000).await;
        let backlog = |events: &[TerminalEvent]| events.iter().map(base64_len).sum::<usize>();
        let (small_bytes, large_bytes) = (backlog(&small), backlog(&large));
        // Shape: four times the output must not mean four times the backlog.
        assert!(
            (large_bytes as f64) < (small_bytes as f64) * 1.5,
            "backlog grew with output volume: {small_bytes} -> {large_bytes} base64 bytes"
        );
        for events in [&small, &large] {
            let bytes = backlog(events);
            assert!(
                bytes <= STALLED_BACKLOG_LIMIT,
                "{bytes} base64 bytes queued for a subscriber that never read"
            );
            let mut output = Vec::new();
            for event in events.iter() {
                if let TerminalEvent::Data { data, .. } = event {
                    output.extend(BASE64.decode(data).unwrap());
                }
            }
            assert!(
                String::from_utf8_lossy(&output).contains("output dropped"),
                "the stalled subscriber was not told output was dropped"
            );
            assert!(
                events
                    .windows(2)
                    .all(|w| event_seq(&w[0]) < event_seq(&w[1])),
                "seqs stay increasing across the gap"
            );
            assert!(
                matches!(
                    events.last(),
                    Some(TerminalEvent::Exit { exit_code: 0, .. })
                ),
                "Exit is never dropped"
            );
        }
    }
}

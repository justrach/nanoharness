//! Session metadata belongs to the executable, account, and workspace that
//! produced it. A foreground turn never takes the discovery lock.
use super::*;
use std::sync::{Mutex, Weak};
use tokio::sync::watch;

type Key = [u8; 32];

#[derive(Default)]
pub(super) struct Discovery {
    commands: Mutex<Option<(Key, Vec<SlashCommand>)>>,
    live: watch::Sender<Vec<Weak<LiveCommands>>>,
}

struct LiveCommands {
    key: Key,
    cwd: PathBuf,
    commands: Vec<SlashCommand>,
}

impl AcpHarness {
    pub(super) fn discovery_context(
        &self,
        probe_version: bool,
    ) -> Result<Option<crate::ModelContext>, HarnessError> {
        if self.id() == HarnessId::Graff {
            // An OS keychain account cannot be represented by the file/env
            // fingerprint. The engine treats None as a live-only catalog.
            return Ok(None);
        }
        let binary = match self.resolve_launch()? {
            Launch::Program(path, _) => path,
            Launch::Managed { pin, bin_name, .. } => {
                crate::adapter_install::installed_entry(&pin, bin_name)
                    .unwrap_or_else(|| PathBuf::from(format!("{}@{}", pin.name, pin.version)))
            }
            Launch::Archive { pin, .. } => crate::archive_install::installed_entry(&pin)
                .unwrap_or_else(|| PathBuf::from(format!("{}@{}", pin.name, pin.version))),
        };
        let extra = if self.id() == HarnessId::Antigravity {
            antigravity_auth_files(&antigravity_paths::home()?)
        } else {
            vec![]
        };
        // Arbitrary local servers need only support their configured argv.
        let probe_version = probe_version && !self.id().is_registry_agent();
        crate::model_context::context_with_version(self.id(), &binary, &extra, probe_version)
            .map(Some)
    }

    pub(super) async fn global_commands(&self) -> Result<Vec<SlashCommand>, HarnessError> {
        // Both discovery orders take the same catalog lock. A forced model
        // refresh still goes through Catalog's own coalescing and retry rules.
        let mut catalog = self.models_cache.state.lock().await;
        let Some(context) = self.model_context()? else {
            return self
                .discover_commands(None)
                .await
                .map(|(commands, _)| commands);
        };
        let key = context.key();
        if let Some((cached, commands)) = self.discovery.commands.lock().unwrap().as_ref()
            && *cached == key
        {
            return Ok(commands.clone());
        }
        let (commands, models) = self.discover_commands(None).await?;
        self.remember_commands(key, Some(commands.clone()))?;
        // Devin has a native catalog. Grok requires a separate authenticated
        // handshake before a model list can be trusted.
        if !matches!(self.id(), HarnessId::Devin | HarnessId::Grok) {
            catalog.seed(key, models);
        }
        Ok(commands)
    }

    pub(super) fn remember_commands(
        &self,
        key: Key,
        commands: Option<Vec<SlashCommand>>,
    ) -> Result<(), HarnessError> {
        if self.model_context()?.map(|c| c.key()) != Some(key) {
            return Err(changed());
        }
        *self.discovery.commands.lock().unwrap() = commands.map(|commands| (key, commands));
        Ok(())
    }

    fn workspace_key(&self) -> Result<Option<Key>, HarnessError> {
        Ok(self.discovery_context(false)?.map(|context| context.key()))
    }

    /// The stream owns its commands. Closing the stream or receiving Done
    /// invalidates them even if the picker retains the harness.
    pub(super) fn observe_commands(
        &self,
        cwd: PathBuf,
    ) -> impl FnMut(&Result<AgentEvent, HarnessError>) + Send + 'static + use<> {
        let key = self.workspace_key().ok().flatten();
        let live = self.discovery.live.clone();
        let mut current = None;
        move |event| match event {
            Ok(AgentEvent::AvailableCommands { commands }) => {
                let Some(key) = key else { return };
                let next = Arc::new(LiveCommands {
                    key,
                    cwd: cwd.clone(),
                    commands: commands.clone(),
                });
                let weak = Arc::downgrade(&next);
                current.replace(next);
                live.send_modify(|entries| {
                    entries.retain(|entry| entry.strong_count() > 0);
                    entries.push(weak);
                });
            }
            Ok(AgentEvent::Done { .. }) | Err(_) => {
                current.take();
            }
            _ => {}
        }
    }

    pub(super) async fn project_commands(
        &self,
        cwd: &Path,
    ) -> Result<Vec<SlashCommand>, HarnessError> {
        let key = self.workspace_key()?;
        let mut live = self.discovery.live.subscribe();
        let probe = self.workspace_commands.get(cwd, async {
            let (commands, _) = self.discover_commands(Some(cwd)).await?;
            if self.workspace_key()? != key {
                return Err(changed());
            }
            Ok(commands)
        });
        tokio::pin!(probe);
        loop {
            let active = live
                .borrow_and_update()
                .iter()
                .rev()
                .filter_map(Weak::upgrade)
                .find(|entry| entry.cwd == cwd && Some(entry.key) == key);
            if let Some(entry) = active {
                if self.workspace_key()? != key {
                    return Err(changed());
                }
                return Ok(entry.commands.clone());
            }
            // A real session can answer while the fallback probe is in
            // flight. Dropping that probe also drops its kill-on-drop child.
            tokio::select! {
                biased;
                _ = live.changed() => {}
                result = &mut probe => return result,
            }
        }
    }
}

fn changed() -> HarnessError {
    HarnessError::Protocol("Agent credentials changed during command discovery; retry".into())
}

/// Some agents attach the list to session/new. Others deliver it in a
/// notification just before or after the reply. Never use another session's
/// notification or handle a tool request during discovery.
pub(super) async fn session_commands(
    client: &RpcClient,
    incoming: &mut mpsc::Receiver<Incoming>,
    session: &mut Value,
    grace: Duration,
) -> Option<Vec<SlashCommand>> {
    if session["availableCommands"].is_array() {
        return Some(parse_commands(session.get("availableCommands")));
    }
    let receive = async {
        while let Some(message) = incoming.recv().await {
            match message {
                Incoming::Notification { method, params }
                    if method == "session/update"
                        && params["sessionId"] == session["sessionId"] =>
                {
                    let update = &params["update"];
                    match update["sessionUpdate"].as_str() {
                        Some("available_commands_update")
                            if update["availableCommands"].is_array() =>
                        {
                            return Some(parse_commands(update.get("availableCommands")));
                        }
                        Some("config_option_update")
                            if session.is_object() && update["configOptions"].is_array() =>
                        {
                            session["configOptions"] = update["configOptions"].clone();
                        }
                        _ => {}
                    }
                }
                Incoming::Request { id, .. } => {
                    client.respond_error(&id, -32601, "unsupported during discovery");
                }
                _ => {}
            }
        }
        None
    };
    tokio::time::timeout(grace, receive).await.ok().flatten()
}

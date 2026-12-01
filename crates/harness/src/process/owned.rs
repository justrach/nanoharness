//! Process ownership, including descendants that outlive their agent.
use std::ops::{Deref, DerefMut};

use crate::process::{Child as ProcessChild, Command};

pub(crate) fn configure(command: &mut Command) {
    #[cfg(unix)]
    command.process_group(0);
    for key in [
        "CLAUDECODE",
        "CLAUDE_CODE_ENTRYPOINT",
        "CLAUDE_CODE_SSE_PORT",
        "CLAUDE_AGENT_SDK_VERSION",
    ] {
        command.env_remove(key);
    }
}

/// Spawn with ownership configured before exec, so even early exits and
/// cancellation paths retain the private group (or Windows Job).
pub(crate) fn spawn(command: &mut Command) -> std::io::Result<Child> {
    configure(command);
    command.kill_on_drop(true);
    crate::process::retry_busy(|| command.spawn()).map(Child::new)
}

pub(crate) async fn output(command: &mut Command) -> std::io::Result<std::process::Output> {
    use crate::process::Stdio;
    use tokio::io::AsyncReadExt;
    const MAX_OUTPUT: u64 = 8 * 1024 * 1024;

    let mut child = spawn(command.stdout(Stdio::piped()).stderr(Stdio::piped()))?;
    let mut stdout = child
        .stdout
        .take()
        .expect("piped stdout")
        .take(MAX_OUTPUT + 1);
    let mut stderr = child
        .stderr
        .take()
        .expect("piped stderr")
        .take(MAX_OUTPUT + 1);
    let (mut out, mut err) = (Vec::new(), Vec::new());
    let (status, _, _) = tokio::try_join!(
        child.wait(),
        async {
            stdout.read_to_end(&mut out).await?;
            if out.len() as u64 > MAX_OUTPUT {
                return Err(std::io::Error::other("probe stdout exceeds byte limit"));
            }
            Ok(())
        },
        async {
            stderr.read_to_end(&mut err).await?;
            if err.len() as u64 > MAX_OUTPUT {
                return Err(std::io::Error::other("probe stderr exceeds byte limit"));
            }
            Ok(())
        },
    )?;
    Ok(std::process::Output {
        status,
        stdout: out,
        stderr: err,
    })
}

pub(crate) struct Child {
    inner: ProcessChild,
    #[cfg(unix)]
    group: Option<i32>,
}

impl Child {
    pub(crate) fn new(inner: ProcessChild) -> Self {
        Self {
            #[cfg(unix)]
            group: Some(-(inner.id().expect("newly spawned child") as i32)),
            inner,
        }
    }

    pub(crate) async fn shutdown(&mut self, grace: std::time::Duration) {
        #[cfg(unix)]
        if let Some(group) = self.group {
            crate::send_signal(&group, crate::Signal::Term);
            // Pi uses detached bash groups and cleans them in its TERM handler.
            // Give descendants their grace even when the adapter exited first.
            let deadline = tokio::time::Instant::now() + grace;
            loop {
                let _ = self.inner.try_wait();
                // SAFETY: signal 0 only checks the private process group.
                if unsafe { libc::kill(group, 0) } != 0 {
                    break;
                }
                if tokio::time::Instant::now() >= deadline {
                    crate::send_signal(&group, crate::Signal::Kill);
                    break;
                }
                tokio::time::sleep_until(
                    deadline
                        .min(tokio::time::Instant::now() + std::time::Duration::from_millis(10)),
                )
                .await;
            }
            // Keep ownership armed across every await above: dropping a
            // cancelled shutdown must still kill the group.
            self.group = None;
        }
        // Never block a session indefinitely on an OS wait. If this bound is
        // hit, the direct child remains kill-on-drop and Tokio reaps it.
        #[cfg(windows)]
        {
            let _ = grace;
            let _ = self.inner.start_kill();
        }
        let _ = tokio::time::timeout(std::time::Duration::from_secs(1), self.inner.wait()).await;
    }

    pub(crate) fn signal(&self, signal: crate::Signal) {
        #[cfg(unix)]
        if let Some(group) = self.group {
            crate::send_signal(&group, signal);
        }
        #[cfg(windows)]
        crate::send_signal(&self.inner.job, signal);
    }

    pub(crate) fn request_group_shutdown(&self) {
        #[cfg(unix)]
        if let Some(group) = self.group {
            crate::send_signal(&group, crate::Signal::Term);
        }
    }

    pub(crate) fn terminate_group(&mut self) {
        #[cfg(unix)]
        if let Some(group) = self.group.take() {
            crate::send_signal(&group, crate::Signal::Kill);
        }
    }
}

impl Deref for Child {
    type Target = ProcessChild;
    fn deref(&self) -> &Self::Target {
        &self.inner
    }
}

impl DerefMut for Child {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.inner
    }
}

impl Drop for Child {
    fn drop(&mut self) {
        // Tokio's kill_on_drop covers the direct child. Keep the group id
        // even after wait() has reaped it, so descendants cannot escape cleanup.
        self.terminate_group();
    }
}

/// Local to the owning session. Never leave a detached timer with a raw
/// process-group id after the session goes away.
pub(crate) struct Escalation(Option<(tokio::time::Instant, crate::Signal)>);

impl Escalation {
    pub(crate) fn idle() -> Self {
        Self(None)
    }

    pub(crate) fn start(&mut self, grace: std::time::Duration) {
        self.0 = Some((tokio::time::Instant::now() + grace, crate::Signal::Term));
    }

    pub(crate) fn cancel(&mut self) {
        self.0 = None;
    }

    pub(crate) async fn ready(&self) -> crate::Signal {
        match self.0 {
            Some((deadline, signal)) => {
                tokio::time::sleep_until(deadline).await;
                signal
            }
            None => std::future::pending().await,
        }
    }

    pub(crate) fn apply(
        &mut self,
        child: &Child,
        signal: crate::Signal,
        grace: std::time::Duration,
    ) {
        child.signal(signal);
        self.0 = match signal {
            crate::Signal::Term => Some((tokio::time::Instant::now() + grace, crate::Signal::Kill)),
            crate::Signal::Kill => None,
        };
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    #[test]
    fn acp_environment_removes_nested_claude_markers() {
        let mut command = Command::new("unused");
        configure(&mut command);
        let removed: Vec<_> = command
            .as_std()
            .get_envs()
            .filter(|(_, value)| value.is_none())
            .map(|(key, _)| key.to_str().unwrap())
            .collect();
        assert_eq!(
            removed,
            vec![
                "CLAUDECODE",
                "CLAUDE_AGENT_SDK_VERSION",
                "CLAUDE_CODE_ENTRYPOINT",
                "CLAUDE_CODE_SSE_PORT"
            ]
        );
    }
}

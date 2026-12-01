//! Shared dial cancellation and reconnect pacing for the room actors.

use std::future::Future;
use std::time::Duration;

use tokio::sync::watch;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(20);
pub(crate) const BACKOFF_BASE: Duration = Duration::from_millis(250);
const BACKOFF_CAP: Duration = Duration::from_secs(16);
/// A joined session must survive this long to reset backoff. Resetting on
/// every join lets connect-and-die sockets hot-loop at the base delay.
pub(crate) const STABLE_RESET: Duration = Duration::from_secs(30);
/// An absent or stale network-path signal must not prevent eventual retries.
const OFFLINE_PARK_RECHECK: Duration = Duration::from_secs(30);

/// The sender closing also means stop (e.g. if a constructor was cancelled).
pub(crate) async fn until_shutdown<T>(
    shutdown: &watch::Receiver<bool>,
    work: impl Future<Output = T>,
) -> Option<T> {
    let mut shutdown = shutdown.clone();
    tokio::select! {
        biased;
        _ = shutdown.wait_for(|stop| *stop) => None,
        result = work => Some(result),
    }
}

pub(crate) async fn dial<T>(
    shutdown: &watch::Receiver<bool>,
    connect: impl Future<Output = T>,
) -> Option<Result<T, tokio::time::error::Elapsed>> {
    until_shutdown(shutdown, tokio::time::timeout(CONNECT_TIMEOUT, connect)).await
}

pub(crate) struct Backoff(Duration);

impl Backoff {
    pub(crate) fn new() -> Self {
        Self(BACKOFF_BASE)
    }

    pub(crate) fn reset(&mut self) {
        self.0 = BACKOFF_BASE;
    }

    /// Returns false on shutdown. Publish the actual jittered delay, including
    /// when a wake replaces the original wait, so the UI shows the right ETA.
    pub(crate) async fn wait(
        &mut self,
        shutdown: &watch::Receiver<bool>,
        publish: impl Fn(Option<Duration>),
    ) -> bool {
        // Subscribe at the start of each wait: our own (or any stale) dial
        // success must not wake backoff after a short-lived session.
        let mut wake = crate::wake::subscribe();
        let mut online = crate::wake::subscribe_online();
        self.wait_on(
            shutdown,
            &mut wake,
            &mut online,
            crate::wake::path_is_offline(),
            publish,
        )
        .await
    }

    async fn wait_on(
        &mut self,
        shutdown: &watch::Receiver<bool>,
        wake: &mut tokio::sync::broadcast::Receiver<()>,
        online: &mut tokio::sync::broadcast::Receiver<()>,
        offline: bool,
        publish: impl Fn(Option<Duration>),
    ) -> bool {
        let base = if offline {
            self.0.max(OFFLINE_PARK_RECHECK)
        } else {
            self.0
        };
        let delay = base + retry_jitter(base / 4);
        let result = until_shutdown(shutdown, async {
            publish(Some(delay));
            let woke = tokio::select! {
                _ = tokio::time::sleep(delay) => false,
                _ = wake.recv() => true,
                _ = online.recv() => true,
            };
            if woke {
                // Spread a fleet reacting to the same recovery event.
                let delay = Duration::from_millis(1) + retry_jitter(BACKOFF_BASE);
                publish(Some(delay));
                tokio::time::sleep(delay).await;
            }
            woke
        })
        .await;
        publish(None);
        match result {
            Some(true) => self.reset(),
            Some(false) => self.0 = (self.0 * 2).min(BACKOFF_CAP),
            None => return false,
        }
        true
    }
}

pub(crate) fn retry_jitter(max: Duration) -> Duration {
    let random = u64::from_le_bytes(uuid::Uuid::new_v4().as_bytes()[..8].try_into().unwrap());
    Duration::from_millis(random % (max.as_millis() as u64 + 1))
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::sync::{broadcast, mpsc};

    #[tokio::test(start_paused = true)]
    async fn issue_273_shutdown_interrupts_wake_jitter() {
        let (stop, shutdown) = watch::channel(false);
        let (wake, mut wakes) = broadcast::channel(1);
        let (_online, mut online) = broadcast::channel(1);
        let (delay_tx, mut delay_rx) = mpsc::unbounded_channel();
        let waiter = tokio::spawn(async move {
            let mut backoff = Backoff::new();
            backoff
                .wait_on(&shutdown, &mut wakes, &mut online, false, |delay| {
                    delay_tx.send(delay).unwrap();
                })
                .await
        });
        let initial_delay = delay_rx.recv().await.unwrap().unwrap();
        assert!((BACKOFF_BASE..=BACKOFF_BASE + BACKOFF_BASE / 4).contains(&initial_delay));
        wake.send(()).unwrap();
        let wake_delay = delay_rx.recv().await.unwrap().unwrap();
        assert!(
            (Duration::from_millis(1)..=BACKOFF_BASE + Duration::from_millis(1))
                .contains(&wake_delay)
        );
        let before = tokio::time::Instant::now();
        stop.send(true).unwrap();
        assert!(!waiter.await.unwrap());
        assert_eq!(delay_rx.recv().await.unwrap(), None);
        assert_eq!(
            before.elapsed(),
            Duration::ZERO,
            "shutdown must not wait out wake jitter"
        );
    }
}

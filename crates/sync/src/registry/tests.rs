use super::*;
use std::future::pending;

struct StalledDial(Mutex<Option<oneshot::Sender<()>>>);

impl TextConnector for StalledDial {
    fn connect(&self) -> BoxFuture<'static, Result<TextPipe, SyncError>> {
        let started = lock(&self.0).take().unwrap();
        Box::pin(async move {
            started.send(()).unwrap();
            pending().await
        })
    }
}

struct StalledPull(Mutex<Option<(oneshot::Sender<()>, oneshot::Sender<()>)>>);

impl RegistryTransport for StalledPull {
    fn fetch(&self, _: u64) -> BoxFuture<'static, Result<String, SyncError>> {
        let (started, cancelled) = lock(&self.0).take().unwrap();
        Box::pin(async move {
            started.send(()).unwrap();
            let _drop_to_signal_cancel = cancelled;
            pending().await
        })
    }

    fn push(&self, _: String) -> BoxFuture<'static, Result<String, SyncError>> {
        panic!("unexpected push")
    }
}

async fn stalled_registry() -> (RegistryClient, oneshot::Receiver<()>) {
    let (dial_tx, dial_rx) = oneshot::channel();
    let (pull_tx, pull_rx) = oneshot::channel();
    let (cancel_tx, cancel_rx) = oneshot::channel();
    let client = RegistryClient::connect_with_transport(
        Arc::new(StalledDial(Mutex::new(Some(dial_tx)))),
        Arc::new(Mutex::new(RegistryDoc::new("test-device"))),
        "test-device",
        RegistryTuning::default(),
        Some(Arc::new(StalledPull(Mutex::new(Some((
            pull_tx, cancel_tx,
        )))))),
    )
    .await
    .unwrap();
    dial_rx.await.unwrap();
    pull_rx.await.unwrap();
    (client, cancel_rx)
}

#[tokio::test(start_paused = true)]
async fn issue_273_shutdown_interrupts_registry_dial_and_joins_offline_pull() {
    let (client, mut cancel_rx) = stalled_registry().await;
    tokio::time::timeout(Duration::from_secs(1), client.shutdown())
        .await
        .expect("shutdown must interrupt a pending dial");
    assert!(matches!(
        cancel_rx.try_recv(),
        Err(oneshot::error::TryRecvError::Closed)
    ));
}

#[tokio::test(start_paused = true)]
async fn issue_273_drop_aborts_registry_offline_pull() {
    let (client, cancel_rx) = stalled_registry().await;
    drop(client);
    assert!(
        tokio::time::timeout(Duration::from_secs(1), cancel_rx)
            .await
            .expect("offline pull must not detach")
            .is_err()
    );
}

struct StaticPipe(Mutex<Option<TextPipe>>);

impl TextConnector for StaticPipe {
    fn connect(&self) -> BoxFuture<'static, Result<TextPipe, SyncError>> {
        let pipe = lock(&self.0).take();
        Box::pin(async move { pipe.ok_or(SyncError::Closed) })
    }
}

#[tokio::test(start_paused = true)]
async fn issue_273_prunes_quiet_registry_presence_without_a_reader() {
    let (tx, mut outbound) = mpsc::channel(1);
    let (inbound, rx) = mpsc::channel(1);
    let join = tokio::spawn(RegistryClient::connect_with_tuned(
        Arc::new(StaticPipe(Mutex::new(Some(TextPipe { tx, rx })))),
        Arc::new(Mutex::new(RegistryDoc::new("test-device"))),
        "test-device",
        RegistryTuning::default(),
    ));
    outbound.recv().await.unwrap(); // hello
    inbound
        .send(r#"{"t":"state","seq":0,"full":true,"gcFloor":0,"rows":[],"presence":{"old-device":1}}"#.into())
        .await
        .unwrap();
    let client = join.await.unwrap().unwrap();
    assert!(lock(&client.presence).contains_key("old-device"));
    tokio::time::advance(PRESENCE_TTL + Duration::from_secs(1)).await;
    tokio::task::yield_now().await;
    assert!(lock(&client.presence).is_empty());
    client.shutdown().await;
}

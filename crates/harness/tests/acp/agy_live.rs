use super::*;
use std::os::unix::fs::PermissionsExt;

async fn exercise(version: &str, order: &str) {
    let root = tempfile::tempdir().unwrap();
    let exe = root.path().join("agy");
    std::fs::write(&exe, include_str!("../fixtures/agy-live.py")).unwrap();
    std::fs::set_permissions(&exe, std::fs::Permissions::from_mode(0o700)).unwrap();
    std::fs::write(root.path().join("case"), format!("{version} {order}")).unwrap();
    let agent = AcpHarness::antigravity().with_executable(exe);
    let mut req = request("Draw a poster");
    req.cwd = root.path().display().to_string();
    req.model = None;
    let (mut controls, steer, _) = controls();
    let (gate, mut waiting) = mpsc::unbounded_channel();
    controls.request_input = Box::new(move |_| {
        let (tx, rx) = oneshot::channel();
        gate.send(tx).unwrap();
        rx
    });

    assert_eq!(agent.steering_mode(), SteeringMode::TurnBoundary);
    let mut stream = agent.run(req, controls).await.unwrap();
    let mut events = Vec::new();
    let result = tokio::time::timeout(Duration::from_secs(5), async {
        let mut sender = Some(steer);
        while let Some(event) = stream.next().await {
            let event = event.unwrap();
            if matches!(&event, AgentEvent::TextDelta { text } if text == "draft") {
                // Both ListHarnesses and the engine's in-flight queue
                // consult this descriptor after the handshake.
                let expected = if order == "legacy" {
                    SteeringMode::TurnBoundary
                } else {
                    SteeringMode::StepBoundary
                };
                assert_eq!(agent.steering_mode(), expected);
                let tx = sender.take().unwrap();
                tx.send(SteerMessage {
                    prompt: "Use charcoal".into(),
                    message_id: None,
                    attachments: vec![],
                })
                .await
                .unwrap();
                if order == "legacy" {
                    // Give the adapter the steer while prompt one is still live.
                    drop(tx.reserve_many(tx.max_capacity()).await.unwrap());
                    waiting.recv().await.unwrap().send(Vec::new()).unwrap();
                }
            }
            events.push(event);
        }
    })
    .await;
    let traffic = std::fs::read_to_string(root.path().join("traffic")).unwrap_or_default();
    assert!(
        result.is_ok(),
        "{version} {order} stalled with {traffic:?}: {events:?}"
    );

    let wire = match order {
        "legacy" => "response\nsession/prompt\n",
        "extension" => "_session/steering\n",
        _ => "session/prompt\nresponse\n",
    };
    assert_eq!(
        traffic,
        format!("initialize\nsession/new\nsession/prompt\n{wire}")
    );
    let timeline = events
        .iter()
        .filter_map(|event| match event {
            AgentEvent::TextDelta { text } => Some(text.as_str()),
            AgentEvent::Steered { .. } => Some("steer"),
            AgentEvent::Done { .. } => Some("done"),
            _ => None,
        })
        .collect::<Vec<_>>();
    let complete = (DoneStatus::Completed, None);
    match order {
        "legacy" => {
            assert_eq!(timeline, ["draft", "done", "steer", "revised", "done"]);
            assert_eq!(dones(&events), [complete.clone(), complete]);
        }
        "extension" => {
            // Existing extensions may stream the revised text before the ACK.
            assert_eq!(timeline.len(), 4);
            assert!(timeline.contains(&"steer") && timeline.contains(&"revised"));
            assert_eq!(timeline.last(), Some(&"done"));
            assert_eq!(dones(&events), [complete]);
        }
        _ => {
            assert_eq!(timeline, ["draft", "steer", "revised", "done"]);
            assert_eq!(dones(&events), [complete]);
        }
    }
}

#[tokio::test]
async fn correction_can_finish_first() {
    exercise("1.5.0", "correction-first").await;
}

#[tokio::test]
async fn original_can_finish_first() {
    exercise("1.5.32", "original-first").await;
}

#[tokio::test]
async fn older_or_unidentified_agents_still_queue() {
    for version in ["1.4.99", "1.5.0-beta.1", "missing", "malformed"] {
        exercise(version, "legacy").await;
    }
}

#[tokio::test]
async fn advertised_extension_takes_priority() {
    exercise("1.5.32", "extension").await;
}

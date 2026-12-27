use super::*;

#[tokio::test]
async fn preview_graff_reports_foreground_failure_instead_of_disconnect() {
    for mode in ["legacy-error", "error"] {
        let (root, other, mut req) = fixture(mode, true);
        let graff = AcpHarness::graff().with_executable(root.path().join("agent.py"));
        req.model_options
            .insert("harnessAcpV2Preview".into(), true.into());
        let events = run_to_end(&graff, req.clone(), controls().0).await;
        assert_eq!(
            dones(&events),
            [(DoneStatus::Errored, Some("Synthetic failure".into()))]
        );
        if mode == "legacy-error" {
            req.model_options.clear();
            let events = run_to_end(&other, req, controls().0).await;
            assert!(matches!(
                dones(&events).as_slice(),
                [(DoneStatus::Disconnected, _)]
            ));
        }
    }
}

#[tokio::test]
async fn preview_graff_skips_only_already_selected_options() {
    for (mode, graff, expected) in [
        ("matched-config", true, 0),
        ("normal", true, 1),
        ("matched-config", false, 1),
    ] {
        let (root, other, mut req) = fixture(mode, true);
        let harness = if graff {
            req.model_options
                .insert("harnessAcpV2Preview".into(), true.into());
            AcpHarness::graff().with_executable(root.path().join("agent.py"))
        } else {
            other
        };
        req.model_options.insert("example".into(), true.into());
        let events = run_to_end(&harness, req, controls().0).await;
        assert_eq!(dones(&events), [(DoneStatus::Completed, None)]);
        assert_eq!(
            traffic(&root).matches("session/set_config_option").count(),
            expected
        );
        assert_eq!(traffic(&root).matches("session/prompt").count(), 1);
    }
}

#[tokio::test]
async fn preview_retry_outcome_is_correlated_and_finishes_once() {
    for (mode, graff, status, error) in [
        ("retry-end_turn", true, DoneStatus::Completed, None),
        ("retry-cancelled", true, DoneStatus::Interrupted, None),
        (
            "retry-error",
            true,
            DoneStatus::Errored,
            Some("Synthetic saved error"),
        ),
        ("retry-live", true, DoneStatus::Completed, None),
        (
            "retry-_unknown",
            true,
            DoneStatus::Disconnected,
            Some("Graff accepted this message but its outcome is unknown"),
        ),
        (
            "retry-end_turn",
            false,
            DoneStatus::Errored,
            Some("ACP Preview agent refused the request"),
        ),
    ] {
        let (root, _, mut req) = fixture(mode, true);
        let harness = if graff {
            AcpHarness::graff()
        } else {
            AcpHarness::grok()
        }
        .with_executable(root.path().join("agent.py"))
        .with_preview_stdio(true);
        req.resume = Some("synthetic-session".into());
        let mut ctl = controls().0;
        ctl.origin = Some(harness_adapters::RunOrigin {
            chat_id: "synthetic-chat".into(),
            submission_id: Some("older-a".into()),
            ..Default::default()
        });
        let events = run_to_end(&harness, req, ctl).await;
        assert_eq!(
            dones(&events),
            [(status, error.map(str::to_owned))],
            "{mode}, Graff={graff}"
        );
        let done = events
            .iter()
            .position(|e| matches!(e, AgentEvent::Done { .. }))
            .unwrap();
        assert!(
            events[done + 1..]
                .iter()
                .any(|e| matches!(e, AgentEvent::BackgroundTask { running: false, .. }))
        );
    }
}

#[tokio::test]
async fn preview_child_activity_matches_real_requests_in_either_order() {
    for order in ["request-first", "metadata-first"] {
        let (root, _, req) = fixture(&format!("child-activity-{order}"), true);
        let harness = AcpHarness::graff()
            .with_executable(root.path().join("agent.py"))
            .with_preview_stdio(true);
        let events = run_to_end(&harness, req, controls().0).await;
        assert_eq!(events.iter().filter(|e| matches!(e, AgentEvent::ToolProgress { state, .. } if state.as_deref() == Some("child-permission"))).count(), 1);
        assert!(traffic(&root).contains("approval {\"outcome\": {\"outcome\": \"cancelled\"}}"));
    }
}

#[tokio::test]
async fn preview_attention_requires_current_exact_match_and_clears() {
    for (mode, expected) in [
        ("owned-stale", &[][..]),
        ("id-mismatch", &[][..]),
        ("tool-mismatch", &[][..]),
        ("empty-tool-mismatch", &[][..]),
        ("metadata-first", &["child-permission", "cleared"][..]),
    ] {
        assert_child_attention(mode, expected).await;
    }
}

#[tokio::test]
async fn preview_attention_explicit_clear_retires_unmatched_request() {
    assert_child_attention("null-clear", &[]).await;
}

async fn assert_child_attention(mode: &str, expected: &[&str]) {
    let (root, _, req) = fixture(&format!("child-activity-{mode}"), true);
    let harness = AcpHarness::graff()
        .with_executable(root.path().join("agent.py"))
        .with_preview_stdio(true);
    let events = run_to_end(&harness, req, controls().0).await;
    assert_eq!(dones(&events), [(DoneStatus::Completed, None)]);
    let attention: Vec<_> = events
        .iter()
        .filter_map(|event| match event {
            AgentEvent::ToolProgress { id, state, .. }
                if id.starts_with("harness:acp-preview:child:") =>
            {
                state.as_deref()
            }
            _ => None,
        })
        .collect();
    assert_eq!(attention, expected, "{mode}");
}

#[tokio::test]
async fn preview_status_stale_unauthorized_and_elicitation_are_fail_closed() {
    for (mode, expected) in [
        ("child-activity-stale", 0),
        ("child-activity-elicitation", 1),
    ] {
        let (root, _, req) = fixture(mode, true);
        let harness = AcpHarness::graff()
            .with_executable(root.path().join("agent.py"))
            .with_preview_stdio(true);
        let mut ctl = controls().0;
        ctl.request_input = Box::new(|_| panic!("child status must not solicit input"));
        let events = run_to_end(&harness, req, ctl).await;
        assert_eq!(dones(&events), [(DoneStatus::Completed, None)]);
        assert_eq!(events.iter().filter(|event| matches!(event, AgentEvent::ToolProgress { state, .. } if matches!(state.as_deref(), Some("child-permission" | "child-elicitation")))).count(), expected);
    }
    let (root, _, req) = fixture("recovery", false);
    let harness = AcpHarness::graff().with_executable(root.path().join("agent.py"));
    let (ctl, _steer, _) = controls();
    let mut events = harness.run(req, ctl).await.unwrap();
    tokio::time::timeout(Duration::from_secs(8), async {
        while let Some(event) = events.next().await {
            let event = event.unwrap();
            assert!(!matches!(event, AgentEvent::ToolProgress { ref id, .. } if id.starts_with("harness:acp-preview:")));
            if matches!(event, AgentEvent::Done { status: DoneStatus::Completed, .. }) { return; }
        }
        panic!("v1 did not complete");
    }).await.unwrap();
}

#[tokio::test]
async fn preview_reports_only_live_owned_network_recovery() {
    let (root, _, req) = fixture("recovery", true);
    let harness = AcpHarness::graff()
        .with_executable(root.path().join("agent.py"))
        .with_preview_stdio(true);
    let events = run_to_end(&harness, req, controls().0).await;
    let status: Vec<_> = events
        .iter()
        .filter_map(|event| match event {
            AgentEvent::ToolProgress { id, output, state }
                if id.starts_with("harness:acp-preview:") =>
            {
                Some((output.as_str(), state.as_deref()))
            }
            _ => None,
        })
        .collect();
    assert_eq!(status.len(), 2, "one report and one terminal clear");
    assert!(status[0].0.contains("stream_dropped"));
    assert_eq!(status[1].1, Some("cleared"));
}

#[tokio::test]
async fn preview_child_terminal_outcome_is_not_parent_success() {
    for resume in [None, Some("synthetic-session".into())] {
        let (_root, harness, mut req) = fixture("child-terminal-matrix", true);
        req.resume = resume;
        let events = run_to_end(&harness, req, controls().0).await;
        assert_eq!(dones(&events), [(DoneStatus::Completed, None)]);
        let mut texts = std::collections::HashMap::new();
        let mut children = std::collections::HashMap::new();
        for event in &events {
            let AgentEvent::Subagent {
                parent_tool_use_id,
                event,
            } = event
            else {
                continue;
            };
            match event.as_ref() {
                AgentEvent::TextDelta { text } => {
                    assert_ne!(text, "Do not republish history");
                    texts.insert(parent_tool_use_id, text.as_str());
                }
                AgentEvent::Done { status, error, .. } => {
                    let child = texts
                        .get(parent_tool_use_id)
                        .expect("initial idle must not finish a child");
                    assert!(
                        children
                            .insert(*child, (*status, error.as_deref()))
                            .is_none(),
                        "duplicate terminal for {child}"
                    );
                }
                _ => {}
            }
        }
        assert_eq!(children.len(), 8);
        assert_eq!(children["finished"], (DoneStatus::Completed, None));
        assert_eq!(children["stopped"], (DoneStatus::Cancelled, None));
        assert_eq!(children["child"].0, DoneStatus::Errored);
        let reason = children["child"].1.unwrap();
        assert!(reason.starts_with("Synthetic failure "));
        assert!(reason.len() <= 512 && !reason.contains(['\n', '\u{202e}']));
        assert_eq!(children["refused"].0, DoneStatus::Errored);
        assert_eq!(children["unreported"].0, DoneStatus::Disconnected);
        assert_eq!(children["unrecognized"].0, DoneStatus::Disconnected);
        for child in ["token-limit", "turn-limit"] {
            assert_eq!(
                children[child],
                (
                    DoneStatus::Errored,
                    Some("The subagent reached a limit before reporting completion.")
                ),
                "{child}"
            );
        }
    }
}

#[tokio::test]
async fn preview_session_message_parent_to_child() {
    check_session_message("outgoing").await;
}

#[tokio::test]
async fn preview_session_message_child_to_parent() {
    check_session_message("incoming").await;
}

async fn check_session_message(direction: &str) {
    {
        // A separate fixture/chat uses the same agent-local IDs. Neither
        // direction may suppress a message in an unrelated conversation.
        for _ in 0..2 {
            let (root, harness, req) = fixture(&format!("communication-{direction}"), true);
            let live = run_to_end(&harness, req.clone(), controls().0).await;
            let mut resume = req;
            resume.resume = Some("synthetic-session".into());
            let replayed = run_to_end(&harness, resume, controls().0).await;
            let wire = traffic(&root);
            let wire: Vec<_> = wire
                .lines()
                .filter(|line| line.starts_with("wire "))
                .collect();
            assert_eq!(
                wire,
                [
                    "wire initialize other",
                    "wire session/new other",
                    "wire session/prompt parent",
                    "wire initialize other",
                    "wire session/resume parent",
                    "wire session/prompt parent"
                ],
                "only the two initiating parent submissions may send prompts"
            );
            for events in [&live, &replayed] {
                assert_eq!(dones(events), [(DoneStatus::Completed, None)]);
                assert!(
                    !events
                        .iter()
                        .any(|event| matches!(event, AgentEvent::UserMessage { .. }))
                );
                assert!(!events.iter().any(|event| matches!(event, AgentEvent::TextDelta { text } if text.contains("handoff"))));
            }
            let rows = |events: &[AgentEvent]| {
                events
                    .iter()
                    .filter_map(|event| match event {
                        AgentEvent::ToolCall {
                            id,
                            call: ToolCall::AgentCommunication { outgoing, .. },
                        } if *outgoing == (direction == "outgoing") => Some(id.clone()),
                        _ => None,
                    })
                    .collect::<Vec<_>>()
            };
            assert!(live.iter().any(|event| matches!(event, AgentEvent::Subagent { event, .. } if matches!(event.as_ref(), AgentEvent::TextDelta { text } if text == "Synthetic child reply"))));
            let live_rows = rows(&live);
            let replay_rows = rows(&replayed);
            println!(
                "{direction}: live rows {}, replay additions {}",
                live_rows.len(),
                replay_rows.len()
            );
            assert_eq!(live_rows.len(), 1, "{direction} visible communication rows");
            assert!(
                replay_rows.is_empty(),
                "replay and mirrored repeat must not publish a new row"
            );
            assert!(live.iter().any(|event| matches!(event, AgentEvent::ToolResult { id, output: Some(text), .. } if id == &live_rows[0] && text == "Synthetic agent handoff")));
        }
    }
}

#[tokio::test]
async fn preview_targeted_tool_cancel_keeps_foreground_stop_separate() {
    use harness_adapters::acp::PreviewCancelTarget;
    let (root, harness, req) = fixture("targeted", true);
    let (mut ctl, _, _) = controls();
    ctl.origin = Some(harness_adapters::RunOrigin {
        chat_id: "owner".into(),
        ..Default::default()
    });
    let mut events = harness.run(req, ctl).await.unwrap();
    tokio::time::timeout(Duration::from_secs(10), async {
        while let Some(event) = events.next().await {
            if matches!(
                event.unwrap(),
                AgentEvent::Done {
                    status: DoneStatus::Completed,
                    ..
                }
            ) {
                let target = PreviewCancelTarget::Tool {
                    session: "synthetic-session".into(),
                    id: "owned".into(),
                };
                assert!(
                    !harness
                        .cancel_preview_target("other-chat", target.clone())
                        .await
                );
                assert!(
                    !harness
                        .cancel_preview_target(
                            "owner",
                            PreviewCancelTarget::Tool {
                                session: "foreign".into(),
                                id: "owned".into()
                            }
                        )
                        .await
                );
                assert!(harness.cancel_preview_target("owner", target).await);
                break;
            }
        }
        let tail: Vec<_> = events.by_ref().collect().await;
        assert!(tail.into_iter().any(|event| matches!(
            event.unwrap(),
            AgentEvent::BackgroundTask { running: false, .. }
        )));
    })
    .await
    .unwrap();
    assert_eq!(
        traffic(&root)
            .lines()
            .filter(|line| *line == "tool_call/cancel")
            .count(),
        1
    );
    assert!(!traffic(&root).contains("session/cancel"));
}

#[tokio::test]
async fn preview_requires_each_replay_barrier_before_submission() {
    let (root, harness, mut req) = fixture("missing-child-barrier", true);
    req.resume = Some("synthetic-session".into());
    let events = run_to_end(&harness, req, controls().0).await;
    assert!(
        matches!(dones(&events).as_slice(), [(DoneStatus::Errored, Some(message))] if message.contains("replay barrier"))
    );
    assert_eq!(traffic(&root), "initialize 2\nsession/resume\n");
    assert!(
        !events
            .iter()
            .any(|event| matches!(event, AgentEvent::TextDelta { .. }))
    );
}

#[tokio::test]
async fn preview_scope_separates_tool_ids_and_rejects_foreign_interaction() {
    let (root, harness, req) = fixture("interaction", true);
    let events = run_to_end(&harness, req, controls().0).await;
    assert_eq!(dones(&events), [(DoneStatus::Completed, None)]);
    let tools: Vec<_> = events
        .iter()
        .filter_map(|e| match e {
            AgentEvent::ToolCall {
                id,
                call: ToolCall::Unknown { name, .. },
            } => Some((id, name.as_str())),
            _ => None,
        })
        .collect();
    assert_eq!(
        tools.iter().map(|(_, name)| *name).collect::<Vec<_>>(),
        ["Root tool", "Child tool"]
    );
    assert_ne!(tools[0].0, tools[1].0);
    let lifecycle: Vec<_> = events
        .iter()
        .filter_map(|event| match event {
            AgentEvent::BackgroundTask { running, .. } => Some(*running),
            _ => None,
        })
        .collect();
    assert_eq!(lifecycle, [true, false]);
    let traffic = traffic(&root);
    assert!(traffic.contains("foreign-form {\"action\": \"decline\"}"));
    assert!(traffic.contains("approval {\"outcome\": {\"outcome\": \"cancelled\"}}"));
    assert!(
        traffic.contains("owned-form {\"action\": \"accept\", \"content\": {\"answer\": \"Yes\"}}")
    );
}

#[tokio::test]
async fn preview_selector_is_per_request_on_one_adapter() {
    let (root, _, mut req) = fixture("normal", false);
    let harness = AcpHarness::graff().with_executable(root.path().join("agent.py"));
    assert!(harness.supports_steering_for(&req));
    req.model_options
        .insert("harnessAcpV2Preview".into(), serde_json::json!(true));
    assert!(!harness.supports_steering_for(&req));
    let events = run_to_end(&harness, req.clone(), controls().0).await;
    assert_eq!(dones(&events), [(DoneStatus::Completed, None)]);
    req.model_options.clear();
    assert!(harness.supports_steering_for(&req));
    let (ctl, steering, _) = controls();
    let mut stream = harness.run(req, ctl).await.unwrap();
    tokio::time::timeout(Duration::from_secs(10), async {
        while let Some(event) = stream.next().await {
            if matches!(
                event.unwrap(),
                AgentEvent::Done {
                    status: DoneStatus::Completed,
                    ..
                }
            ) {
                return;
            }
        }
        panic!("v1 did not complete");
    })
    .await
    .unwrap();
    drop(steering);
    assert!(traffic(&root).contains("initialize 1\nsession/new\nsession/prompt v1\n"));
}

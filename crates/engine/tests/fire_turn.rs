//! Engine turn decisions, without the async host or a wall clock.
#[path = "../src/fire_turn.rs"]
mod fire_turn;
use fire_turn::*;

fn flags<const N: usize>() -> impl Iterator<Item = [bool; N]> {
    (0..1usize << N).map(|bits| std::array::from_fn(|i| bits & (1 << i) != 0))
}

#[test]
fn completion_separates_success_notification_and_parking() {
    for [cancelled, active, pending, interrupted, steerable] in flags() {
        let end = finish(
            End::Completed,
            cancelled,
            active,
            pending,
            interrupted,
            steerable,
        );
        assert!(end.success && !end.aborted && !end.errored);
        assert_eq!(
            end.notify,
            matches!((cancelled, active, pending), (false, true, false)),
            "cancelled={cancelled} active={active} pending={pending}"
        );
        assert_eq!(
            end.park,
            steerable && !cancelled,
            "steerable={steerable} cancelled={cancelled}"
        );
    }
}

#[test]
fn only_a_turn_interrupt_can_preserve_a_steerable_run() {
    for [cancelled, active, pending, interrupted, steerable] in flags() {
        let end = finish(
            End::Interrupted,
            cancelled,
            active,
            pending,
            interrupted,
            steerable,
        );
        assert!(end.aborted && !end.success && !end.notify && !end.errored);
        assert_eq!(
            end.park,
            matches!((cancelled, interrupted, steerable), (false, true, true)),
            "cancelled={cancelled} turn_interrupted={interrupted} steerable={steerable}"
        );
    }
}

#[test]
fn failures_never_park_even_with_a_stale_interrupt() {
    for (status, name, aborted, errored) in [
        (End::Errored, "error", false, true),
        (End::Cancelled, "cancel", true, false),
        (End::Disconnected, "disconnect", true, false),
    ] {
        for [cancelled, active, pending, interrupted, steerable] in flags() {
            let end = finish(status, cancelled, active, pending, interrupted, steerable);
            assert_eq!((end.aborted, end.errored), (aborted, errored), "{name}");
            assert!(!end.success && !end.notify && !end.park, "{name}");
        }
    }
}

// Classify synthetic ages explicitly, including equal low words on either side of 12 h.
const AGES_MS: [(Option<i64>, bool); 10] = [
    (None, false),
    (Some(i64::MIN), true),
    (Some(-1), true),
    (Some(0), true),
    (Some(1), true),
    (Some(43_199_999), true),
    (Some(43_200_000), false),
    (Some(43_200_001), false),
    (Some(1 << 32), false),
    (Some(i64::MAX), false),
];
const ATTEMPTS: [u32; 7] = [0, 1, 2, 3, 4, 1 << 16, u32::MAX];

#[test]
fn an_open_question_always_survives_recovery() {
    for (age, _) in AGES_MS {
        for attempts in ATTEMPTS {
            for prompt in [false, true] {
                assert!(
                    matches!(recovery(age, true, prompt, attempts), Recovery::AwaitAnswer),
                    "age={age:?} prompt={prompt} attempts={attempts}"
                );
            }
        }
    }
}

#[test]
fn resume_requires_a_fresh_entry_prompt_and_remaining_attempt() {
    for (age, fresh) in AGES_MS {
        for attempts in ATTEMPTS {
            for prompt in [false, true] {
                let result = recovery(age, false, prompt, attempts);
                if fresh && prompt && matches!(attempts, 0..=2) {
                    assert!(
                        matches!(result, Recovery::Resume),
                        "age={age:?} attempts={attempts}"
                    );
                } else {
                    assert!(
                        matches!(result, Recovery::Settle),
                        "age={age:?} prompt={prompt} attempts={attempts}"
                    );
                }
            }
        }
    }
}

#[test]
fn elapsed_base_belongs_only_to_the_current_turn() {
    for [fresh, was_active] in flags() {
        assert!(matches!(
            clock(false, false, fresh, was_active),
            Clock::Clear
        ));
        assert!(matches!(clock(false, true, fresh, was_active), Clock::Hold));
        // Working wins even if the caller also sets awaiting.
        for awaiting in [false, true] {
            let result = clock(true, awaiting, fresh, was_active);
            if !fresh && was_active {
                assert!(matches!(result, Clock::Resume), "awaiting={awaiting}");
            } else {
                assert!(
                    matches!(result, Clock::Start),
                    "awaiting={awaiting} fresh={fresh} was_active={was_active}"
                );
            }
        }
    }
}

#[test]
fn any_queue_blocker_holds_the_head() {
    for [in_flight, earlier_command, paused] in flags() {
        assert_eq!(
            drain(in_flight, earlier_command, paused),
            (in_flight, earlier_command, paused) == (false, false, false),
            "in_flight={in_flight} earlier_command={earlier_command} paused={paused}"
        );
    }
}

#[test]
fn only_update_stop_checks_identity_before_idleness() {
    for [right_pid, idle] in flags() {
        assert!(matches!(stop(false, right_pid, idle), Stop::Allow));
    }
    for idle in [false, true] {
        assert!(matches!(stop(true, false, idle), Stop::Changed));
    }
    assert!(matches!(stop(true, true, false), Stop::Busy));
    assert!(matches!(stop(true, true, true), Stop::Allow));
}

#[test]
fn journal_flushes_only_matching_deltas_at_the_limit() {
    assert_eq!(DELTA_MS, 1000);
    for [delta, appended, stale] in flags() {
        // High bits alone must also trigger a commit across the scalar ABI.
        for bytes in [0, 32_767, 32_768, 65_536, usize::MAX / 2 + 1, usize::MAX] {
            let action = stream(delta, appended, bytes, stale);
            match (delta, appended) {
                (false, _) => assert!(matches!(action, Stream::Publish)),
                (true, false) => assert!(matches!(action, Stream::Replace)),
                _ if stale || bytes >= 32_768 => assert!(matches!(action, Stream::Commit)),
                _ => assert!(matches!(action, Stream::Hold)),
            }
        }
    }
}

#[test]
fn changed_configuration_precedes_mailbox_availability() {
    for [same, images, supports, steerable, mcp] in flags() {
        let decision = route(same, images, supports, steerable, mcp);
        if !same || !mcp || (images && !supports) {
            assert!(matches!(decision, Route::Replace));
        } else if steerable {
            assert!(matches!(decision, Route::Steer));
        } else {
            assert!(matches!(decision, Route::Closed));
        }
    }
}

#[test]
fn errors_hold_pending_steers_even_on_cancellation() {
    for [failed, cancelled, pending] in flags() {
        let action = orphan(failed, cancelled, pending);
        match (pending, failed, cancelled) {
            (true, true, _) => assert!(matches!(action, Orphan::Hold)),
            (true, false, false) => assert!(matches!(action, Orphan::Retry)),
            _ => assert!(matches!(action, Orphan::Discard)),
        }
    }
}

#[test]
fn human_origin_lasts_until_the_turn_boundary() {
    for [active, previous, incoming] in flags() {
        assert_eq!(
            human(active, previous, incoming),
            incoming || (active && previous)
        );
    }
}

#[test]
fn count_limit_prevents_new_resumes_but_does_not_stop_streaming() {
    for [running, count_limit, time_limit] in flags() {
        assert_eq!(
            within_limits(running, count_limit, time_limit),
            !(time_limit || (!running && count_limit))
        );
    }
}

#[test]
fn watchdog_never_parks_questions_or_foreground_tools() {
    for [idle, cancelled, steerable, continued, authoritative] in flags() {
        assert_eq!(
            watch(idle, cancelled, steerable, continued, authoritative),
            (idle, cancelled, steerable) == (false, false, true) && (continued || !authoritative)
        );
    }
    for [continued, question, tool, timeout] in flags() {
        let action = window(continued, question, tool, timeout);
        if question || (tool && !(continued && timeout)) {
            assert!(matches!(action, Window::Off));
        } else if tool {
            assert!(matches!(action, Window::OpenTool));
        } else if continued {
            assert!(matches!(action, Window::Short));
        } else {
            assert!(matches!(action, Window::Normal));
        }
    }
}

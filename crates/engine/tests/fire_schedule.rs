//! Sync scheduling decisions without a host, clock, or store.
#[path = "../src/fire_schedule.rs"]
mod fire_schedule;
use fire_schedule::*;

fn flags<const N: usize>() -> impl Iterator<Item = [bool; N]> {
    (0..1usize << N).map(|bits| std::array::from_fn(|i| bits & (1 << i) != 0))
}

#[test]
fn only_real_slot_pressure_ends_linger() {
    for [paused, saturated, queued, local_pressure] in flags() {
        let expected = local_pressure || (paused, saturated, queued) == (false, true, true);
        assert_eq!(
            slots_needed(paused, saturated, queued, local_pressure),
            expected,
            "paused={paused} saturated={saturated} queued={queued} local_pressure={local_pressure}"
        );
    }
}

#[test]
fn background_skips_only_the_idle_age_requirement() {
    // The host still checks pending updates before retiring a candidate.
    for [caught_up, reopen, lingering, protected, old, background] in flags() {
        let expected = match (caught_up, reopen, lingering, protected) {
            (true, false, false, false) => old || background,
            _ => false,
        };
        assert_eq!(
            idle_candidate(caught_up, reopen, lingering, protected, old, background),
            expected,
            "caught_up={caught_up} reopen={reopen} lingering={lingering} \
             protected={protected} old={old} background={background}"
        );
    }
}

#[test]
fn focus_yields_to_overdue_work_every_fourth_turn() {
    for [overdue, focused, fourth] in flags() {
        let expected = matches!(
            (overdue, focused, fourth),
            (true, false, _) | (true, true, true)
        );
        assert_eq!(
            fair(overdue, focused, fourth),
            expected,
            "overdue={overdue} focused={focused} fourth={fourth}"
        );
    }
}

#[test]
fn rotation_needs_contention_and_no_outstanding_teardown_or_handoff() {
    for [healthy, local, global, handoff, stopping] in flags() {
        let expected = match (healthy, handoff, stopping) {
            (true, false, false) => local || global,
            _ => false,
        };
        assert_eq!(
            rotate(healthy, local, global, handoff, stopping),
            expected,
            "healthy={healthy} local={local} global={global} handoff={handoff} stopping={stopping}"
        );
    }
}

// Global-only contention excludes incomplete catch-up in the host, before eligible().
#[test]
fn unprotected_clients_can_yield_early_only_after_clean_catch_up() {
    for [caught_up, pending, served, service_turn, keep_latest, newer] in flags() {
        let expected = matches!(
            (served, caught_up, pending),
            (true, _, _) | (false, true, false)
        );
        assert_eq!(
            eligible(
                false,
                caught_up,
                pending,
                served,
                service_turn,
                keep_latest,
                newer
            ),
            expected,
            "caught_up={caught_up} pending={pending} served={served} \
             service_turn={service_turn} keep_latest={keep_latest} newer={newer}"
        );
    }
}

#[test]
fn service_turns_respect_protected_service_and_latest_focus() {
    for [caught_up, pending, served, keep_latest, newer] in flags() {
        assert_eq!(
            eligible(true, caught_up, pending, served, true, keep_latest, newer),
            (served, keep_latest) == (true, false),
            "caught_up={caught_up} pending={pending} served={served} \
             keep_latest={keep_latest} newer={newer}"
        );
    }
}

#[test]
fn only_newer_focus_displaces_a_protected_client_on_focus_turns() {
    for [caught_up, pending, served, keep_latest, newer] in flags() {
        assert_eq!(
            eligible(true, caught_up, pending, served, false, keep_latest, newer),
            newer,
            "caught_up={caught_up} pending={pending} served={served} \
             keep_latest={keep_latest} newer={newer}"
        );
    }
}

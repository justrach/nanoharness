//! Headless lifecycle decisions, independent of the async host and real credentials.
#[path = "../src/fire_main.rs"]
mod fire_main;

use fire_main::{Startup, quiescent, service, shutdown, startup};

#[test]
fn local_startup_never_prompts() {
    for attempted in [false, true] {
        assert!(matches!(startup(false, true, attempted), Startup::Assemble));
        assert!(matches!(startup(false, false, attempted), Startup::Reject));
    }
}

#[test]
fn ready_synced_profile_skips_sign_in() {
    assert!(matches!(startup(true, true, false), Startup::Assemble));
}

#[test]
fn onboarding_unlocks_synced_startup() {
    assert!(matches!(startup(true, false, false), Startup::SignIn));
    assert!(matches!(startup(true, true, true), Startup::Assemble));
}

#[test]
fn incomplete_onboarding_stops_after_one_attempt() {
    assert!(matches!(startup(true, false, false), Startup::SignIn));
    assert!(matches!(startup(true, false, true), Startup::Reject));
}

#[test]
fn sandbox_keeps_tokens_private_and_disables_agent_terminals() {
    for synced in [false, true] {
        for terminal_support in [false, true] {
            let plan = service(synced, true, terminal_support);
            assert!(!plan.publish_tokens);
            assert!(!plan.agent_terminals);
            assert_eq!(plan.watch_sign_out, synced);
        }
    }
}

#[test]
fn host_services_follow_platform_and_scope() {
    for synced in [false, true] {
        for terminal_support in [false, true] {
            let plan = service(synced, false, terminal_support);
            assert!(plan.publish_tokens);
            assert_eq!(plan.agent_terminals, terminal_support);
            assert_eq!(plan.watch_sign_out, synced);
        }
    }
}

#[test]
fn any_busy_resource_blocks_restart() {
    for busy in 0u8..16 {
        let [session, terminal, update, agent_terminal] = [1, 2, 4, 8].map(|bit| busy & bit != 0);
        assert_eq!(
            quiescent(session, terminal, update, agent_terminal),
            busy == 0,
            "session={session} terminal={terminal} update={update} agent_terminal={agent_terminal}"
        );
    }
}

#[test]
fn replay_classifies_full_width_sequences_and_counts() {
    let (keep, stop, reset) = (0, 1, 2);
    for seen in [0, 1, u64::MAX] {
        assert_eq!(fire_main::replay_decision(0, u64::MAX, seen), keep);
        assert_eq!(fire_main::replay_decision(u64::MAX, u64::MAX, seen), stop);
        assert_eq!(
            fire_main::replay_decision(u64::MAX, 0, seen),
            if seen == 0 { reset } else { stop }
        );
    }
}

#[test]
fn replay_uses_high_bits_even_when_low_words_match() {
    let (keep, stop, reset) = (0, 1, 2);
    let high = 1u64 << 32;
    assert_eq!(fire_main::replay_decision(0, high, 0), keep);
    assert_eq!(fire_main::replay_decision(high, 0, 0), reset);
    assert_eq!(fire_main::replay_decision(1, 0, high), stop);
}

#[test]
fn shutdown_separates_revocation_from_token_cleanup() {
    for (synced, revoked, disconnect_with_grace) in [
        (false, false, false),
        (false, true, false),
        (true, false, false),
        (true, true, true),
    ] {
        for sandbox in [false, true] {
            let plan = shutdown(synced, sandbox, revoked);
            assert_eq!(
                (plan.disconnect_edge, plan.remove_tokens),
                (disconnect_with_grace, !sandbox),
                "synced={synced} sandbox={sandbox} revoked={revoked}"
            );
        }
    }
}

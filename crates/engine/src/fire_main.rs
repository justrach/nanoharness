//! Typed boundary for main.fire. Native and portable builds execute the same
//! Fire program. The host supplies observations and performs the selected I/O.

#[cfg(not(fire_native))]
#[allow(dead_code)]
#[path = "fire_program.rs"]
mod generated;
#[cfg(not(fire_native))]
use generated::{MAIN, REPLAY};

#[cfg(fire_native)]
#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_main(phase: u64, a: u64, b: u64, c: u64, d: u64) -> u64;
    fn harness_replay_decision(cursor: u64, seq: u64, seen: u64) -> u64;
}

fn decide(phase: usize, a: bool, b: bool, c: bool, d: bool) -> u64 {
    #[cfg(fire_native)]
    // SAFETY: main.fire exports five scalar u64 arguments with no preconditions.
    unsafe {
        nanoharness_main(phase as u64, a.into(), b.into(), c.into(), d.into())
    }
    #[cfg(not(fire_native))]
    {
        let index = a as usize | (b as usize) << 1 | (c as usize) << 2 | (d as usize) << 3;
        MAIN[phase][index].into()
    }
}

pub(crate) enum Startup {
    Reject,
    SignIn,
    Assemble,
}

pub(crate) fn startup(synced: bool, ready: bool, attempted: bool) -> Startup {
    match decide(0, synced, ready, attempted, false) {
        1 => Startup::SignIn,
        2 => Startup::Assemble,
        _ => Startup::Reject,
    }
}

pub(crate) struct Service {
    pub(crate) publish_tokens: bool,
    pub(crate) agent_terminals: bool,
    pub(crate) watch_sign_out: bool,
}

pub(crate) fn service(synced: bool, sandbox: bool, terminal_support: bool) -> Service {
    let effects = decide(1, synced, sandbox, terminal_support, false);
    Service {
        publish_tokens: effects & 1 != 0,
        agent_terminals: effects & 2 != 0,
        watch_sign_out: effects & 4 != 0,
    }
}

pub(crate) fn quiescent(session: bool, terminal: bool, update: bool, agent_terminal: bool) -> bool {
    decide(2, session, terminal, update, agent_terminal) == 1
}

pub(crate) struct Shutdown {
    pub(crate) disconnect_edge: bool,
    pub(crate) remove_tokens: bool,
}

pub(crate) fn shutdown(synced: bool, sandbox: bool, revoked: bool) -> Shutdown {
    let effects = decide(3, synced, sandbox, revoked, false);
    Shutdown {
        disconnect_edge: effects & 1 != 0,
        remove_tokens: effects & 2 != 0,
    }
}

pub(crate) fn replay_decision(cursor: u64, seq: u64, seen: u64) -> u64 {
    #[cfg(fire_native)]
    // SAFETY: replay.fire accepts all three u64 inputs without preconditions.
    unsafe {
        harness_replay_decision(cursor, seq, seen)
    }
    #[cfg(not(fire_native))]
    {
        let order = (seq.cmp(&cursor) as i8 + 1) as usize;
        REPLAY[(seen != 0) as usize][order].into()
    }
}

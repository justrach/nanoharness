//! Scalar bridge to schedule.fire. Portable builds use its generated decisions.
#[cfg(not(fire_native))]
#[allow(dead_code)]
#[path = "fire_program.rs"]
mod generated;

#[cfg(fire_native)]
#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_schedule(phase: u64, mask: u64) -> u64;
}

fn decide(phase: usize, flags: &[bool]) -> bool {
    let mask = flags.iter().rev().fold(0usize, |m, &b| m * 2 + b as usize);
    #[cfg(fire_native)]
    // SAFETY: schedule.fire accepts two unrestricted u64 values, with no pointers or state.
    unsafe {
        nanoharness_schedule(phase as u64, mask as u64) == 1
    }
    #[cfg(not(fire_native))]
    {
        generated::SCHEDULE[phase][mask] == 1
    }
}

pub(crate) fn slots_needed(
    paused: bool,
    saturated: bool,
    queued: bool,
    local_pressure: bool,
) -> bool {
    decide(0, &[paused, saturated, queued, local_pressure])
}

pub(crate) fn idle_candidate(
    caught_up: bool,
    reopen: bool,
    lingering: bool,
    protected: bool,
    old: bool,
    background: bool,
) -> bool {
    decide(
        1,
        &[caught_up, reopen, lingering, protected, old, background],
    )
}

pub(crate) fn fair(overdue: bool, focused: bool, fourth: bool) -> bool {
    decide(2, &[overdue, focused, fourth])
}

pub(crate) fn rotate(
    healthy: bool,
    local: bool,
    global: bool,
    handoff: bool,
    stopping: bool,
) -> bool {
    decide(3, &[healthy, local, global, handoff, stopping])
}

pub(crate) fn eligible(
    protected: bool,
    caught_up: bool,
    pending: bool,
    served: bool,
    service_turn: bool,
    keep_latest: bool,
    newer: bool,
) -> bool {
    decide(
        4,
        &[
            protected,
            caught_up,
            pending,
            served,
            service_turn,
            keep_latest,
            newer,
        ],
    )
}

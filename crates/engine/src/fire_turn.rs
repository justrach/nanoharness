//! Typed observations and effects for turn.fire. No storage or async ownership
//! crosses the scalar ABI. The offline tables use the same argument bit order.
#[allow(dead_code)]
#[path = "fire_program.rs"]
mod generated;

pub(crate) use generated::{DELTA_BYTES, DELTA_MS, MAX_AUTO_RESUME, RESUME_FRESH_MS};

#[cfg(fire_native)]
#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_turn(phase: u64, a: u64, b: u64, c: u64, d: u64, e: u64) -> u64;
}

fn decide(phase: usize, [a, b, c, d, e]: [bool; 5]) -> u8 {
    #[cfg(fire_native)]
    // SAFETY: turn.fire is total over scalar inputs; these phases return <32.
    unsafe {
        nanoharness_turn(
            phase as u64,
            a.into(),
            b.into(),
            c.into(),
            d.into(),
            e.into(),
        ) as u8
    }
    #[cfg(not(fire_native))]
    {
        let index = a as usize
            | (b as usize) << 1
            | (c as usize) << 2
            | (d as usize) << 3
            | (e as usize) << 4;
        generated::TURN[phase][index]
    }
}

#[derive(Clone, Copy)]
pub(crate) enum End {
    Completed,
    Errored,
    Interrupted,
    Cancelled,
    Disconnected,
}

pub(crate) struct Finish {
    pub(crate) aborted: bool,
    pub(crate) success: bool,
    pub(crate) notify: bool,
    pub(crate) park: bool,
    pub(crate) errored: bool,
}

pub(crate) fn finish(
    end: End,
    cancelled: bool,
    active: bool,
    pending: bool,
    turn_interrupted: bool,
    steerable: bool,
) -> Finish {
    let effects = decide(
        end as usize,
        [cancelled, active, pending, turn_interrupted, steerable],
    );
    Finish {
        aborted: effects & 1 != 0,
        success: effects & 2 != 0,
        notify: effects & 4 != 0,
        park: effects & 8 != 0,
        errored: effects & 16 != 0,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Recovery {
    Settle,
    Resume,
    AwaitAnswer,
}

pub(crate) fn recovery(age: Option<i64>, question: bool, prompt: bool, attempts: u32) -> Recovery {
    let fresh = age.is_some_and(|ms| ms < RESUME_FRESH_MS);
    match decide(
        5,
        [fresh, question, prompt, attempts < MAX_AUTO_RESUME, false],
    ) {
        1 => Recovery::Resume,
        2 => Recovery::AwaitAnswer,
        _ => Recovery::Settle,
    }
}

pub(crate) enum Clock {
    Clear,
    Start,
    Resume,
    Hold,
}

pub(crate) fn clock(working: bool, awaiting: bool, fresh: bool, active: bool) -> Clock {
    match decide(6, [working, awaiting, fresh, active, false]) {
        1 => Clock::Start,
        2 => Clock::Resume,
        3 => Clock::Hold,
        _ => Clock::Clear,
    }
}

pub(crate) fn drain(busy: bool, earlier: bool, paused: bool) -> bool {
    decide(7, [busy, earlier, paused, false, false]) == 1
}

pub(crate) enum Stop {
    Allow,
    Changed,
    Busy,
}

pub(crate) fn stop(update: bool, same_pid: bool, idle: bool) -> Stop {
    match decide(8, [update, same_pid, idle, false, false]) {
        0 => Stop::Allow,
        1 => Stop::Changed,
        _ => Stop::Busy,
    }
}

pub(crate) enum Stream {
    Publish,
    Replace,
    Hold,
    Commit,
}

pub(crate) fn stream(delta: bool, appended: bool, bytes: usize, stale: bool) -> Stream {
    match decide(9, [delta, appended, bytes >= DELTA_BYTES, stale, false]) {
        0 => Stream::Publish,
        1 => Stream::Replace,
        2 => Stream::Hold,
        _ => Stream::Commit,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Route {
    Replace,
    Steer,
    Closed,
}

pub(crate) fn route(same: bool, images: bool, supports: bool, steerable: bool, mcp: bool) -> Route {
    match decide(10, [same, images, supports, steerable, mcp]) {
        1 => Route::Steer,
        2 => Route::Closed,
        _ => Route::Replace,
    }
}

pub(crate) enum Orphan {
    Discard,
    Hold,
    Retry,
}

pub(crate) fn orphan(failed: bool, cancelled: bool, pending: bool) -> Orphan {
    match decide(11, [failed, cancelled, pending, false, false]) {
        0 => Orphan::Discard,
        2 => Orphan::Retry,
        _ => Orphan::Hold,
    }
}

pub(crate) fn human(active: bool, previous: bool, incoming: bool) -> bool {
    decide(12, [active, previous, incoming, false, false]) == 1
}

pub(crate) fn within_limits(running: bool, count_limit: bool, time_limit: bool) -> bool {
    decide(13, [running, count_limit, time_limit, false, false]) == 1
}

pub(crate) fn watch(
    idle: bool,
    cancelled: bool,
    steerable: bool,
    continued: bool,
    authoritative: bool,
) -> bool {
    decide(14, [idle, cancelled, steerable, continued, authoritative]) == 1
}

pub(crate) enum Window {
    Off,
    Normal,
    Short,
    OpenTool,
}

pub(crate) fn window(continued: bool, question: bool, tool: bool, timeout: bool) -> Window {
    match decide(15, [continued, question, tool, timeout, false]) {
        1 => Window::Normal,
        2 => Window::Short,
        3 => Window::OpenTool,
        _ => Window::Off,
    }
}

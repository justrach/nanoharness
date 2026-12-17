//! Hardware-pointer click tracker with consumption reset. Zero `nanoui`.
pub const Tracker = struct {
    down_real: bool = false,
    up_real: bool = false,

    /// kCGEventSourceStateHIDSystemState: the hardware's own state.
    pub const hid_state: i64 = 1;

    /// What a real click looks like: posted by no process, in the hardware's
    /// state. Anything posted by a program names its process.
    pub fn isHardware(source_pid: i64, source_state: i64) bool {
        return source_pid == 0 and source_state == hid_state;
    }

    pub fn noteDown(t: *Tracker, source_pid: i64, source_state: i64) void {
        t.down_real = isHardware(source_pid, source_state);
        t.up_real = false;
    }

    pub fn noteUp(t: *Tracker, source_pid: i64, source_state: i64) void {
        t.up_real = isHardware(source_pid, source_state);
    }

    pub fn peekReal(t: *const Tracker) bool {
        return t.down_real and t.up_real;
    }

    /// Returns whether the completed click was from real hardware, and resets
    /// `down_real` and `up_real` so stale hardware state never lingers.
    pub fn consumeReal(t: *Tracker) bool {
        const ok = t.down_real and t.up_real;
        t.down_real = false;
        t.up_real = false;
        return ok;
    }
};

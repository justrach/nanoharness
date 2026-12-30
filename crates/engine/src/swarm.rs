//! Fire admits a task. The engine owns reservations, permissions and attempts.
mod checkout;
mod host;
pub(crate) use host::{Action, Supervisor};

#[cfg(not(fire_native))]
#[allow(dead_code)]
#[path = "fire_program.rs"]
mod generated;

#[cfg(fire_native)]
#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_swarm(mask: u64) -> u64;
}

pub(crate) fn decide(mask: u64) -> u64 {
    #[cfg(fire_native)]
    // SAFETY: swarm.fire takes one unrestricted scalar. No pointers or shared state.
    unsafe {
        nanoharness_swarm(mask)
    }
    #[cfg(not(fire_native))]
    {
        u8::try_from(mask).map_or(5, |i| generated::SWARM[0][i as usize] as u64)
    }
}

pub(crate) fn worker(id: &str) -> bool {
    id.starts_with("swarm-")
}

pub(crate) fn apply_access(
    id: &str,
    default: harness_proto::Autonomy,
    request: &mut harness_proto::RunRequest,
) {
    if worker(id) {
        request.model_options.remove("mode");
        harness_proto::Autonomy::ReadOnly.apply(request);
    } else {
        default.apply(request);
    }
}

pub(crate) struct Plan {
    pub(crate) worker_count: usize,
    pub(crate) done: u8,
    pub(crate) running: u8,
    pub(crate) stopping: u8,
    pub(crate) granted: u8,
    pub(crate) cancelled: u8,
    pub(crate) paused: bool,
    pub(crate) synced: bool,
    pub(crate) budget: bool,
}

impl Plan {
    pub(crate) fn starts(&self) -> Vec<usize> {
        if !(2..=6).contains(&self.worker_count) {
            return Vec::new();
        }
        let workers = (1u8 << self.worker_count) - 1;
        let owned = self.running | self.stopping;
        let mut taken = owned.count_ones();
        let mut starts = Vec::new();
        for index in 0..=self.worker_count {
            let task = 1 << index;
            let ready = index < self.worker_count || self.done & workers == workers;
            let flags = [
                ready,
                self.granted & task != 0,
                taken < 2,
                self.cancelled & task != 0,
                self.synced,
                self.paused,
                self.budget,
                (owned | self.done) & task != 0,
            ];
            let mask = flags
                .iter()
                .rev()
                .fold(0, |mask, &b| mask * 2 + u64::from(b));
            if decide(mask) == 3 {
                taken += 1;
                starts.push(index);
            }
        }
        starts
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plan(worker_count: usize) -> Plan {
        Plan {
            worker_count,
            done: 0,
            running: 0,
            stopping: 0,
            granted: u8::MAX,
            cancelled: 0,
            paused: false,
            synced: true,
            budget: true,
        }
    }

    #[test]
    fn swarm_admission_preserves_every_reason_and_priority() {
        // From most significant to least: owned, budget, paused, synced,
        // cancelled, available slot, approved, dependencies complete.
        for bits in 0..=255u64 {
            let expected = match bits {
                b if b & 8 != 0 => 4,
                b if b & 16 == 0 => 5,
                b if b & 128 != 0 => 8,
                b if b & 32 != 0 => 6,
                b if b & 64 == 0 => 7,
                b if b & 1 == 0 => 0,
                b if b & 2 == 0 => 1,
                b if b & 4 == 0 => 2,
                _ => 3,
            };
            assert_eq!(decide(bits), expected, "mask {bits:08b}");
        }
        for unknown in [256, 256 + 87, u64::MAX] {
            assert_eq!(decide(unknown), 5, "reconcile unknown mask {unknown}");
        }
    }

    #[test]
    fn swarm_reserves_two_slots_in_order_including_unconfirmed_stops() {
        for count in 2..=6 {
            let mut p = plan(count);
            assert_eq!(p.starts(), [0, 1]);
            p.running = 0b01;
            assert_eq!(p.starts(), [1]);
            p.stopping = 0b10;
            assert!(p.starts().is_empty());
            p.running = 0;
            p.done = 0b01;
            if count >= 3 {
                assert_eq!(p.starts(), [2]);
            } else {
                assert!(p.starts().is_empty());
            }
        }
        for count in [0, 1, 7, 8, usize::MAX] {
            assert!(plan(count).starts().is_empty());
        }
    }

    #[test]
    fn swarm_verifier_waits_for_every_result_and_its_own_grant() {
        for count in 2..=6 {
            let mut p = plan(count);
            let workers = (1u8 << count) - 1;
            p.done = workers & !1;
            p.cancelled = 1;
            assert!(p.starts().is_empty());
            p.cancelled = 0;
            p.granted = workers & !1;
            assert!(p.starts().is_empty());
            p.granted = workers;
            assert_eq!(p.starts(), [0]);
            p.done = workers;
            assert!(p.starts().is_empty());
            p.granted = u8::MAX;
            assert_eq!(p.starts(), [count]);
            p.running = 1 << count;
            assert!(p.starts().is_empty());
            p.running = 0;
            p.done |= 1 << count;
            assert!(p.starts().is_empty());
        }
    }

    #[test]
    fn swarm_resume_reconciles_before_dispatch_and_obeys_pause_and_budget() {
        let mut p = plan(4);
        p.running = 0b10;
        p.synced = false;
        assert!(p.starts().is_empty());
        p.synced = true;
        p.paused = true;
        assert!(p.starts().is_empty());
        p.paused = false;
        p.budget = false;
        assert!(p.starts().is_empty());
        p.budget = true;
        p.cancelled = 0b01;
        assert_eq!(p.starts(), [2]);
    }
}

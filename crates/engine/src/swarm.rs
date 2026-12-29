pub(crate) fn decide(_mask: u64) -> u64 {
    u64::MAX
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
        Vec::new()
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
        for count in 2..=4 {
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
        for count in [0, 1, 5, usize::MAX] {
            assert!(plan(count).starts().is_empty());
        }
    }

    #[test]
    fn swarm_verifier_waits_for_every_result_and_its_own_grant() {
        for count in 2..=4 {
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

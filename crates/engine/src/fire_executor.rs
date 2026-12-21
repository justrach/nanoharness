//! Per-engine blocking jobs. Fire drives admission, worker dispatch and retirement;
//! the host supplies synchronization and owns the closures and their results.
use std::any::Any;
use std::collections::VecDeque;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::Duration;
use tokio::sync::{Notify, oneshot};

#[cfg(not(fire_native))]
#[allow(dead_code)]
#[path = "fire_program.rs"]
mod generated;

#[cfg(fire_native)]
#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_executor(phase: u64, state: u64) -> u64;
    fn nanoharness_worker(ctx: *mut std::ffi::c_void, state: u64) -> u64;
}

fn decide(phase: usize, state: u64) -> u64 {
    #[cfg(fire_native)]
    // SAFETY: executor.fire accepts two unrestricted integers.
    unsafe {
        nanoharness_executor(phase as u64, state)
    }
    #[cfg(not(fire_native))]
    {
        generated::EXECUTOR[phase][state as usize] as u64
    }
}

type Output = Box<dyn Any + Send>;

// Enter the submitting runtime and deliver results in one shared call site,
// not a separate copy of both operations for every closure type.
struct Job {
    runtime: tokio::runtime::Handle,
    work: Box<dyn FnOnce() -> Output + Send>,
    reply: Option<oneshot::Sender<Output>>,
}

impl Job {
    fn run(self) {
        let _context = self.runtime.enter();
        let value = (self.work)();
        if let Some(reply) = self.reply {
            let _ = reply.send(value);
        }
    }
}

#[derive(Default)]
struct Queue {
    jobs: VecDeque<Job>,
    workers: usize,
    idle: usize,
    closed: bool,
}

struct Pool {
    limit: usize,
    queue: Mutex<Queue>,
    ready: Condvar,
    drained: Notify,
}

#[derive(Clone)]
pub(crate) struct Executor(Arc<Pool>);

impl Executor {
    pub(crate) fn new(limit: usize) -> Self {
        assert!(limit > 0);
        Self(Arc::new(Pool {
            limit,
            queue: Mutex::default(),
            ready: Condvar::new(),
            drained: Notify::new(),
        }))
    }

    // Submit before returning, like spawn_blocking: dropping the reply does not
    // abandon a write or an import. Share one channel implementation for all T.
    pub(crate) fn spawn<T: Send + 'static, F: FnOnce() -> T + Send + 'static>(
        &self,
        work: F,
    ) -> impl Future<Output = Result<T, &'static str>> + Send + use<T, F> {
        let (tx, rx) = oneshot::channel::<Output>();
        let submitted = self.enqueue(Box::new(move || Box::new(work())), Some(tx));
        async move {
            submitted?;
            let value = rx.await.map_err(|_| "blocking job panicked")?;
            value
                .downcast::<T>()
                .map(|v| *v)
                .map_err(|_| "unexpected worker result")
        }
    }

    pub(crate) fn detach(&self, work: impl FnOnce() + Send + 'static) -> Result<(), &'static str> {
        self.enqueue(Box::new(move || Box::new(work())), None)
    }

    fn enqueue(
        &self,
        work: Box<dyn FnOnce() -> Output + Send>,
        reply: Option<oneshot::Sender<Output>>,
    ) -> Result<(), &'static str> {
        let job = Job {
            runtime: tokio::runtime::Handle::current(),
            work,
            reply,
        };
        let mut q = self.0.queue.lock().unwrap();
        let state = q.closed as u64
            | ((q.jobs.len() >= q.idle) as u64) << 1
            | ((q.workers < self.0.limit) as u64) << 2;
        match decide(0, state) {
            0 => return Err("blocking executor closed"),
            2 => {
                let pool = self.0.clone();
                // The new thread cannot observe the queue until we release it.
                match std::thread::Builder::new()
                    .name("fire-worker".into())
                    .spawn(move || pool.run())
                {
                    Ok(_) => q.workers += 1,
                    Err(_) if q.workers == 0 => return Err("could not start blocking worker"),
                    Err(_) => {} // an existing worker can still drain this job
                }
            }
            _ => {}
        }
        q.jobs.push_back(job);
        self.0.ready.notify_one();
        Ok(())
    }

    #[cfg(test)]
    pub(crate) fn counts_for_test(&self) -> Option<(usize, usize)> {
        let q = self.0.queue.try_lock().ok()?;
        Some((q.workers, q.idle))
    }

    pub(crate) fn close(&self) {
        self.0.queue.lock().unwrap().closed = true;
        self.0.ready.notify_all();
    }

    pub(crate) async fn shutdown(&self) {
        self.close();
        let drained = self.0.drained.notified();
        if self.0.queue.lock().unwrap().workers != 0 {
            drained.await;
        }
    }
}

// The lock spans snapshot -> Fire decision -> effect. No other thread can
// take a selected job, or enqueue between an idle exit and decrementing workers.
struct Worker<'a> {
    pool: &'a Pool,
    queue: Option<MutexGuard<'a, Queue>>,
}

impl Pool {
    fn run(&self) {
        let mut worker = Worker {
            pool: self,
            queue: Some(self.queue.lock().unwrap()),
        };
        let state = worker.snapshot(false);
        #[cfg(fire_native)]
        // SAFETY: worker.fire only passes ctx back to worker_apply synchronously
        // on this thread. It neither dereferences nor retains the pointer.
        unsafe {
            nanoharness_worker(std::ptr::from_mut(&mut worker).cast(), state);
        }
        #[cfg(not(fire_native))]
        {
            let mut state = state;
            loop {
                let op = decide(1, state);
                state = worker.apply(op);
                if op == 0 {
                    break;
                }
            }
        }
    }
}

impl Worker<'_> {
    fn snapshot(&self, expired: bool) -> u64 {
        let q = self.queue.as_ref().unwrap();
        q.closed as u64 | ((!q.jobs.is_empty()) as u64) << 1 | (expired as u64) << 2
    }

    fn apply(&mut self, op: u64) -> u64 {
        let mut q = self.queue.take().unwrap();
        match op {
            0 => {
                q.workers -= 1;
                if q.workers == 0 && q.closed {
                    self.pool.drained.notify_waiters();
                }
                0
            }
            1 => {
                let job = q.jobs.pop_front().unwrap();
                drop(q);
                // A panic closes the job's channel. Never unwind through Fire.
                if let Err(payload) = catch_unwind(AssertUnwindSafe(|| job.run())) {
                    // panic_any can carry a panicking destructor. Isolate that
                    // drop too; never recursively drop a second panic payload.
                    catch_unwind(AssertUnwindSafe(|| drop(payload)))
                        .unwrap_or_else(std::mem::forget);
                }
                self.queue = Some(self.pool.queue.lock().unwrap());
                self.snapshot(false)
            }
            _ => {
                q.idle += 1;
                let (mut q, timeout) = self
                    .pool
                    .ready
                    .wait_timeout(q, Duration::from_secs(10))
                    .unwrap();
                q.idle -= 1;
                self.queue = Some(q);
                self.snapshot(timeout.timed_out())
            }
        }
    }
}

#[cfg(fire_native)]
#[unsafe(no_mangle)]
unsafe extern "C" fn nanoharness_worker_apply(ctx: *mut std::ffi::c_void, op: u64) -> u64 {
    // SAFETY: exclusive stack borrow from Pool::run, valid until Fire returns.
    unsafe { &mut *ctx.cast::<Worker<'_>>() }.apply(op)
}

// Inject expiry just as the wait reacquires the queue after a concurrent enqueue.
#[tokio::test]
async fn expired_worker_drains_pending_work_before_retiring() {
    let executor = Executor::new(1);
    let mut q = executor.0.queue.lock().unwrap();
    q.workers = 1;
    let (sent, received) = std::sync::mpsc::channel();
    q.jobs.push_back(Job {
        runtime: tokio::runtime::Handle::current(),
        work: Box::new(move || {
            sent.send(42).unwrap();
            Box::new(())
        }),
        reply: None,
    });
    let mut worker = Worker {
        pool: &executor.0,
        queue: Some(q),
    };
    let dispatch = decide(1, worker.snapshot(true));
    assert_eq!(dispatch, 1, "timeout must not strand enqueued work");
    let next = worker.apply(dispatch);
    assert_eq!(received.try_recv(), Ok(42));
    assert_eq!(decide(1, next), 2, "a finished job resets expiry");
    let retire = decide(1, worker.snapshot(true));
    assert_eq!(retire, 0, "empty expired worker must retire");
    worker.apply(retire);
    assert_eq!(executor.counts_for_test(), Some((0, 0)));
}

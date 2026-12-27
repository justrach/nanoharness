//! Blocking executor contract, shared by native Fire and portable builds.
#[path = "../src/fire_executor.rs"]
mod fire_executor;
use fire_executor::Executor;

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, mpsc};
use std::task::{Context, Waker};
use std::thread;
use std::time::Duration;
use tokio::runtime::Handle;
use tokio::sync::oneshot;

const LIMIT: Duration = Duration::from_secs(5);

async fn within<F: Future>(f: F) -> F::Output {
    tokio::time::timeout(LIMIT, f)
        .await
        .expect("executor stalled")
}

// Only a blocking worker waits synchronously. Dropping the sender on test
// failure also releases it, even if the executor is still draining.
fn gate() -> (impl FnOnce(), oneshot::Receiver<()>, mpsc::Sender<()>) {
    let caller = thread::current().id();
    let (entered, started) = oneshot::channel();
    let (release, wait) = mpsc::channel();
    let job = move || {
        assert_ne!(thread::current().id(), caller);
        entered.send(()).unwrap();
        wait.recv_timeout(LIMIT * 2).unwrap();
    };
    (job, started, release)
}

#[tokio::test]
async fn worker_enters_runtime_off_async_thread() {
    let executor = Executor::new(1);
    let job = executor.spawn(|| {
        (
            thread::current().id(),
            Handle::try_current().map(|h| h.id()),
        )
    });
    fn send_static(_: &(impl Send + 'static)) {}
    send_static(&job);
    let (worker, runtime) = within(job).await.unwrap();
    assert_ne!(worker, thread::current().id());
    assert_eq!(runtime.unwrap(), Handle::current().id());
    within(executor.shutdown()).await;
}

#[tokio::test]
async fn parallelism_is_bounded() {
    let executor = Executor::new(2);
    let active = Arc::new(AtomicUsize::new(0));
    let (entered, mut starts) = tokio::sync::mpsc::unbounded_channel();
    let caller = thread::current().id();
    let mut jobs = Vec::new();
    for _ in 0..16 {
        let active = active.clone();
        let entered = entered.clone();
        jobs.push(executor.spawn(move || {
            assert_ne!(thread::current().id(), caller);
            assert!(active.fetch_add(1, Ordering::SeqCst) < 2, "limit exceeded");
            let (release, wait) = mpsc::channel();
            entered.send(release).unwrap();
            wait.recv_timeout(LIMIT * 2).unwrap();
            active.fetch_sub(1, Ordering::SeqCst);
        }));
    }
    drop(entered);
    // Hold one slot throughout. A serial executor cannot start the second job.
    let held = within(starts.recv()).await.unwrap();
    for _ in 1..jobs.len() {
        let release = within(starts.recv()).await.unwrap();
        assert_eq!(active.load(Ordering::SeqCst), 2);
        release.send(()).unwrap();
    }
    held.send(()).unwrap();
    for job in jobs {
        within(job).await.unwrap();
    }
    within(executor.shutdown()).await;
}

#[tokio::test]
async fn one_worker_runs_in_submission_order() {
    let executor = Executor::new(1);
    let (block, started, release) = gate();
    let first = executor.spawn(block);
    within(started).await.unwrap();
    let (entered, mut order) = tokio::sync::mpsc::unbounded_channel();
    let mut jobs = Vec::new();
    for i in 0..8 {
        let entered = entered.clone();
        jobs.push(executor.clone().spawn(move || {
            entered.send(i).unwrap();
            i
        }));
    }
    assert!(order.is_empty());
    release.send(()).unwrap();
    within(first).await.unwrap();
    for (i, job) in jobs.into_iter().enumerate() {
        assert_eq!(within(order.recv()).await, Some(i));
        assert_eq!(within(job).await.unwrap(), i);
    }
    within(executor.shutdown()).await;
}

#[tokio::test]
async fn submission_is_eager_and_drop_detaches() {
    let executor = Executor::new(1);
    let (block, started, release) = gate();
    let first = executor.spawn(block);
    within(started).await.unwrap(); // No poll of `first` yet.
    let (done, finished) = oneshot::channel();
    drop(executor.spawn(move || done.send(()).unwrap()));
    release.send(()).unwrap();
    within(finished).await.unwrap();
    within(first).await.unwrap();
    within(executor.shutdown()).await;
}

#[tokio::test]
async fn panic_does_not_lose_the_worker() {
    let executor = Executor::new(1);
    let (entered, started) = oneshot::channel();
    let failed = executor.spawn(move || -> () {
        entered.send(()).unwrap();
        panic!("synthetic worker failure");
    });
    let err = within(failed).await.unwrap_err();
    within(started).await.unwrap();
    assert!(!err.to_string().is_empty());
    assert_eq!(within(executor.spawn(|| 42)).await.unwrap(), 42);
    within(executor.shutdown()).await;
}

#[tokio::test]
async fn shutdown_closes_then_drains() {
    let executor = Executor::new(1);
    let other = executor.clone();
    let (block, started, release) = gate();
    let first = executor.spawn(block);
    within(started).await.unwrap();
    let (second, started, finish) = gate();
    let (done, mut finished) = oneshot::channel();
    drop(other.spawn(move || {
        second();
        done.send(()).unwrap();
    }));

    // Poll directly so that closing definitely precedes the late submission.
    let mut shutdown = std::pin::pin!(executor.shutdown());
    let mut cx = Context::from_waker(Waker::noop());
    assert!(shutdown.as_mut().poll(&mut cx).is_pending());
    let (ran, mut late) = oneshot::channel();
    assert!(within(other.spawn(move || ran.send(()))).await.is_err());
    release.send(()).unwrap();
    within(started).await.unwrap();
    assert!(shutdown.as_mut().poll(&mut cx).is_pending());
    finish.send(()).unwrap();
    within(shutdown).await;
    finished.try_recv().expect("shutdown missed detached work");
    within(first).await.unwrap();
    within(other.shutdown()).await;
    assert!(within(executor.spawn(|| 7)).await.is_err());
    assert!(matches!(
        late.try_recv(),
        Err(oneshot::error::TryRecvError::Closed)
    ));
}

// Observe transitions under the queue lock without a fixed sleep.
async fn observe(executor: &Executor, reached: impl Fn(usize, usize) -> bool) -> (usize, usize) {
    within(async {
        loop {
            if let Some((workers, idle)) = executor.counts_for_test() {
                if reached(workers, idle) {
                    return (workers, idle);
                }
            }
            tokio::task::yield_now().await;
        }
    })
    .await
}

#[tokio::test]
async fn parked_worker_wakes_and_relinquishes_idle_slot() {
    let executor = Executor::new(2);
    let warm = within(executor.spawn(|| thread::current().id()))
        .await
        .unwrap();
    let parked = observe(&executor, |_, idle| idle == 1).await;
    assert_eq!(parked, (1, 1), "parked worker still counts toward the cap");

    let (gate_a, started_a, release_a) = gate();
    let a = executor.spawn(move || {
        gate_a();
        thread::current().id()
    });
    within(started_a).await.unwrap();
    // With just one worker gated there is no competing locker.
    assert_eq!(executor.counts_for_test(), Some((1, 0)), "busy, not idle");
    let (gate_b, started_b, release_b) = gate();
    let b = executor.spawn(gate_b);
    within(started_b).await.unwrap();
    assert_eq!(executor.counts_for_test(), Some((2, 0)));
    release_b.send(()).unwrap();
    release_a.send(()).unwrap();
    assert_eq!(within(a).await.unwrap(), warm);
    within(b).await.unwrap();
    within(executor.shutdown()).await;
}

#[tokio::test]
async fn only_last_exit_completes_both_shutdowns() {
    let executor = Executor::new(2);
    let other = executor.clone();
    let (gate_a, started_a, release_a) = gate();
    let (gate_b, started_b, release_b) = gate();
    let a = executor.spawn(gate_a);
    let b = executor.spawn(gate_b);
    within(started_a).await.unwrap();
    within(started_b).await.unwrap();

    let mut first = std::pin::pin!(executor.shutdown());
    let mut second = std::pin::pin!(other.shutdown());
    let mut cx = Context::from_waker(Waker::noop());
    assert!(first.as_mut().poll(&mut cx).is_pending());
    assert!(second.as_mut().poll(&mut cx).is_pending());
    release_a.send(()).unwrap();
    within(a).await.unwrap();
    observe(&executor, |workers, _| workers == 1).await;
    assert!(
        first.as_mut().poll(&mut cx).is_pending(),
        "first exit was early"
    );
    assert!(second.as_mut().poll(&mut cx).is_pending());

    release_b.send(()).unwrap();
    within(b).await.unwrap();
    // The last worker notifies before releasing the queue mutex. Both already
    // registered futures must observe it, without relying on timer wakes.
    observe(&executor, |workers, _| workers == 0).await;
    assert!(
        first.as_mut().poll(&mut cx).is_ready(),
        "first missed drain"
    );
    assert!(
        second.as_mut().poll(&mut cx).is_ready(),
        "second missed drain"
    );
}

#[tokio::test]
async fn job_does_not_hold_queue_lock() {
    let executor = Executor::new(1);
    let other = executor.clone();
    let unlocked = executor.spawn(move || other.counts_for_test().is_some());
    assert!(
        within(unlocked).await.unwrap(),
        "queue locked by worker job"
    );
    within(executor.shutdown()).await;
}

#[tokio::test]
async fn panic_payload_drop_must_not_strand_accepted_work() {
    struct Payload;
    impl Drop for Payload {
        fn drop(&mut self) {
            panic!("synthetic panic dropping payload");
        }
    }
    let executor = Executor::new(1);
    let (block, started, release) = gate();
    let failed = executor.spawn(move || -> () {
        block();
        std::panic::panic_any(Payload);
    });
    within(started).await.unwrap();
    let queued = executor.spawn(|| 42);
    release.send(()).unwrap();
    assert_eq!(within(failed).await, Err("blocking job panicked"));
    assert_eq!(within(queued).await.unwrap(), 42);
    within(executor.shutdown()).await;
}

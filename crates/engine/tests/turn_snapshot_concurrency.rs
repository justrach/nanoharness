use std::path::Path;
use std::process::Command;
use std::sync::Barrier;

use harness_engine::snapshot_tree;

fn git(repo: &Path, args: &[&str]) -> String {
    let output = Command::new("git")
        .current_dir(repo)
        .args(args)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{args:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn concurrent_turn_snapshots_keep_each_checkout_independent() {
    let tmp = tempfile::tempdir().unwrap();
    let repos = (0..6)
        .map(|i| {
            let repo = tmp.path().join(format!("checkout-{i}"));
            std::fs::create_dir(&repo).unwrap();
            git(&repo, &["init", "-q"]);
            std::fs::write(repo.join("worker.txt"), format!("worker-{i}")).unwrap();
            repo
        })
        .collect::<Vec<_>>();

    // Release the captures together, as when multiple agents start a turn.
    // Different checkouts must never share even a temporary Git index.
    let runtime = tokio::runtime::Handle::current();
    for _ in 0..3 {
        let start = Barrier::new(repos.len());
        std::thread::scope(|scope| {
            for (i, repo) in repos.iter().enumerate() {
                let (start, runtime) = (&start, &runtime);
                scope.spawn(move || {
                    start.wait();
                    let tree = runtime.block_on(snapshot_tree(repo)).unwrap();
                    let body = git(repo, &["show", &format!("{tree}:worker.txt")]);
                    assert_eq!(body, format!("worker-{i}"));
                    assert!(git(repo, &["ls-files"]).is_empty());
                });
            }
        });
    }
}

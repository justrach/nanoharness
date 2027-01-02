#[allow(dead_code)]
#[path = "../../crates/engine/src/model_download.rs"]
mod model_download;

use model_download::{DiskProbe, DownloadState, HttpTransport, ModelDownloader, VolumeProbe};
use sha2::{Digest, Sha256};
use std::{env, fs, io, sync::Arc, time::Duration};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let model = env::args().nth(1).expect("model name");
    let all = model_download::shipped_manifests();
    assert_eq!(all.len(), 3);
    let m = all.iter().find(|m| m.model == model).unwrap();
    model_download::validate_manifest(m)?;
    let expected: u64 = m.parts.iter().flat_map(|p| &p.files).map(|f| f.size).sum();
    assert_eq!(m.parts.len(), 2);
    for p in &m.parts {
        assert!(
            p.base_url
                .as_deref()
                .unwrap()
                .starts_with("https://codegraff.com/")
        );
        for legal in ["LICENSE", "NOTICE", "USAGE_POLICY.md"] {
            if legal == "USAGE_POLICY.md" && model == "qwen4" {
                continue;
            }
            assert!(p.files.iter().any(|f| f.path == legal && f.size > 0));
        }
    }
    let scratch = tempfile::tempdir()?;
    let root = scratch.path().join("models");
    let dl = Arc::new(ModelDownloader::new(
        root.clone(),
        vec![m.clone()],
        Arc::new(HttpTransport::default()),
        Arc::new(VolumeProbe),
    ));
    for pass in 1..=2 {
        let initial = dl.status(&model).unwrap();
        assert_eq!(initial.state, DownloadState::NotDownloaded);
        assert_eq!(initial.bytes_done, 0);
        assert!(!root.try_exists()?);
        let free = VolumeProbe.free_bytes(&root)?;
        println!(
            "{model} pass {pass}: empty, {free} bytes free, {expected} bytes needed plus margin"
        );
        let hashed = dl.hashed_bytes();
        let mut retries = 0;
        loop {
            dl.start(&model)?;
            while tokio::time::timeout(Duration::from_secs(30), dl.wait_idle())
                .await
                .is_err()
            {
                let s = dl.status(&model).unwrap();
                println!(
                    "{model} pass {pass}: {:?} {}/{} {:?}",
                    s.state, s.bytes_done, expected, s.current_file
                );
            }
            let end = dl.status(&model).unwrap();
            if end.state == DownloadState::Complete {
                assert_eq!((end.bytes_done, end.bytes_total), (expected, expected));
                break;
            }
            eprintln!("{model} pass {pass}: {:?} {:?}", end.state, end.error);
            if !end.retryable || retries >= 3 {
                return Err("download did not complete".into());
            }
            retries += 1;
            tokio::time::sleep(Duration::from_secs(10)).await;
        }
        assert!(dl.hashed_bytes() - hashed >= expected);
        let mut verified = 0;
        for part in &m.parts {
            for entry in &part.files {
                let mut file = fs::File::open(root.join(&part.folder).join(&entry.path))?;
                let mut digest = Sha256::new();
                assert_eq!(io::copy(&mut file, &mut digest)?, entry.size);
                assert_eq!(format!("{:x}", digest.finalize()), entry.sha256);
                verified += 1;
            }
            println!(
                "{model} pass {pass}: verified {} {} files including license and notice",
                part.role,
                part.files.len()
            );
        }
        fs::remove_dir_all(&root)?;
        assert!(!root.try_exists()?);
        let clean = dl.status(&model).unwrap();
        assert_eq!(clean.state, DownloadState::NotDownloaded);
        assert_eq!(clean.bytes_done, 0);
        println!(
            "PASS {model} cycle={pass} verified_files={verified} bytes={expected} retries={retries} deleted=true state=NotDownloaded"
        );
    }
    Ok(())
}

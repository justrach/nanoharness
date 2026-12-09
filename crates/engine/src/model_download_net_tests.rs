//! Tests for what sits under the downloader's traits: the real HTTP
//! transport, the real free-space probe and the restart record's file.
//! Plan: `docs/test-plans/native-model-download.md` (ND-58 to ND-68).
//!
//! The transport talks to a listener on 127.0.0.1 with an ephemeral port
//! that serves a few kilobytes of seeded bytes; nothing leaves the machine.
//! Folders are temp folders. There are no sleeps: the one test about a
//! stalled connection waits on the transport's own (shortened) idle limit.

use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use sha2::{Digest, Sha256};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

use super::*;

const MODEL: &str = "synthetic-net";
const REPO: &str = "synthetic-org/tiny-net";
const REV: &str = "4444444444444444444444444444444444444444";
const FOLDER: &str = "synthetic-net-4bit";

/// Seeded bytes (xorshift64), so every run sees the same files.
fn seeded(seed: u64, len: usize) -> Vec<u8> {
    let mut x = seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1;
    (0..len)
        .map(|_| {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            (x >> 24) as u8
        })
        .collect()
}

fn sha_hex(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

/// One request as the listener read it.
#[derive(Clone, Debug)]
struct Seen {
    path: String,
    /// The offset of `Range: bytes=<n>-`, if the header was sent.
    range: Option<u64>,
    /// The whole request head, lowercased.
    head: String,
}

struct Reply {
    status: &'static str,
    headers: Vec<(&'static str, String)>,
    /// The `Content-Length` announced; the body may be shorter.
    declared: usize,
    body: Vec<u8>,
    /// Keep the connection open after the body instead of closing it.
    hold: bool,
}

impl Reply {
    fn whole(status: &'static str, body: Vec<u8>) -> Self {
        Reply {
            status,
            headers: Vec::new(),
            declared: body.len(),
            body,
            hold: false,
        }
    }
}

/// A loopback HTTP/1.1 listener answering each request with `answer`.
struct Server {
    base: String,
    seen: Arc<Mutex<Vec<Seen>>>,
    /// Connections kept open until the test ends.
    _held: Arc<Mutex<Vec<TcpStream>>>,
    task: tokio::task::JoinHandle<()>,
}

impl Drop for Server {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl Server {
    fn seen(&self) -> Vec<Seen> {
        self.seen.lock().unwrap().clone()
    }
}

async fn serve(answer: impl Fn(&Seen) -> Reply + Send + Sync + 'static) -> Server {
    let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let seen: Arc<Mutex<Vec<Seen>>> = Arc::default();
    let held: Arc<Mutex<Vec<TcpStream>>> = Arc::default();
    let answer = Arc::new(answer);
    let task = {
        let (seen, held) = (seen.clone(), held.clone());
        tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    return;
                };
                let (seen, held, answer) = (seen.clone(), held.clone(), answer.clone());
                tokio::spawn(async move {
                    let mut raw = Vec::new();
                    let mut buf = [0u8; 1024];
                    while !raw.windows(4).any(|w| w == b"\r\n\r\n") {
                        match stream.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => raw.extend_from_slice(&buf[..n]),
                        }
                    }
                    let head = String::from_utf8_lossy(&raw).to_lowercase();
                    let path = String::from_utf8_lossy(&raw)
                        .split_whitespace()
                        .nth(1)
                        .unwrap_or("")
                        .to_string();
                    let range = head
                        .lines()
                        .find_map(|line| line.strip_prefix("range: bytes="))
                        .and_then(|rest| rest.trim().trim_end_matches('-').parse().ok());
                    let request = Seen { path, range, head };
                    seen.lock().unwrap().push(request.clone());
                    let reply = answer(&request);
                    let mut out = format!(
                        "HTTP/1.1 {}\r\nContent-Length: {}\r\nConnection: close\r\n",
                        reply.status, reply.declared
                    );
                    for (name, value) in &reply.headers {
                        out.push_str(&format!("{name}: {value}\r\n"));
                    }
                    out.push_str("\r\n");
                    let _ = stream.write_all(out.as_bytes()).await;
                    let _ = stream.write_all(&reply.body).await;
                    let _ = stream.flush().await;
                    if reply.hold {
                        held.lock().unwrap().push(stream);
                    } else {
                        let _ = stream.shutdown().await;
                    }
                });
            }
        })
    };
    Server {
        base,
        seen,
        _held: held,
        task,
    }
}

/// Serves `files` by path, from the offset a `Range` asks for.
fn files(files: HashMap<String, Vec<u8>>) -> impl Fn(&Seen) -> Reply + Send + Sync + 'static {
    move |request: &Seen| match (files.get(&request.path), request.range) {
        (None, _) => Reply::whole("404 Not Found", b"synthetic error page".to_vec()),
        (Some(body), None) => Reply::whole("200 OK", body.clone()),
        (Some(body), Some(from)) => {
            Reply::whole("206 Partial Content", body[from as usize..].to_vec())
        }
    }
}

/// The real transport, straight to the listener: no proxy in between.
fn transport(idle: Duration) -> HttpTransport {
    HttpTransport::build(Duration::from_secs(10), idle, false)
}

const PATIENT: Duration = Duration::from_secs(30);

async fn read_all(body: &mut Box<dyn BodyStream>) -> Result<Vec<u8>, (Vec<u8>, String)> {
    let mut got = Vec::new();
    loop {
        match body.chunk().await {
            Ok(Some(chunk)) => got.extend_from_slice(&chunk),
            Ok(None) => return Ok(got),
            Err(detail) => return Err((got, detail)),
        }
    }
}

/// ND-58
#[tokio::test]
async fn download_http_transport_streams_a_whole_body_without_a_range() {
    let body = seeded(21, 3000);
    let server = serve({
        let body = body.clone();
        move |_: &Seen| Reply::whole("200 OK", body.clone())
    })
    .await;
    let mut response = transport(PATIENT)
        .get(&format!("{}/synthetic/file.bin", server.base), None)
        .await
        .expect("the listener answers");
    assert_eq!(response.status, 200);
    assert_eq!(response.location, None);
    assert_eq!(read_all(&mut response.body).await.unwrap(), body);

    let seen = server.seen();
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0].path, "/synthetic/file.bin");
    assert_eq!(seen[0].range, None, "{}", seen[0].head);
    // The bytes as stored, and nothing about who is asking.
    assert!(
        seen[0].head.contains("accept-encoding: identity"),
        "{}",
        seen[0].head
    );
    assert!(
        seen[0]
            .head
            .contains("user-agent: codegraff-model-download"),
        "{}",
        seen[0].head
    );
    for private in ["cookie:", "authorization:", "referer:"] {
        assert!(!seen[0].head.contains(private), "{}", seen[0].head);
    }
}

/// ND-59
#[tokio::test]
async fn download_http_transport_sends_the_range_and_reports_206() {
    let body = seeded(22, 4096);
    let server = serve(files(HashMap::from([(
        "/synthetic/file.bin".to_string(),
        body.clone(),
    )])))
    .await;
    let mut response = transport(PATIENT)
        .get(&format!("{}/synthetic/file.bin", server.base), Some(1536))
        .await
        .expect("the listener answers");
    assert_eq!(response.status, 206);
    assert_eq!(read_all(&mut response.body).await.unwrap(), body[1536..]);
    let seen = server.seen();
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0].range, Some(1536));
    assert!(
        seen[0].head.contains("range: bytes=1536-\r\n"),
        "{}",
        seen[0].head
    );
}

/// ND-60
#[tokio::test]
async fn download_http_transport_reports_a_redirect_and_does_not_follow_it() {
    let server = serve(|request: &Seen| {
        if request.path == "/synthetic/file.bin" {
            Reply {
                headers: vec![("Location", "/elsewhere/blob?token=synthetic".to_string())],
                ..Reply::whole("302 Found", Vec::new())
            }
        } else {
            Reply::whole("200 OK", b"followed".to_vec())
        }
    })
    .await;
    let mut response = transport(PATIENT)
        .get(&format!("{}/synthetic/file.bin", server.base), Some(7))
        .await
        .expect("the listener answers");
    assert_eq!(response.status, 302);
    assert_eq!(
        response.location.as_deref(),
        Some("/elsewhere/blob?token=synthetic")
    );
    assert_eq!(read_all(&mut response.body).await.unwrap(), b"");
    // The address it was sent to was never asked for.
    let paths: Vec<String> = server.seen().into_iter().map(|s| s.path).collect();
    assert_eq!(paths, ["/synthetic/file.bin"]);
}

/// ND-61
#[tokio::test]
async fn download_http_transport_passes_error_statuses_through() {
    let server = serve(files(HashMap::new())).await;
    let response = transport(PATIENT)
        .get(&format!("{}/synthetic/missing.bin", server.base), None)
        .await
        .expect("an error status is still an answer");
    assert_eq!(response.status, 404);
}

/// ND-62
#[tokio::test]
async fn download_http_transport_fails_a_body_that_is_cut_short() {
    let body = seeded(23, 4096);
    let server = serve({
        let body = body.clone();
        move |_: &Seen| Reply {
            declared: 4096,
            ..Reply::whole("200 OK", body[..1024].to_vec())
        }
    })
    .await;
    let mut response = transport(PATIENT)
        .get(&format!("{}/synthetic/file.bin", server.base), None)
        .await
        .expect("the head arrives");
    assert_eq!(response.status, 200);
    let (got, detail) = read_all(&mut response.body)
        .await
        .expect_err("a body shorter than announced is an error, not an end");
    assert!(got.len() <= 1024, "{} bytes", got.len());
    assert_eq!(got, body[..got.len()]);
    assert!(detail.contains("the connection dropped"), "{detail:?}");
}

/// ND-63
#[tokio::test]
async fn download_http_transport_fails_a_stalled_body_instead_of_hanging() {
    let body = seeded(24, 4096);
    let server = serve({
        let body = body.clone();
        move |_: &Seen| Reply {
            declared: 4096,
            hold: true,
            ..Reply::whole("200 OK", body[..1024].to_vec())
        }
    })
    .await;
    // The idle limit, shortened: the listener keeps the connection open and
    // sends nothing more.
    // (On a busy machine even the head can take that long; either way the
    // wait ends, and ends as a stall.)
    let detail = match transport(Duration::from_millis(300))
        .get(&format!("{}/synthetic/file.bin", server.base), None)
        .await
    {
        Err(detail) => detail,
        Ok(mut response) => {
            let (got, detail) = read_all(&mut response.body)
                .await
                .expect_err("a silent connection must end as an error");
            assert!(got.len() <= 1024, "{} bytes", got.len());
            detail
        }
    };
    assert!(detail.contains("stalled"), "{detail:?}");
    // As the downloader reports it: a dropped connection, worth a retry.
    let failure = DownloadFailure::Transport {
        file: "file.bin".into(),
        detail,
    };
    assert!(failure.retryable());
    assert!(failure.message().contains("file.bin"));
}

/// ND-64
#[tokio::test]
async fn download_http_transport_says_when_it_cannot_connect() {
    // A port nothing listens on: bound and held, never listening. Holding it
    // keeps another test's listener from taking the port while this runs.
    let held = tokio::net::TcpSocket::new_v4().unwrap();
    held.bind("127.0.0.1:0".parse().unwrap()).unwrap();
    let base = format!("http://{}", held.local_addr().unwrap());
    let detail = match transport(PATIENT)
        .get(&format!("{base}/synthetic/file.bin?token=synthetic"), None)
        .await
    {
        Ok(response) => panic!("answered {} with nothing listening", response.status),
        Err(detail) => detail,
    };
    assert!(detail.contains("couldn't connect"), "{detail:?}");
    // The address, which can carry a signed token, stays out of the message.
    assert!(!detail.contains("token"), "{detail:?}");
}

/// The real transport under a downloader, with remote origins swapped for
/// the listener.
struct ToListener {
    inner: HttpTransport,
    base: String,
}

#[async_trait]
impl DownloadTransport for ToListener {
    async fn get(&self, url: &str, range_from: Option<u64>) -> Result<TransportResponse, String> {
        let local = if url.starts_with("https://huggingface.co") {
            url.replacen("https://huggingface.co", &self.base, 1)
        } else {
            url.replacen("https://codegraff.com", &self.base, 1)
        };
        self.inner.get(&local, range_from).await
    }
}

struct Plenty;

impl DiskProbe for Plenty {
    fn free_bytes(&self, _path: &Path) -> Result<u64, String> {
        Ok(500_000_000_000)
    }
}

fn net_manifest(bodies: &[(&str, &[u8])]) -> ModelManifest {
    ModelManifest {
        model: MODEL.into(),
        parts: vec![ManifestPart {
            role: "weights".into(),
            repo: REPO.into(),
            revision: REV.into(),
            folder: FOLDER.into(),
            base_url: None,
            files: bodies
                .iter()
                .map(|(path, body)| ManifestFile {
                    path: path.to_string(),
                    size: body.len() as u64,
                    sha256: sha_hex(body),
                })
                .collect(),
        }],
    }
}

fn net_path(path: &str) -> String {
    format!("/{REPO}/resolve/{REV}/{path}")
}

fn downloader(root: &Path, manifest: &ModelManifest, base: &str) -> Arc<ModelDownloader> {
    Arc::new(ModelDownloader::new(
        root.to_path_buf(),
        vec![manifest.clone()],
        Arc::new(ToListener {
            inner: transport(PATIENT),
            base: base.to_string(),
        }),
        Arc::new(Plenty),
    ))
}

/// ND-65
#[tokio::test]
async fn download_over_http_resumes_a_part_file_and_leaves_verified_files() {
    let (first, second) = (seeded(31, 3000), seeded(32, 20_000));
    let manifest = net_manifest(&[("first.bin", &first), ("nested/second.bin", &second)]);
    let server = serve(files(HashMap::from([
        (net_path("first.bin"), first.clone()),
        (net_path("nested/second.bin"), second.clone()),
    ])))
    .await;
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("models");
    let folder = root.join(FOLDER);
    std::fs::create_dir_all(folder.join("nested")).unwrap();
    std::fs::write(folder.join("nested/second.bin.part"), &second[..8192]).unwrap();

    let dl = downloader(&root, &manifest, &server.base);
    dl.start(MODEL).expect("the download starts");
    dl.wait_idle().await;
    let status = dl.status(MODEL).unwrap();
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(std::fs::read(folder.join("first.bin")).unwrap(), first);
    assert_eq!(
        std::fs::read(folder.join("nested/second.bin")).unwrap(),
        second
    );
    assert!(!folder.join("first.bin.part").exists());
    assert!(!folder.join("nested/second.bin.part").exists());
    // One request per file (concurrently), the second from the bytes already on disk.
    let mut asked: Vec<(String, Option<u64>)> = server
        .seen()
        .into_iter()
        .map(|s| (s.path, s.range))
        .collect();
    asked.sort();
    let mut expected = vec![
        (net_path("first.bin"), None),
        (net_path("nested/second.bin"), Some(8192)),
    ];
    expected.sort();
    assert_eq!(asked, expected);
    // Hashed once, as the bytes went by: never read back afterwards.
    assert_eq!(dl.hashed_bytes(), 23_000);
    // Complete leaves no record behind.
    assert!(!root.join(format!("{MODEL}.download.json")).exists());
}

/// ND-66
#[tokio::test]
async fn download_record_sits_beside_the_models_and_a_broken_one_is_ignored() {
    let body = seeded(33, 4096);
    let manifest = net_manifest(&[("only.bin", &body)]);
    let server =
        serve(|_: &Seen| Reply::whole("503 Service Unavailable", b"synthetic error page".to_vec()))
            .await;
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("models");
    let record = root.join(format!("{MODEL}.download.json"));

    let dl = downloader(&root, &manifest, &server.base);
    dl.start(MODEL).expect("the download starts");
    dl.wait_idle().await;
    let failed = dl.status(MODEL).unwrap();
    assert_eq!(failed.state, DownloadState::Failed);
    let error = failed.error.clone().expect("a failed download says why");
    assert!(
        error.contains("only.bin") && error.contains("503"),
        "{error:?}"
    );

    // One whole JSON file beside the models, and no temporary left over.
    let raw = std::fs::read_to_string(&record).expect("the record is in the models folder");
    let parsed: serde_json::Value = serde_json::from_str(&raw).expect("the record is whole JSON");
    assert_eq!(parsed["outcome"], "failed");
    assert_eq!(parsed["error"], error.as_str());
    assert_eq!(parsed["retryable"], true);
    let beside: Vec<String> = std::fs::read_dir(&root)
        .unwrap()
        .flatten()
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(beside, [format!("{MODEL}.download.json")]);

    // A restarted engine reads it.
    let restarted = downloader(&root, &manifest, &server.base);
    assert_eq!(restarted.status(MODEL).unwrap(), failed);

    // A record cut off mid-write, or not JSON at all, is no record: the
    // files then say what there is to say.
    for broken in [&raw[..raw.len() / 2], "not json", ""] {
        std::fs::write(&record, broken).unwrap();
        let nothing = downloader(&root, &manifest, &server.base);
        let status = nothing.status(MODEL).unwrap();
        assert_eq!(status.state, DownloadState::NotDownloaded, "{broken:?}");
        assert_eq!(status.error, None);

        std::fs::create_dir_all(root.join(FOLDER)).unwrap();
        std::fs::write(root.join(FOLDER).join("only.bin.part"), &body[..1000]).unwrap();
        let partial = downloader(&root, &manifest, &server.base);
        let status = partial.status(MODEL).unwrap();
        assert_eq!(status.state, DownloadState::Paused, "{broken:?}");
        assert_eq!(status.bytes_done, 1000);
        assert_eq!(status.error, None);
        std::fs::remove_file(root.join(FOLDER).join("only.bin.part")).unwrap();
    }

    // A missing record is the same.
    std::fs::remove_file(&record).unwrap();
    let gone = downloader(&root, &manifest, &server.base);
    assert_eq!(
        gone.status(MODEL).unwrap().state,
        DownloadState::NotDownloaded
    );
    assert_eq!(gone.hashed_bytes(), 0);
}

/// ND-67
#[tokio::test]
async fn download_starting_again_removes_the_last_runs_record() {
    let body = seeded(34, 4096);
    let manifest = net_manifest(&[("only.bin", &body)]);
    let healthy = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let server = serve({
        let (healthy, body) = (healthy.clone(), body.clone());
        move |request: &Seen| {
            if healthy.load(Ordering::SeqCst) {
                files(HashMap::from([(net_path("only.bin"), body.clone())]))(request)
            } else {
                Reply::whole("500 Internal Server Error", Vec::new())
            }
        }
    })
    .await;
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("models");
    let record = root.join(format!("{MODEL}.download.json"));
    let dl = downloader(&root, &manifest, &server.base);
    dl.start(MODEL).unwrap();
    dl.wait_idle().await;
    assert_eq!(dl.status(MODEL).unwrap().state, DownloadState::Failed);
    assert!(record.exists());

    healthy.store(true, Ordering::SeqCst);
    dl.start(MODEL).unwrap();
    dl.wait_idle().await;
    assert_eq!(dl.status(MODEL).unwrap().state, DownloadState::Complete);
    assert!(
        !record.exists(),
        "a finished download keeps no failure on record"
    );
    assert_eq!(
        std::fs::read(root.join(FOLDER).join("only.bin")).unwrap(),
        body
    );
}

/// ND-68
#[test]
fn download_volume_probe_reads_free_space_where_the_models_will_go() {
    let tmp = tempfile::tempdir().unwrap();
    let here = VolumeProbe
        .free_bytes(tmp.path())
        .expect("a temp folder is on a volume");
    assert!(here > 0);
    // The models folder may not exist yet: the folder above it is asked.
    let not_yet = tmp.path().join("models").join("not-made-yet");
    let above = VolumeProbe
        .free_bytes(&not_yet)
        .expect("a folder not made yet is on its parent's volume");
    assert!(above > 0);
    assert!(!not_yet.exists(), "probing must not create the folder");
    // The same volume, asked twice: the same order of size.
    assert!(above / 2 <= here && here / 2 <= above, "{here} vs {above}");
    // Nothing above a relative name that doesn't exist.
    let err = VolumeProbe
        .free_bytes(Path::new("no-such-synthetic-folder"))
        .expect_err("no folder to ask");
    assert!(err.contains("no-such-synthetic-folder"), "{err:?}");
}

/// ND-69
#[test]
fn download_default_models_root_is_under_the_home_folder() {
    let data = Path::new("/synthetic/data");
    let root = default_models_root(data);
    match std::env::var_os("HOME").filter(|home| !home.is_empty()) {
        Some(home) => assert_eq!(root, Path::new(&home).join(".harness").join("models")),
        None => assert_eq!(root, data.join("models")),
    }
}

/// ND-73
#[tokio::test]
async fn download_over_http_runs_concurrent_requests_against_loopback() {
    use std::sync::atomic::{AtomicUsize, Ordering as AtomicOrdering};

    let base_url = "https://codegraff.com/qwen4/files/weights/";
    let mut file_map = HashMap::new();
    let mut manifest_files = Vec::new();
    let mut total = 0u64;
    for i in 0..DEFAULT_MAX_CONCURRENT_FILES {
        let name = format!("f{i}.bin");
        let body = seeded(40 + i as u64, 2048);
        total += body.len() as u64;
        file_map.insert(format!("/qwen4/files/weights/{name}"), body.clone());
        manifest_files.push(ManifestFile {
            path: name,
            size: body.len() as u64,
            sha256: sha_hex(&body),
        });
    }
    let manifest = ModelManifest {
        model: MODEL.into(),
        parts: vec![ManifestPart {
            role: "weights".into(),
            repo: REPO.into(),
            revision: REV.into(),
            folder: FOLDER.into(),
            base_url: Some(base_url.into()),
            files: manifest_files.clone(),
        }],
    };

    let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let active = Arc::new(AtomicUsize::new(0));
    let peak = Arc::new(AtomicUsize::new(0));
    let paths: Arc<Mutex<Vec<String>>> = Arc::default();
    let barrier = Arc::new(tokio::sync::Barrier::new(DEFAULT_MAX_CONCURRENT_FILES));
    let server_files = Arc::new(file_map);

    let accept_task = {
        let (active, peak, paths, barrier, server_files) = (
            active.clone(),
            peak.clone(),
            paths.clone(),
            barrier.clone(),
            server_files.clone(),
        );
        tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    return;
                };
                let (active, peak, paths, barrier, server_files) = (
                    active.clone(),
                    peak.clone(),
                    paths.clone(),
                    barrier.clone(),
                    server_files.clone(),
                );
                tokio::spawn(async move {
                    let mut raw = Vec::new();
                    let mut buf = [0u8; 1024];
                    while !raw.windows(4).any(|w| w == b"\r\n\r\n") {
                        match stream.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => raw.extend_from_slice(&buf[..n]),
                        }
                    }
                    let req_path = String::from_utf8_lossy(&raw)
                        .split_whitespace()
                        .nth(1)
                        .unwrap_or("")
                        .to_string();
                    paths.lock().unwrap().push(req_path.clone());
                    let now = active.fetch_add(1, AtomicOrdering::SeqCst) + 1;
                    peak.fetch_max(now, AtomicOrdering::SeqCst);
                    tokio::time::timeout(Duration::from_secs(5), barrier.wait())
                        .await
                        .expect("expected 4 loopback HTTP requests concurrently");
                    active.fetch_sub(1, AtomicOrdering::SeqCst);
                    let body = server_files.get(&req_path).cloned().unwrap_or_default();
                    let head = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        body.len()
                    );
                    let _ = stream.write_all(head.as_bytes()).await;
                    let _ = stream.write_all(&body).await;
                    let _ = stream.flush().await;
                    let _ = stream.shutdown().await;
                });
            }
        })
    };

    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("models");
    let dl = downloader(&root, &manifest, &base);
    dl.start(MODEL).unwrap();
    dl.wait_idle().await;
    accept_task.abort();

    let status = dl.status(MODEL).unwrap();
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(status.bytes_done, total);
    assert_eq!(dl.hashed_bytes(), total);
    assert_eq!(
        peak.load(AtomicOrdering::SeqCst),
        DEFAULT_MAX_CONCURRENT_FILES
    );
    let recorded = paths.lock().unwrap();
    assert_eq!(recorded.len(), DEFAULT_MAX_CONCURRENT_FILES);
    for p in recorded.iter() {
        assert!(p.starts_with("/qwen4/files/weights/"), "{p}");
    }
    for f in &manifest_files {
        let on_disk = std::fs::read(root.join(FOLDER).join(&f.path)).unwrap();
        assert_eq!(sha_hex(&on_disk), f.sha256);
    }
}

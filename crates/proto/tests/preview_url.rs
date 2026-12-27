//! Pure rules for `open_preview` URL validation, title cleaning, and wire serde.
//! Synthetic URLs and titles only.

use harness_proto::{
    PreviewOpenRequest, PreviewSnapshot, clean_preview_title, validate_preview_url,
};

#[test]
fn validate_preview_url_normalizes_loopback_http_and_https_urls() {
    let cases = [
        ("http://localhost:3000", "http://localhost:3000/"),
        ("  http://localhost:3000\t\r\n", "http://localhost:3000/"),
        (
            "http://localhost:3000?tab=1",
            "http://localhost:3000/?tab=1",
        ),
        ("http://localhost:3000#top", "http://localhost:3000/#top"),
        (
            "HTTP://LOCALHOST:3000/Research/Demo?Tab=1#Top",
            "http://localhost:3000/Research/Demo?Tab=1#Top",
        ),
        (
            "HTTPS://127.0.0.1:5173/a%20b?x=1#c",
            "https://127.0.0.1:5173/a%20b?x=1#c",
        ),
        ("http://[::1]:4321", "http://[::1]:4321/"),
        ("http://[::1]:4321/notes", "http://[::1]:4321/notes"),
        (
            "http://App.Sub-1.LOCALHOST:7331/dashboard",
            "http://app.sub-1.localhost:7331/dashboard",
        ),
        ("http://localhost", "http://localhost/"),
        ("https://localhost", "https://localhost/"),
        ("http://localhost:1/", "http://localhost:1/"),
        ("http://localhost:65535/", "http://localhost:65535/"),
    ];
    for (raw, want) in cases {
        let got = validate_preview_url(raw)
            .unwrap_or_else(|e| panic!("expected {raw:?} to be valid, got error: {e}"));
        assert_eq!(got, want, "raw={raw:?}");
    }

    // Exact 2048-byte boundary is allowed.
    let prefix = "http://localhost:3000/";
    let max_ok = format!("{prefix}{}", "a".repeat(2048 - prefix.len()));
    assert_eq!(max_ok.len(), 2048);
    assert_eq!(validate_preview_url(&max_ok).unwrap(), max_ok);
}

#[test]
fn validate_preview_url_rejects_external_non_loopback_privileged_and_malformed_urls() {
    let prefix = "http://localhost:3000/";
    let too_long = format!("{prefix}{}", "a".repeat(2049 - prefix.len()));
    assert_eq!(too_long.len(), 2049);

    let rejected = [
        "",
        "   \t\r\n  ",
        too_long.as_str(),
        "localhost:3000",
        "//localhost:3000/",
        "file:///etc/passwd",
        "javascript:alert(1)",
        "data:text/html,hi",
        "ftp://localhost:21/",
        "ws://localhost:3000/",
        "harness://open/chat/a",
        "https://example.com/",
        "http://0.0.0.0:3000/",
        "http://[::]:3000/",
        "http://[::2]:3000/",
        "http://[0:0:0:0:0:0:0:1]:3000/",
        "http://127.0.0.2:3000/",
        "http://localhost.evil.test:3000/",
        "http://127.0.0.1.evil.test:3000/",
        "http://.localhost:3000/",
        "http://a..localhost:3000/",
        "http://a_.localhost:3000/",
        "http://",
        "http:///path",
        "http://user:pass@localhost:3000/",
        "http://user@localhost:3000/",
        "http://@localhost:3000/",
        "http://local%68ost:3000/",
        "http://localhost:%33%30%30%30/",
        "http://localhost:0/",
        "http://localhost:65536/",
        "http://localhost:/",
        "http://localhost:abc/",
        "http://localhost:80:90/",
        "http://localhost:3000/bad path",
        "http://localhost:3000/bad\npath",
        "http://localhost:3000/bad\x00path",
        "http://localhost:3000/bad\x7fpath",
        "http://localhost:3000/bad\\path",
        "http://localhost:3000/%",
        "http://localhost:3000/%2",
        "http://localhost:3000/%zz",
        "http://localhost:3000/%2g",
    ];
    for raw in rejected {
        let err = validate_preview_url(raw).expect_err(&format!("expected {raw:?} to be rejected"));
        assert_ne!(err, "unimplemented", "raw={raw:?}");
    }
}

#[test]
fn clean_preview_title_trims_allows_utf8_and_rejects_oversized_or_control_chars() {
    assert_eq!(clean_preview_title(None).unwrap(), None);
    assert_eq!(clean_preview_title(Some("")).unwrap(), None);
    assert_eq!(clean_preview_title(Some("  \t\r\n  ")).unwrap(), None);
    assert_eq!(
        clean_preview_title(Some("  Demo Preview  ")).unwrap(),
        Some("Demo Preview".to_string())
    );
    let exact_120 = "é".repeat(120);
    assert_eq!(
        clean_preview_title(Some(&exact_120)).unwrap(),
        Some(exact_120)
    );
    let over_120 = "é".repeat(121);
    assert!(clean_preview_title(Some(&over_120)).is_err());
    for bad in [
        "line\nbreak",
        "tab\there",
        "nul\x00byte",
        "del\x7fchar",
        "\x1fctrl",
    ] {
        assert!(
            clean_preview_title(Some(bad)).is_err(),
            "expected title {bad:?} to be rejected"
        );
    }
}

#[test]
fn preview_snapshot_omits_open_request_when_none_and_serializes_camel_case_when_some() {
    let empty = PreviewSnapshot::default();
    let empty_json = serde_json::to_value(&empty).unwrap();
    assert!(empty_json.get("openRequest").is_none());

    let with_req = PreviewSnapshot {
        open_request: Some(PreviewOpenRequest {
            seq: 7,
            url: "http://localhost:3000/research/demo".into(),
            title: Some("Demo".into()),
        }),
        ..Default::default()
    };
    let json = serde_json::to_value(&with_req).unwrap();
    assert_eq!(json["openRequest"]["seq"], 7);
    assert_eq!(
        json["openRequest"]["url"],
        "http://localhost:3000/research/demo"
    );
    assert_eq!(json["openRequest"]["title"], "Demo");
    let roundtrip: PreviewSnapshot = serde_json::from_value(json).unwrap();
    assert_eq!(roundtrip, with_req);

    let no_title = PreviewOpenRequest {
        seq: 8,
        url: "http://127.0.0.1:5173/".into(),
        title: None,
    };
    let no_title_json = serde_json::to_value(&no_title).unwrap();
    assert!(no_title_json.get("title").is_none());
}

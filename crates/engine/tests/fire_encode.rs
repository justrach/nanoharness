//! Byte-for-byte journal fixtures, independent of the encoder and serde_json.
#![cfg(fire_native)]
#[path = "../src/fire_delta.rs"]
mod fire_delta;
#[path = "../src/fire_encode.rs"]
mod fire_encode;

#[track_caller]
fn check_at(seq: u64, text: &str, separator: bool, expected: &str, capacity: usize) {
    const GUARD: [u8; 33] = [0xa5; 33];
    let start = GUARD.len();
    let end = start + capacity;
    let mut buf = vec![0xa5; end + GUARD.len()];
    let written = fire_encode::encode_text(&mut buf[start..end], seq, text, separator);
    assert_eq!(buf[..start], GUARD, "before dst, capacity={capacity}");
    assert_eq!(buf[end..], GUARD, "after dst, capacity={capacity}");

    // Failure can leave partial output inside the caller's scratch space.
    let want = (capacity >= expected.len()).then_some(expected.len());
    assert_eq!(
        written, want,
        "seq={seq}, separator={separator}, capacity={capacity}"
    );
    if let Some(n) = written {
        // Report only the first mismatch, even for megabyte rows.
        for (i, byte) in buf[start..start + n].iter().enumerate() {
            assert_eq!(*byte, expected.as_bytes()[i], "seq={seq}, byte {i}");
        }
    }
}

#[track_caller]
fn check(seq: u64, text: &str, escaped: &str) {
    let row = format!(r#"{{"seq":{seq},"event":{{"type":"textDelta","text":"{escaped}"}}}}"#);
    for separator in [false, true] {
        let prefix = if separator { "\n" } else { "" };
        let expected = format!("{prefix}{row}\n");
        let n = expected.len();
        for capacity in [0, 1, 7, n - 1, n, n + 32] {
            check_at(seq, text, separator, &expected, capacity);
        }
    }
}

#[test]
fn empty_delta_has_exact_framing() {
    check(0, "", "");
}

#[test]
fn reasoning_delta_is_distinct() {
    let mut dst = [0u8; 128];
    let n = fire_encode::encode_reasoning(&mut dst, 9, "hi\n", true).unwrap();
    assert_eq!(
        &dst[..n],
        b"\n{\"seq\":9,\"event\":{\"type\":\"reasoningDelta\",\"text\":\"hi\\n\"}}\n"
    );
}

#[test]
fn apostrophe_and_highest_scalar_stay_literal() {
    check(4, "'\u{10ffff}", "'\u{10ffff}");
}

#[test]
fn reasoning_without_separator_preserves_full_sequence() {
    let expected =
        b"{\"seq\":4294967296,\"event\":{\"type\":\"reasoningDelta\",\"text\":\"hi\"}}\n";
    let mut dst = [0xa5; 128];
    for cap in [expected.len() - 1, expected.len(), dst.len()] {
        let n = fire_encode::encode_reasoning(&mut dst[..cap], 1 << 32, "hi", false);
        assert_eq!(n, (cap >= expected.len()).then_some(expected.len()));
        if let Some(n) = n {
            assert_eq!(&dst[..n], expected);
        }
    }
}

#[test]
fn sequence_uses_unsigned_decimal() {
    for seq in [9, 10, 99, 100, 1 << 32, 1 << 63, u64::MAX] {
        check(seq, "delta", "delta");
    }
}

#[test]
fn every_control_has_its_canonical_escape() {
    let controls: String = ('\0'..='\x1f').collect();
    let escaped = concat!(
        r#"\u0000\u0001\u0002\u0003\u0004\u0005\u0006\u0007"#,
        r#"\b\t\n\u000b\f\r\u000e\u000f"#,
        r#"\u0010\u0011\u0012\u0013\u0014\u0015\u0016\u0017"#,
        r#"\u0018\u0019\u001a\u001b\u001c\u001d\u001e\u001f"#,
    );
    check(42, &controls, escaped);
}

#[test]
fn quotes_backslashes_and_utf8_are_distinct() {
    check(1, r#""a/b"\n\"#, r#"\"a/b\"\\n\\"#);
    let literal = "<>&\x7fé e\u{301} 中🌙 العربية\u{2028}\u{2029}";
    check(2, literal, literal);
    check(3, "🌙\0é\n中\"", r#"🌙\u0000é\n中\""#);
}

#[test]
fn every_short_capacity_is_rejected() {
    let row = concat!(
        r#"{"seq":18446744073709551615,"event":{"type":"textDelta","text":"a\u0000🌙\"\\\n"}}"#,
        "\n",
    );
    for separator in [false, true] {
        let expected = if separator {
            format!("\n{row}")
        } else {
            row.to_owned()
        };
        for capacity in 0..=expected.len() {
            check_at(u64::MAX, "a\0🌙\"\\\n", separator, &expected, capacity);
        }
    }
}

#[test]
fn large_deltas_cross_byte_boundaries() {
    let plain = "a".repeat(1024 * 1024 + 1);
    check(1000, &plain, &plain);
    let text = "\0é\"🌙\\\n".repeat(65_537);
    let escaped = r#"\u0000é\"🌙\\\n"#.repeat(65_537);
    check(u64::MAX, &text, &escaped);
}

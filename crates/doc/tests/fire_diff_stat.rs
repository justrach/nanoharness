//! Preserve the public diff counts when native Fire replaces the old text differ.
use harness_doc::{ToolDiffStat, diff_stat};
use harness_proto::ToolDiff;
use similar::{ChangeTag, TextDiff};

fn check(old: Option<&str>, new: &str) {
    assert_eq!(
        cfg!(fire_native),
        option_env!("HARNESS_FIREC").is_some(),
        "exercise the requested backend"
    );
    let diff = ToolDiff {
        path: "orchard/花.txt".into(),
        old_text: old.map(str::to_owned),
        new_text: new.to_owned(),
    };
    let mut expected = ToolDiffStat {
        path: diff.path.clone(),
        additions: 0,
        deletions: 0,
    };
    if let Some(old) = old {
        for change in TextDiff::from_lines(old, new).iter_all_changes() {
            match change.tag() {
                ChangeTag::Insert => expected.additions += 1,
                ChangeTag::Delete => expected.deletions += 1,
                ChangeTag::Equal => {}
            }
        }
    } else {
        expected.additions = new.lines().count() as u64;
    }
    assert_eq!(
        diff_stat(&diff),
        expected,
        "lengths {:?} -> {}",
        old.map(str::len),
        new.len()
    );
}

#[test]
fn line_endings_and_new_files() {
    let cases = [
        "",
        "\n",
        "\r",
        "\r\n",
        "a",
        "a\n",
        "a\r",
        "a\r\nb",
        "a\rb\n",
        "\n\n",
        "a\r\r\nb\n\n",
        "a\0b\r💐",
    ];
    for new in cases {
        check(None, new);
        for old in cases {
            check(Some(old), new);
        }
    }
}

#[test]
fn repeated_and_generated_edits() {
    check(Some("a\nb\na\n"), "b\na\nb\n");
    check(Some("🍏\n花\n"), "花\n🍏\n");
    let mut seed = 0xa0b1_c2d3_u32;
    let mut next = || {
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        (seed >> 16) as usize
    };
    let tokens = [
        "a\n",
        "a\r\n",
        "a\r",
        "\n",
        "é\n",
        "e\u{301}\n",
        "葉\n",
        "🦋\r",
        "\0",
        "a",
    ];
    let mut generate = || {
        let count = next() % 48;
        (0..count)
            .map(|_| tokens[next() % tokens.len()])
            .collect::<String>()
    };
    for _ in 0..256 {
        let a = generate();
        let b = generate();
        check(Some(&a), &b);
        check(Some(&b), &a);
    }
}

#[test]
fn large_sparse_edit() {
    let old: String = (0..=65_536).map(|i| format!("line {i}\n")).collect();
    let mut new = old.replace("line 65536\n", "line 0\n");
    new.push_str("extra\n");
    check(Some(&old), &new);
    check(Some(&new), &old);
}

#[test]
fn partially_shared_lines_at_filter_boundary() {
    fn file(side: &str, len: usize, shift: usize) -> String {
        let mut text = String::from("header\r\nshared 0\n");
        // Different first and last lines leave exactly len lines after trimming.
        // Reorder shared IDs and mix in unique and repeated side-only lines.
        text.push_str(&format!("{side} start\n"));
        for i in 1..len - 1 {
            match i % 4 {
                0 => text.push_str(&format!("{side} {i}\n")),
                1 => text.push_str(&format!("{side} repeated\n")),
                2 => text.push_str(&format!("shared {}\n", (i + shift) % 7)),
                _ => text.push_str(&format!("مشترك {}\r\n", i + shift)),
            }
        }
        text.push_str(&format!("{side} end\nshared 1\nfooter"));
        text
    }

    for len in [63, 64, 65, 521] {
        let old = file("old", len, 0);
        let new = file("new", len + 7, 8);
        check(Some(&old), &new);
        check(Some(&new), &old);
    }
}

#[test]
fn disjoint_replacement_scales_like_a_sparse_edit() {
    use std::time::{Duration, Instant};

    fn measure(diff: &ToolDiff, changed: u64) -> Duration {
        let start = Instant::now();
        let result = diff_stat(std::hint::black_box(diff));
        let elapsed = start.elapsed();
        assert_eq!((result.additions, result.deletions), (changed, changed));
        elapsed
    }

    // A complete rewrite between unchanged guard lines has no matching
    // interior lines. Counting it should not visit every line pair.
    const N: usize = 8192;
    let make = |body: String| ToolDiff {
        path: "orchard/notes.txt".into(),
        old_text: Some(format!("start\n{}end\n", "a\n".repeat(N))),
        new_text: format!("start\n{body}end\n"),
    };
    let sparse = make(format!("{}b\n", "a\n".repeat(N - 1)));
    let disjoint = make("b\n".repeat(N));
    let reference = (0..3).map(|_| measure(&sparse, 1)).min().unwrap();
    let replacement = (0..2).map(|_| measure(&disjoint, N as u64)).min().unwrap();
    assert!(
        replacement < reference * 16,
        "disjoint replacement took {replacement:?}, sparse edit took {reference:?}"
    );
}

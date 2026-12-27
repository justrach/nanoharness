use std::collections::HashMap;

// Line endings are part of the key. Existing files recognize lone CR in
// addition to LF and CRLF, whereas newly created files use str::lines.
fn intern<'a>(mut text: &'a str, ids: &mut HashMap<&'a str, u32>) -> Vec<u32> {
    let mut lines = Vec::new();
    while !text.is_empty() {
        let end = text.find(['\r', '\n']).map_or(text.len(), |i| {
            i + if text[i..].starts_with("\r\n") { 2 } else { 1 }
        });
        let (line, rest) = text.split_at(end);
        let next = u32::try_from(ids.len()).expect("too many distinct lines");
        lines.push(*ids.entry(line).or_insert(next));
        text = rest;
    }
    lines
}

pub(super) fn counts(old: &str, new: &str) -> (u64, u64) {
    let mut ids = HashMap::new();
    let mut a = intern(old, &mut ids);
    let mut b = intern(new, &mut ids);
    let distinct = ids.len();
    drop(ids);

    // Clip matching ends so even large pure appends and deletions are linear.
    while !a.is_empty() && a.last() == b.last() {
        a.pop();
        b.pop();
    }
    let prefix = a.iter().zip(&b).take_while(|(x, y)| x == y).count();
    a.drain(..prefix);
    b.drain(..prefix);
    let (n, m) = (a.len(), b.len());

    // An ID unique to one side cannot belong to a common subsequence. Filter
    // those out in place before Myers visits every pair in a large rewrite.
    // Tiny edits cost less than allocating a table for the entire file.
    if n.min(m) >= 64 {
        let mut sides = vec![0u8; distinct];
        for &id in &a {
            sides[id as usize] = 1;
        }
        b.retain(|&id| {
            let side = &mut sides[id as usize];
            *side |= 2;
            *side == 3
        });
        a.retain(|&id| sides[id as usize] == 3);
    }
    let kept = if a.is_empty() || b.is_empty() {
        0
    } else {
        (a.len() + b.len() - distance(&a, &b)) / 2
    };
    ((m - kept) as u64, (n - kept) as u64)
}

#[cfg(fire_native)]
fn distance(a: &[u32], b: &[u32]) -> usize {
    #[repr(C)]
    struct Buffer {
        ptr: *const u32,
        len: usize,
    }
    #[repr(C)]
    struct Checked {
        value: u64,
        ok: u64,
    }
    unsafe extern "C" {
        fn nanoharness_diff_stat(s: &mut Buffer, a: &Buffer, b: &Buffer) -> Checked;
    }

    let input = |lines: &[u32]| Buffer {
        ptr: lines.as_ptr(),
        len: size_of_val(lines),
    };
    let mut frontier = vec![0u32; a.len() + 1];
    let mut scratch = Buffer {
        ptr: frontier.as_mut_ptr(),
        len: size_of_val(frontier.as_slice()),
    };
    // SAFETY: Fire gets byte lengths and live little-endian u32 arrays on
    // macOS arm64. Only the disjoint frontier is mutable, one slot per deletion count.
    let result = unsafe { nanoharness_diff_stat(&mut scratch, &input(a), &input(b)) };
    assert!(result.ok == 1 && result.value <= (a.len() + b.len()) as u64);
    result.value as usize
}

// Portable equivalent of the checked Myers frontier in diff_stat.fire.
#[cfg(not(fire_native))]
fn distance(a: &[u32], b: &[u32]) -> usize {
    let (n, m) = (a.len(), b.len());
    let mut frontier = vec![0; n + 1];
    for d in 0..=n + m {
        for del in (d.saturating_sub(m)..=d.min(n)).rev() {
            let ins = d - del;
            let left = if del == 0 { 0 } else { frontier[del - 1] };
            let right = if ins == 0 { 0 } else { frontier[del] };
            let limit = (n - del).min(m - ins);
            let mut count = left.max(right).min(limit);
            while count < limit && a[del + count] == b[ins + count] {
                count += 1;
            }
            if count == n - del && count == m - ins {
                return d;
            }
            frontier[del] = count;
        }
    }
    unreachable!()
}

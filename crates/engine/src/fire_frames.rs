//! Journal framing. The checked Fire library borrows bytes without copying.
use std::io::{self, BufRead};

#[cfg(fire_native)]
#[repr(C)]
struct Bytes {
    ptr: *const u8,
    len: usize,
}

#[cfg(fire_native)]
#[repr(C)]
struct FireResult {
    value: usize,
    ok: u64,
}

#[cfg(fire_native)]
#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_frames(bytes: *const Bytes, reverse: u64) -> FireResult;
}

#[cfg(fire_native)]
fn find(bytes: &[u8], reverse: bool) -> Option<usize> {
    let input = Bytes {
        ptr: bytes.as_ptr(),
        len: bytes.len(),
    };
    // SAFETY: the descriptor and its immutable slice live through the call.
    // Fire's checked Bytes ABI returns {value, ok} and never retains the slice.
    let result = unsafe { nanoharness_frames(&input, u64::from(reverse)) };
    assert_eq!(result.ok, 1, "Fire rejected the byte slice");
    let i = result.value;
    if i == bytes.len() {
        return None;
    }
    assert_eq!(bytes[i], b'\n', "invalid Fire frame boundary");
    Some(i)
}

#[cfg(not(fire_native))]
fn find(bytes: &[u8], reverse: bool) -> Option<usize> {
    if reverse {
        bytes.iter().rposition(|&b| b == b'\n')
    } else {
        bytes.iter().position(|&b| b == b'\n')
    }
}

pub(crate) fn first(bytes: &[u8]) -> Option<usize> {
    find(bytes, false)
}

pub(crate) fn last(bytes: &[u8]) -> Option<usize> {
    find(bytes, true)
}

/// Like slice::rsplit, including empty segments, without indexing the window.
pub(crate) fn reverse_rows(bytes: &[u8]) -> impl Iterator<Item = &[u8]> {
    let mut rest = Some(bytes);
    std::iter::from_fn(move || {
        let rows = rest.take()?;
        if let Some(i) = last(rows) {
            rest = Some(&rows[..i]);
            Some(&rows[i + 1..])
        } else {
            Some(rows)
        }
    })
}

/// Borrow whole rows directly from the reader. Only rows crossing a buffer
/// boundary need a copy. A final unterminated row can still be valid JSON.
pub(crate) fn read_rows(
    mut reader: impl BufRead,
    mut visit: impl FnMut(&[u8]) -> io::Result<()>,
) -> io::Result<()> {
    let mut spill = Vec::new();
    loop {
        let mut bytes = match reader.fill_buf() {
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            result => result?,
        };
        let len = bytes.len();
        if len == 0 {
            if !spill.is_empty() {
                visit(&spill)?;
            }
            return Ok(());
        }
        while let Some(i) = first(bytes) {
            let row = &bytes[..i];
            if spill.is_empty() {
                visit(row)?;
            } else {
                spill.extend_from_slice(row);
                visit(&spill)?;
                spill.clear();
            }
            bytes = &bytes[i + 1..];
        }
        spill.extend_from_slice(bytes);
        reader.consume(len);
    }
}

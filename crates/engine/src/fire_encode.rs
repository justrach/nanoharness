//! Checked Fire writer for the high-frequency, single-string journal events.
use crate::fire_delta::{Bytes, FireResult, MutBytes, REASONING, TEXT};

#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_encode(
        dst: *mut MutBytes,
        header: *const Bytes,
        text: *const Bytes,
        seq: u64,
        separator: u64,
    ) -> FireResult;
}

fn encode(dst: &mut [u8], header: &[u8], seq: u64, text: &str, separator: bool) -> Option<usize> {
    let mut output = MutBytes {
        ptr: dst.as_mut_ptr(),
        len: dst.len(),
    };
    let header = Bytes::from(header);
    let input = Bytes::from(text.as_bytes());
    // SAFETY: the checked library borrows all three descriptors for this call
    // only. The mutable destination is exclusive and disjoint from both inputs.
    let written =
        unsafe { nanoharness_encode(&mut output, &header, &input, seq, u64::from(separator)) };
    (written.ok == 1 && (1..=dst.len()).contains(&written.value)).then_some(written.value)
}

// Fire inserts the sequence after the seven bytes `{"seq":`.
pub(crate) fn encode_text(dst: &mut [u8], seq: u64, text: &str, separator: bool) -> Option<usize> {
    encode(dst, TEXT, seq, text, separator)
}

pub(crate) fn encode_reasoning(
    dst: &mut [u8],
    seq: u64,
    text: &str,
    separator: bool,
) -> Option<usize> {
    encode(dst, REASONING, seq, text, separator)
}

//! Checked Fire fast path for the journal writer's two canonical delta rows.
use crate::fire_delta::{Bytes, FireResult, MutBytes, REASONING, TEXT};
use harness_proto::AgentEvent;

#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_decode(
        dst: *mut MutBytes,
        input: *const Bytes,
        text: *const Bytes,
        reasoning: *const Bytes,
        mode: u64,
    ) -> FireResult;
}

fn parse(dst: &mut [u8], input: &[u8], mode: u64) -> Option<usize> {
    let mut dst = MutBytes {
        ptr: dst.as_mut_ptr(),
        len: dst.len(),
    };
    let input = Bytes::from(input);
    let text = Bytes::from(TEXT);
    let reasoning = Bytes::from(REASONING);
    // SAFETY: all four descriptors live through this call. Fire only borrows
    // the bytes; the writable span is initialized and disjoint from the inputs.
    let result = unsafe { nanoharness_decode(&mut dst, &input, &text, &reasoning, mode) };
    (result.ok == 1 && result.value != 0).then_some(result.value)
}

pub(crate) fn decode(line: &str) -> Option<(u64, AgentEvent)> {
    // Do not allocate a string for unrelated (potentially large) tool events.
    let mut seq = [0; 8];
    let bytes = line.as_bytes();
    let tag = parse(&mut seq, bytes, 0)?;
    let body = bytes.get(tag / 2..bytes.len().checked_sub(3)?)?;
    let mut out = vec![0; body.len()];
    let len = parse(&mut out, body, 1)? - 1;
    if len > out.len() {
        return None;
    }
    out.truncate(len);
    let text = String::from_utf8(out).ok()?;
    let event = if tag & 1 == 0 {
        AgentEvent::TextDelta { text }
    } else {
        AgentEvent::ReasoningDelta { text }
    };
    Some((u64::from_le_bytes(seq), event))
}

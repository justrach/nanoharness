//! Checked Fire writer for one local worker JSONL request.
use crate::fire_delta::{Bytes, FireResult, MutBytes};
use crate::flint_protocol::WorkerRequest;

// request.fire splits at 6, 17, 32, 41, 58, 62 and 67.
const LITERALS: &[u8; 69] =
    b"{\"id\":,\"tokens\":[],\"max_tokens\":,\"reset\":,\"return_logits\":truefalse}\n";

// Zero-padded decimal triplets followed by a comma, then the number
// of leading zeros to omit when that triplet starts a token.
static TRIPLETS: [u8; 5000] = {
    let mut words = [0; 5000];
    let mut i = 0;
    while i < 1000 {
        words[4 * i] = b'0' + (i / 100) as u8;
        words[4 * i + 1] = b'0' + (i / 10 % 10) as u8;
        words[4 * i + 2] = b'0' + (i % 10) as u8;
        words[4 * i + 3] = b',';
        words[4000 + i] = (i < 100) as u8 + (i < 10) as u8;
        i += 1;
    }
    words
};

#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_request(
        dst: *mut MutBytes,
        tokens: *const Bytes,
        literals: *const Bytes,
        triplets: *const Bytes,
        id: u64,
        maximum: u64,
        flags: u64,
    ) -> FireResult;
}

pub(crate) fn line(req: &WorkerRequest) -> Option<Vec<u8>> {
    // 60 literal bytes, up to 20 + 10 digits and two five-byte booleans.
    // Each token adds at most ten digits and a separator.
    let size = req.tokens.len().checked_mul(11)?.checked_add(100)?;
    let mut dst = vec![0; size];
    let written = encode(&mut dst, req)?;
    dst.truncate(written);
    Some(dst)
}

pub(crate) fn encode(dst: &mut [u8], req: &WorkerRequest) -> Option<usize> {
    let WorkerRequest {
        id,
        tokens,
        max_tokens,
        reset,
        return_logits,
    } = req;
    let flags = u64::from(*reset) | (u64::from(*return_logits) << 1);
    let mut out = MutBytes {
        ptr: dst.as_mut_ptr(),
        len: dst.len(),
    };
    // SAFETY: initialized u32s have no padding. Fire's native target is
    // little-endian; byteGet32 reads this immutable borrow without a copy.
    let bytes = unsafe {
        std::slice::from_raw_parts(
            tokens.as_ptr().cast(),
            std::mem::size_of_val(tokens.as_slice()),
        )
    };
    // SAFETY: descriptors and their disjoint buffers live through the call.
    // The checked library borrows only, and zero means discard the scratch.
    let result = unsafe {
        nanoharness_request(
            &mut out,
            &Bytes::from(bytes),
            &Bytes::from(LITERALS.as_slice()),
            &Bytes::from(TRIPLETS.as_slice()),
            *id,
            u64::from(*max_tokens),
            flags,
        )
    };
    (result.ok == 1 && (1..=dst.len()).contains(&result.value)).then_some(result.value)
}

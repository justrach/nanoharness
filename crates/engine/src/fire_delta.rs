//! Shared wire templates and checked Bytes ABI for the two delta codecs.
// The sequence number is inserted after the first seven bytes.
pub(crate) const TEXT: &[u8] = br#"{"seq":,"event":{"type":"textDelta","text":""#;
pub(crate) const REASONING: &[u8] = br#"{"seq":,"event":{"type":"reasoningDelta","text":""#;

#[repr(C)]
pub(crate) struct Bytes {
    ptr: *const u8,
    len: usize,
}

impl From<&[u8]> for Bytes {
    fn from(slice: &[u8]) -> Self {
        Self {
            ptr: slice.as_ptr(),
            len: slice.len(),
        }
    }
}

#[repr(C)]
pub(crate) struct MutBytes {
    pub ptr: *mut u8,
    pub len: usize,
}

#[repr(C)]
pub(crate) struct FireResult {
    pub value: usize,
    pub ok: u64,
}

//! Native Qwen4 ByteLevel tokenizer. The host validates the exact pipeline,
//! owns the vocabulary and translates Unicode scalars; Fire splits and merges.
use crate::fire_delta::{Bytes, FireResult, MutBytes};
use crate::flint_protocol::FlintTokenizer;
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::HashMap;

#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_token_split(classes: *const Bytes) -> FireResult;
    fn nanoharness_token_bpe(
        scratch: *mut MutBytes,
        input: *const Bytes,
        alphabet: *const Bytes,
        pairs: *const Bytes,
    ) -> FireResult;
}

#[derive(Deserialize)]
struct Pipeline {
    model: Model,
    added_tokens: Vec<Marker>,
    #[serde(flatten)]
    settings: Value,
}

#[derive(Deserialize)]
struct Model {
    vocab: HashMap<String, u32>,
    merges: Vec<String>,
    #[serde(flatten)]
    settings: Value,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Marker {
    id: u32,
    content: String,
    single_word: bool,
    lstrip: bool,
    rstrip: bool,
    normalized: bool,
    // encode(false) and decode(false) both retain special and regular markers.
    #[serde(rename = "special")]
    _special: bool,
}

fn supported(file: &Pipeline) -> bool {
    let split = r"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?[\p{L}\p{M}]+|\p{N}| ?[^\s\p{L}\p{M}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+";
    let byte_level = json!({
        "type": "ByteLevel", "add_prefix_space": false, "trim_offsets": false, "use_regex": false
    });
    file.settings
        == json!({
            "version": "1.0", "truncation": null, "padding": null, "normalizer": null,
            "decoder": byte_level, "post_processor": byte_level,
            "pre_tokenizer": {"type": "Sequence", "pretokenizers": [
                {"type": "Split", "pattern": {"Regex": split}, "behavior": "Isolated", "invert": false},
                byte_level
            ]}
        })
        && file.model.settings
            == json!({
                "type": "BPE", "dropout": null, "unk_token": null, "continuing_subword_prefix": "",
                "end_of_word_suffix": "", "fuse_unk": false, "byte_fallback": false, "ignore_merges": true
            })
}

// Inverse ByteLevel alphabet: printable bytes stay in place; the remaining
// bytes are mapped in order to consecutive scalars starting at U+0100.
fn raw_byte(c: char) -> Result<u8, String> {
    match c as u32 {
        33..=126 | 161..=172 | 174..=255 => Ok(c as u8),
        256..=288 => Ok((c as u32 - 256) as u8),
        289..=322 => Ok((c as u32 - 289 + 127) as u8),
        323 => Ok(173),
        _ => Err("invalid ByteLevel symbol".into()),
    }
}

fn class(c: char) -> u8 {
    const RANGES: &[(u32, u32, u8)] = include!(concat!(env!("OUT_DIR"), "/token_classes.rs"));
    match c {
        'a'..='z' | 'A'..='Z' => c.to_ascii_lowercase() as u8,
        'ſ' => b's', // Unicode simple case folding in the contraction pattern.
        '0'..='9' => 2,
        '\t' | '\u{b}' | '\u{c}' => 3,
        '\r' | '\n' => 4,
        ' ' => 5,
        '\'' => 7,
        c if c.is_ascii() => 6,
        _ => {
            let cp = c as u32;
            let i = RANGES.partition_point(|&(_, end, _)| end < cp);
            match RANGES.get(i) {
                Some(&(start, _, class)) if start <= cp => class,
                _ => 6,
            }
        }
    }
}

// A single byte arena serves both directions. Keep just one sorted u32 per
// vocabulary entry for ignore_merges lookups, not a second copy of each word.
#[derive(Default)]
struct Pieces {
    data: Vec<u8>,
    offsets: Vec<u32>,
}

impl Pieces {
    fn finish_piece(&mut self) -> Result<(), String> {
        self.offsets.push(
            self.data
                .len()
                .try_into()
                .map_err(|_| "vocabulary too large")?,
        );
        Ok(())
    }

    fn get(&self, id: u32) -> &[u8] {
        let i = id as usize;
        &self.data[self.offsets[i] as usize..self.offsets[i + 1] as usize]
    }
}

pub(crate) struct FireTokenizer {
    pieces: Pieces,
    sorted: Vec<u32>,
    markers: Vec<Marker>,
    alphabet: Vec<u8>,
    pairs: Vec<u8>,
}

impl FireTokenizer {
    pub(crate) fn from_bytes(bytes: &[u8]) -> Result<Self, String> {
        let file: Pipeline = serde_json::from_slice(bytes).map_err(|e| e.to_string())?;
        if !supported(&file) {
            return Err("unsupported Qwen4 tokenizer pipeline".into());
        }
        let Model { vocab, merges, .. } = file.model;
        let mut markers = file.added_tokens;
        if vocab.len() + markers.len() >= u32::MAX as usize || merges.len() >= u32::MAX as usize {
            return Err("tokenizer too large".into());
        }
        let mut words = vec![""; vocab.len()];
        for (word, &id) in &vocab {
            let slot = words.get_mut(id as usize).ok_or("sparse vocabulary")?;
            if !slot.is_empty() || word.is_empty() {
                return Err("duplicate token ID or empty token".into());
            }
            *slot = word;
        }
        let mut pieces = Pieces::default();
        pieces.finish_piece()?;
        let mut alphabet = [u32::MAX; 256];
        for (id, word) in words.into_iter().enumerate() {
            for c in word.chars() {
                pieces.data.push(raw_byte(c)?);
            }
            pieces.finish_piece()?;
            if let &[b] = pieces.get(id as u32) {
                alphabet[b as usize] = id as u32;
            }
        }
        if alphabet.contains(&u32::MAX) {
            return Err("incomplete ByteLevel alphabet".into());
        }
        for (i, marker) in markers.iter().enumerate() {
            if marker.id as usize != vocab.len() + i
                || marker.normalized
                || marker.lstrip
                || marker.rstrip
                || marker.single_word
                || !marker.content.starts_with('<')
                || !marker.content.bytes().all(|b| b.is_ascii_graphic())
                || vocab.contains_key(&marker.content)
                || markers[..i]
                    .iter()
                    .any(|other| other.content == marker.content)
            {
                return Err("unsupported added token".into());
            }
            pieces.data.extend_from_slice(marker.content.as_bytes());
            pieces.finish_piece()?;
        }
        markers.sort_unstable_by_key(|m| std::cmp::Reverse(m.content.len()));
        let mut sorted: Vec<u32> = (0..vocab.len() as u32).collect();
        sorted.sort_unstable_by(|&a, &b| pieces.get(a).cmp(pieces.get(b)));

        let id = |s: &str| {
            vocab
                .get(s)
                .copied()
                .ok_or("merge references missing token")
        };
        let mut records = Vec::with_capacity(merges.len());
        for (rank, pair) in merges.into_iter().enumerate() {
            let (a, b) = pair.split_once(' ').ok_or("invalid BPE merge")?;
            let key = (u64::from(id(a)?) << 32) | u64::from(id(b)?);
            let payload = ((rank as u64) << 32) | u64::from(id(&format!("{a}{b}"))?);
            records.push((key, payload));
        }
        records.sort_unstable_by_key(|r| r.0);
        if records.windows(2).any(|w| w[0].0 == w[1].0) {
            return Err("duplicate BPE merge".into());
        }
        let mut pairs = Vec::with_capacity(records.len() * 16);
        for (key, payload) in records {
            pairs.extend_from_slice(&key.to_le_bytes());
            pairs.extend_from_slice(&payload.to_le_bytes());
        }
        Ok(Self {
            pieces,
            sorted,
            markers,
            pairs,
            alphabet: alphabet.into_iter().flat_map(u32::to_le_bytes).collect(),
        })
    }

    fn encode_segment(
        &self,
        text: &str,
        ids: &mut Vec<u32>,
        scratch: &mut Vec<u8>,
    ) -> Result<(), String> {
        let classes: Vec<_> = text.chars().map(class).collect();
        let mut remaining = classes.as_slice();
        let mut chars = text.chars();
        while !remaining.is_empty() {
            // SAFETY: the borrowed class slice and descriptor outlive the call.
            let split = unsafe { nanoharness_token_split(&Bytes::from(remaining)) };
            if split.ok != 1 || split.value == 0 || split.value > remaining.len() {
                return Err("invalid Fire token boundary".into());
            }
            remaining = &remaining[split.value..];
            let before = chars.as_str();
            chars.nth(split.value - 1).ok_or("invalid scalar count")?;
            let piece = &before.as_bytes()[..before.len() - chars.as_str().len()];
            if let [byte] = piece {
                let pos = *byte as usize * 4;
                ids.push(u32::from_le_bytes(
                    self.alphabet[pos..pos + 4].try_into().unwrap(),
                ));
            } else if let Ok(i) = self
                .sorted
                .binary_search_by(|&id| self.pieces.get(id).cmp(piece))
            {
                ids.push(self.sorted[i]);
            } else {
                self.merge(piece, ids, scratch)?;
            }
        }
        Ok(())
    }

    fn merge(&self, piece: &[u8], ids: &mut Vec<u32>, scratch: &mut Vec<u8>) -> Result<(), String> {
        let size = piece.len().checked_mul(32).ok_or("token piece too large")?;
        if size > scratch.len() {
            scratch
                .try_reserve(size - scratch.len())
                .map_err(|e| e.to_string())?;
            scratch.resize(size, 0);
        }
        let mut dst = MutBytes {
            ptr: scratch.as_mut_ptr(),
            len: size,
        };
        // SAFETY: all descriptors are live for the call. Only the initialized
        // scratch prefix is writable and it aliases none of the three inputs.
        let result = unsafe {
            nanoharness_token_bpe(
                &mut dst,
                &Bytes::from(piece),
                &Bytes::from(self.alphabet.as_slice()),
                &Bytes::from(self.pairs.as_slice()),
            )
        };
        if result.ok != 1 || result.value == 0 || result.value > piece.len() {
            return Err("Fire token merge failed".into());
        }
        let start = ids.len();
        for node in scratch[..size / 2].chunks_exact(16) {
            let id = u32::from_le_bytes(node[..4].try_into().unwrap());
            if id != u32::MAX {
                if id as usize >= self.sorted.len() {
                    return Err("invalid merged token ID".into());
                }
                ids.push(id);
            }
        }
        if ids.len() - start != result.value {
            return Err("invalid merged token count".into());
        }
        Ok(())
    }
}

impl FlintTokenizer for FireTokenizer {
    fn encode(&self, text: &str) -> Result<Vec<u32>, String> {
        let mut ids = Vec::new();
        let mut scratch = Vec::new();
        let mut start = 0;
        for (pos, _) in text.match_indices('<') {
            if pos < start {
                continue;
            }
            if let Some(m) = self
                .markers
                .iter()
                .find(|m| text[pos..].starts_with(&m.content))
            {
                self.encode_segment(&text[start..pos], &mut ids, &mut scratch)?;
                ids.push(m.id);
                start = pos + m.content.len();
            }
        }
        self.encode_segment(&text[start..], &mut ids, &mut scratch)?;
        Ok(ids)
    }

    fn decode(&self, ids: &[u32]) -> Result<String, String> {
        // Like decode(false), skip unused vocabulary slots. UTF-8 sequences
        // may cross token boundaries, so repair them only after concatenation.
        let mut bytes = Vec::new();
        for &id in ids {
            if (id as usize) < self.sorted.len() + self.markers.len() {
                bytes.extend_from_slice(self.pieces.get(id));
            }
        }
        Ok(String::from_utf8_lossy(&bytes).into_owned())
    }
}

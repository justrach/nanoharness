//! Qwen4 parity with the Rust tokenizer, including the IDs sent to Flint.
#![cfg(fire_native)]

#[allow(dead_code)]
#[path = "../src/fire_delta.rs"]
mod fire_delta;
#[path = "../src/fire_tokenizer.rs"]
mod fire_tokenizer;

use fire_tokenizer::FireTokenizer;
use harness_engine::flint_protocol::{self, FlintTokenizer};
use serde_json::{Map, Value, json};
use tokenizers::Tokenizer;

fn fixture() -> Value {
    // ByteLevel's 256 symbols, in Qwen vocabulary order.
    let alphabet = ('!'..='~')
        .chain('¡'..='¬')
        .chain('®'..='ÿ')
        .chain('Ā'..='Ń');
    let mut vocab = Map::new();
    for (id, ch) in alphabet.enumerate() {
        vocab.insert(ch.to_string(), json!(id));
    }
    // bc beats ab; some pairs must never merge across a Split boundary.
    let merges = [
        "b c", "a b", "bc d", "x bc", "a a", "aa a", "Ġ Ġ", "Ġ a", "Ġa b", "1 2", "a 1", "a !",
        "! Ċ", "' s", "a '", "Ã ©",
    ];
    for pair in merges {
        vocab.insert(pair.replace(' ', ""), json!(vocab.len()));
    }
    // Only ignore_merges can emit this token, and only for a whole piece.
    vocab.insert("fire".into(), json!(vocab.len()));
    let markers = [
        "<|im_start|>",
        "<|im_end|>",
        "<think>",
        "</think>",
        "<|fim_prefix|>",
    ];
    let added: Vec<_> = markers
        .iter()
        .enumerate()
        .map(|(i, content)| {
            json!({
                "id": vocab.len() + i, "content": content, "special": *content != "<|fim_prefix|>",
                "normalized": false, "single_word": false, "lstrip": false, "rstrip": false
            })
        })
        .collect();
    let split = r"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?[\p{L}\p{M}]+|\p{N}| ?[^\s\p{L}\p{M}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+";
    let byte_level = json!({
        "type": "ByteLevel", "add_prefix_space": false, "trim_offsets": false, "use_regex": false
    });
    json!({
        "version": "1.0", "truncation": null, "padding": null, "normalizer": null,
        "added_tokens": added, "decoder": byte_level, "post_processor": byte_level,
        "pre_tokenizer": {"type": "Sequence", "pretokenizers": [
            {"type": "Split", "pattern": {"Regex": split}, "behavior": "Isolated", "invert": false},
            byte_level
        ]},
        "model": {
            "type": "BPE", "dropout": null, "unk_token": null, "continuing_subword_prefix": "",
            "end_of_word_suffix": "", "fuse_unk": false, "byte_fallback": false,
            "ignore_merges": true, "vocab": vocab, "merges": merges
        }
    })
}

fn parity(bytes: &[u8], texts: &[&str]) {
    let reference = Tokenizer::from_bytes(bytes).unwrap();
    let fire = FireTokenizer::from_bytes(bytes).unwrap();
    for &text in texts {
        let encoded = reference.encode(text, false).unwrap();
        let ids = encoded.get_ids();
        let actual = fire.encode(text).unwrap();
        // Bound diagnostics even for the long-context case.
        let label: String = text.chars().take(64).collect();
        assert_eq!(actual.len(), ids.len(), "{label:?}");
        for (i, (a, b)) in actual.iter().zip(ids).enumerate() {
            assert_eq!(a, b, "token {i} of {label:?}");
        }
        assert_eq!(
            fire.decode(ids).unwrap(),
            reference.decode(ids, false).unwrap(),
            "{label:?}"
        );
    }
}

#[test]
fn ranked_merges_and_whole_piece_lookup() {
    parity(
        &serde_json::to_vec(&fixture()).unwrap(),
        &[
            "",
            "abc",
            "abcd",
            "xbc",
            // Unlike xbc, these must refresh the previous edge after b+c.
            "xbca",
            "xbcd",
            "xaaa",
            "aaaaa",
            &"a".repeat(4097),
            "abcabc",
            "fire",
            "fireproof",
            " fire",
        ],
    );
}

#[test]
fn split_boundaries_and_added_tokens() {
    parity(
        &serde_json::to_vec(&fixture()).unwrap(),
        &[
            " a",
            "  a",
            "   ab  ",
            "\t  a\r\n \n\n",
            "a!\n",
            "a12",
            "a's a'S we're I'LL",
            "a'ſfire",
            "a'Refire",
            "\u{2003} fire",
            "!\r\n!fire",
            "Ⅲfire",
            "<|im_start|>user\na<|im_end|>\n",
            "a<think></think><|fim_prefix|>fire",
            " <|im_end|><|im_start|>  a",
            "<|im_start|<think><think>",
        ],
    );
}

#[test]
fn byte_level_unicode_and_partial_decode() {
    let bytes = serde_json::to_vec(&fixture()).unwrap();
    parity(
        &bytes,
        &[
            "\0\x01\x7f",
            "é e\u{301} 中文 العربية",
            "🌙👩‍💻<think>🌙</think>\u{10ffff}",
        ],
    );
    let reference = Tokenizer::from_bytes(&bytes).unwrap();
    let fire = FireTokenizer::from_bytes(&bytes).unwrap();
    let moon = reference.encode("🌙", false).unwrap();
    let alphabet: Vec<_> = (0..256).collect();
    for ids in [&moon.get_ids()[..2], &moon.get_ids()[2..], &alphabet[..]] {
        assert_eq!(
            fire.decode(ids).unwrap(),
            reference.decode(ids, false).unwrap()
        );
    }
}

#[test]
fn rejects_malformed_or_unsupported_tokenizers() {
    assert!(FireTokenizer::from_bytes(b"{").is_err());
    for (path, value) in [
        ("/model/type", json!("WordPiece")),
        ("/model/dropout", json!(0.25)),
        ("/model/merges/0", json!("b missing")),
        ("/model/merges/0", json!("a b")),
        ("/model/vocab/a", json!(0)),
        ("/model/vocab/b", json!(4294967295u32)),
        ("/added_tokens/0/id", json!(0)),
        ("/normalizer", json!({"type": "Lowercase"})),
        ("/pre_tokenizer/pretokenizers/0/pattern/Regex", json!(".")),
        (
            "/pre_tokenizer/pretokenizers/1/add_prefix_space",
            json!(true),
        ),
        ("/decoder/type", json!("Fuse")),
        ("/added_tokens/0/lstrip", json!(true)),
    ] {
        let mut data = fixture();
        *data.pointer_mut(path).unwrap() = value;
        assert!(
            FireTokenizer::from_bytes(&serde_json::to_vec(&data).unwrap()).is_err(),
            "accepted {path}"
        );
    }
}

#[test]
#[ignore = "set QWEN4_TOKENIZER to the pinned tokenizer.json"]
fn pinned_qwen4_parity() {
    let bytes = std::fs::read(std::env::var_os("QWEN4_TOKENIZER").unwrap()).unwrap();
    let mut mixed = String::new();
    let alphabet = [
        'a', 'ſ', '\'', 'É', '३', '漢', 'ּ', '🔥', '\r', '\n', ' ', '\u{2003}', '!',
    ];
    for a in alphabet {
        for b in alphabet {
            for c in alphabet {
                mixed.extend([a, b, c, ' ']);
            }
        }
    }
    parity(
        &bytes,
        &[
            "<|im_start|>assistant\n<think></think><tool_call>{\"name\":\"f\"}</tool_call><|im_end|>\n",
            "<|fim_prefix|>fn main() { println!(\"hi\"); }<|fim_suffix|><|fim_middle|>",
            "L’été café cafe\u{301} Ελληνικά Русский עברית العربية हिन्दी ไทย 中文 日本語 한글",
            "👩🏽‍💻⚡️…！？ —a's WON'T I'd WE'RE they've I'm you'll १२३٤٥٦Ⅲ１２３",
            "\0 \t   a\r\n b\n\n  !?!\n\t\u{a0}\u{2003}\u{2028} end   ",
            &mixed,
            &"7".repeat(131_072),
            &"a".repeat(131_072),
        ],
    );
}

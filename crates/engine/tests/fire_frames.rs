//! Differential checks for the journal's byte scanner, independent of file I/O.
#[path = "../src/fire_frames.rs"]
mod fire_frames;

const WINDOW: usize = 64 * 1024;

#[track_caller]
fn check(bytes: &[u8]) {
    let first = bytes.iter().position(|&b| b == b'\n');
    let last = bytes.iter().rposition(|&b| b == b'\n');
    assert_eq!(
        (fire_frames::first(bytes), fire_frames::last(bytes)),
        (first, last),
        "len={}, alignment={}, prefix={:02x?}",
        bytes.len(),
        bytes.as_ptr() as usize % 8,
        &bytes[..bytes.len().min(32)]
    );
}

#[test]
fn only_lf_delimits_rows() {
    for bytes in [
        b"".as_slice(),
        b"no newline\r",
        b"\n",
        b"\nhead",
        b"tail\n",
        b"a\r\nb",
        b"\n\n\n",
        b"\nfirst\n\nlast\n",
    ] {
        check(bytes);
    }
}

#[test]
fn short_slices_respect_both_bounds() {
    for start in 1..=8 {
        for len in 0..=32 {
            let mut guarded = [b'\n'; 48];
            let bytes = &mut guarded[start..start + len];
            // 0x0b differs from LF by one bit; a borrow in a word scan can mark it too.
            bytes.fill(0x0b);
            check(bytes);
            for i in 0..len {
                bytes[i] = b'\n';
                check(bytes);
                bytes[i] = 0x0b;
            }
        }
    }
}

#[test]
fn binary_data_matches_byte_iteration() {
    for byte in 0..=u8::MAX {
        let mut bytes = [byte; 25];
        check(&bytes);
        bytes[7] = b'\n';
        bytes[16] = b'\n';
        check(&bytes);
    }

    let mut seed = 0x1234_5678_u32;
    let mut bytes = [0; 4096];
    for _ in 0..32 {
        for byte in &mut bytes {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            *byte = (seed >> 24) as u8;
        }
        for chunk in bytes.chunks(257) {
            check(chunk);
        }
    }
}

#[test]
fn large_offsets_survive_window_boundaries() {
    for start in 0..8 {
        let mut data = vec![0x8a; 2 * WINDOW + 16];
        let bytes = &mut data[start..];
        check(bytes);
        // Probe a fixed number of positions, not every prefix of a large buffer.
        let end = bytes.len() - 1;
        for i in [WINDOW, WINDOW - 1, WINDOW + 1, 2 * WINDOW, end, 0] {
            bytes[i] = b'\n';
            check(bytes);
            check(&bytes[..=i]);
            bytes[i] = 0x8a;
        }
        bytes[WINDOW + start] = b'\n';
        bytes[2 * WINDOW + start] = b'\n';
        check(bytes);
    }
}

#[test]
fn reverse_slices_preserve_the_cut_row() {
    let mut bytes = b"old\n".to_vec();
    bytes.resize(WINDOW + 37, b'x');
    let wide_end = bytes.len();
    bytes.extend_from_slice(b"\nnext\n\nlast\r\n\xf0\x9f");

    let start = bytes.len() - WINDOW;
    let cut = start + fire_frames::first(&bytes[start..]).expect("end of wide row");
    assert_eq!(cut, wide_end);

    let mut expected = bytes.rsplit(|&b| b == b'\n');
    for mut rows in [&bytes[cut + 1..], &bytes[..cut]] {
        while let Some(i) = fire_frames::last(rows) {
            assert!(expected.next() == Some(&rows[i + 1..]));
            rows = &rows[..i];
        }
        assert!(expected.next() == Some(rows));
    }
    assert!(expected.next().is_none());
}

#[test]
fn arbitrary_reader_cuts_preserve_records() {
    use std::io::{BufRead, BufReader};

    for bytes in [
        &b""[..],
        b"\n",
        b"a\n0",
        b"\n\nabc\r\n\nend\n",
        b"abc\n\xf0\x9f\x8c\x99\n\0\xfftail",
    ] {
        assert!(fire_frames::reverse_rows(bytes).eq(bytes.rsplit(|&b| b == b'\n')));
        let expected = BufRead::split(bytes, b'\n')
            .collect::<Result<Vec<_>, _>>()
            .unwrap();
        for size in 1..=bytes.len() + 1 {
            let mut rows = Vec::new();
            fire_frames::read_rows(BufReader::with_capacity(size, bytes), |row| {
                rows.push(row.to_vec());
                Ok(())
            })
            .unwrap();
            assert_eq!(rows, expected, "buffer size {size}");
        }
    }
}

#[test]
fn interrupted_refill_preserves_partial_row_and_propagates_visitor_errors() {
    use std::io::{self, BufReader, Read};

    struct Source(u8);
    impl Read for Source {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            self.0 += 1;
            match self.0 {
                1 => (&b"ab"[..]).read(buf),
                2 => Err(io::ErrorKind::Interrupted.into()),
                3 => (&b"c\n"[..]).read(buf),
                _ => panic!("read past visitor error"),
            }
        }
    }
    let err = fire_frames::read_rows(BufReader::with_capacity(2, Source(0)), |row| {
        assert_eq!(row, b"abc");
        Err(io::ErrorKind::InvalidData.into())
    })
    .unwrap_err();
    assert_eq!(err.kind(), io::ErrorKind::InvalidData);
}

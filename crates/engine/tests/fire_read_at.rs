//! Positioned reads must return the requested journal bytes, regardless of the cursor.
#[path = "../src/fire_read_at.rs"]
mod fire_read_at;

use std::fs::File;
use std::io::Write;
use std::sync::atomic::{AtomicUsize, Ordering};

fn journal(data: &[u8], readable: bool) -> File {
    static NEXT: AtomicUsize = AtomicUsize::new(0);
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!("fire-read-at-{}-{id}", std::process::id()));
    let mut file = File::options()
        .create_new(true)
        .write(true)
        .read(readable)
        .open(&path)
        .unwrap();
    std::fs::remove_file(path).unwrap();
    file.write_all(data).unwrap();
    file
}

#[test]
fn repeated_reads_use_absolute_offsets() {
    let data = b"zero\x00one\n\xfftwo";
    let mut file = journal(data, true);
    for start in [9, 0, 4, 1, 9] {
        let mut buf = [0xa5; 6];
        let n = fire_read_at::read_at(&mut file, &mut buf[1..5], start as u64).unwrap();
        assert_eq!(n, 4);
        assert_eq!(&buf[1..5], &data[start..start + 4]);
        assert_eq!((buf[0], buf[5]), (0xa5, 0xa5));
    }
}

#[test]
fn short_read_preserves_the_unfilled_suffix() {
    let mut file = journal(b"older\nend", true);
    let mut buf = *b"12345678";
    assert_eq!(fire_read_at::read_at(&mut file, &mut buf, 6).unwrap(), 3);
    assert_eq!(&buf, b"end45678");
}

#[test]
fn at_and_past_eof_do_not_wrap_or_write() {
    let mut file = journal(b"abcd", true);
    for start in [4, 5, (1_u64 << 32) + 1] {
        let mut buf = *b"guard";
        let n = fire_read_at::read_at(&mut file, &mut buf, start).unwrap();
        assert_eq!(n, 0, "offset {start}");
        assert_eq!(&buf, b"guard");
    }
}

#[test]
fn empty_file_and_empty_destination_return_zero() {
    let mut buf = *b"sentinel";
    let mut empty = journal(b"", true);
    assert_eq!(fire_read_at::read_at(&mut empty, &mut buf, 0).unwrap(), 0);
    let mut file = journal(b"abc", true);
    let n = fire_read_at::read_at(&mut file, &mut buf[2..2], 1).unwrap();
    assert_eq!(n, 0);
    assert_eq!(&buf, b"sentinel");
}

#[test]
fn fills_across_multiple_journal_windows() {
    const WINDOW: usize = 64 * 1024;
    let data: Vec<_> = (0..20 * WINDOW).map(|i| (i % 251) as u8).collect();
    let mut file = journal(&data, true);
    let start = WINDOW - 3;
    let mut buf = vec![0; 16 * WINDOW + 7];
    let n = fire_read_at::read_at(&mut file, &mut buf, start as u64).unwrap();
    assert_eq!(n, buf.len());
    assert!(buf == data[start..start + n]);
}

#[test]
fn write_only_descriptor_is_an_error_not_eof() {
    let mut file = journal(b"not empty", false);
    let err = fire_read_at::read_at(&mut file, &mut [0; 4], 1).unwrap_err();
    #[cfg(unix)]
    {
        use std::os::unix::fs::FileExt;
        let expected = file.read_at(&mut [0; 4], 1).unwrap_err();
        assert_eq!(err.raw_os_error(), expected.raw_os_error());
    }
    assert_ne!(err.kind(), std::io::ErrorKind::UnexpectedEof);
}

#[cfg(fire_native)]
#[test]
fn rejects_window_past_off_t_limit() {
    let mut file = journal(b"abc", true);
    let mut buf = *b"guard";
    let err = fire_read_at::read_at(&mut file, &mut buf, i64::MAX as u64 - 1).unwrap_err();
    assert_eq!(err.kind(), std::io::ErrorKind::InvalidInput);
    assert_eq!(&buf, b"guard");
}

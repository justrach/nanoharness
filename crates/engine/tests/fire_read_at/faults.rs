//! Exercise the Fire read loop with private substitutes for the two OS calls.
//! Run via scripts/test-fire-read.sh, never interpose on the process libc.
#[path = "../../src/fire_read_at.rs"]
mod fire_read_at;

use std::cell::Cell;
use std::os::fd::AsRawFd;

thread_local! {
    static ERRNO: Cell<i32> = const { Cell::new(0) };
    static STEP: Cell<usize> = const { Cell::new(0) };
    static FD: Cell<u64> = const { Cell::new(u64::MAX) };
    static START: Cell<*mut u8> = const { Cell::new(std::ptr::null_mut()) };
}

#[unsafe(no_mangle)]
extern "C" fn journal_errno() -> *const i32 {
    ERRNO.with(|err| err.as_ptr())
}

#[unsafe(no_mangle)]
unsafe extern "C" fn journal_probe(fd: u64, dst: *mut u8, count: usize, off: u64) -> isize {
    let step = STEP.get();
    STEP.set(step + 1);
    let done = if step == 0 { 0 } else { 2 };
    if step > 2
        || fd != FD.get()
        || count != 5 - done
        || off != 41 + done as u64
        || dst != START.get().wrapping_add(done)
    {
        ERRNO.set(22);
        return -1;
    }
    if step == 1 {
        return -1;
    }
    let n = if step == 0 { 2 } else { 3 };
    // SAFETY: dst and count match the live buffer initialized below.
    unsafe { std::ptr::copy_nonoverlapping(b"abcde".as_ptr().add(done), dst, n) };
    n as isize
}

fn scripted(errno: i32, buf: &mut [u8; 5]) -> std::io::Result<usize> {
    let mut file = std::fs::File::open("/dev/null").unwrap();
    ERRNO.set(errno);
    STEP.set(0);
    FD.set(file.as_raw_fd() as u64);
    START.set(buf.as_mut_ptr());
    let result = fire_read_at::read_at(&mut file, buf, 41);
    START.set(std::ptr::null_mut());
    result
}

#[test]
fn retries_eintr_after_short_read() {
    let mut buf = *b"12345";
    assert_eq!(scripted(4, &mut buf).unwrap(), 5);
    assert_eq!(buf, *b"abcde");
    assert_eq!(STEP.get(), 3);
}

#[test]
fn error_after_short_read_is_not_eof() {
    let mut buf = *b"12345";
    assert_eq!(scripted(5, &mut buf).unwrap_err().raw_os_error(), Some(5));
    assert_eq!(buf, *b"ab345");
    assert_eq!(STEP.get(), 2);
}

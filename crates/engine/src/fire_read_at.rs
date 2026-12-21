//! Fill a journal window, allowing a short result only at EOF.
use std::{fs::File, io};

#[cfg(fire_native)]
#[link(name = "nanoharness_fire", kind = "static")]
unsafe extern "C" {
    fn nanoharness_read_at(fd: u64, dst: *mut u8, len: usize, offset: u64) -> isize;
}

#[cfg(fire_native)]
pub(crate) fn read_at(file: &mut File, bytes: &mut [u8], start: u64) -> io::Result<usize> {
    use std::os::fd::AsRawFd;

    if start > i64::MAX as u64 - bytes.len() as u64 {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    // SAFETY: file stays open and the whole buffer is exclusively borrowed.
    // read_at.fire passes at most len - done to pread at dst + done, never
    // retains pointers, and the checked offset fits a Darwin off_t.
    let n = unsafe {
        nanoharness_read_at(
            file.as_raw_fd() as u64,
            bytes.as_mut_ptr(),
            bytes.len(),
            start,
        )
    };
    if n < 0 {
        return Err(io::Error::from_raw_os_error(-n as i32));
    }
    Ok(n as usize)
}

#[cfg(not(fire_native))]
pub(crate) fn read_at(file: &mut File, bytes: &mut [u8], start: u64) -> io::Result<usize> {
    use io::{Read, Seek, SeekFrom};

    file.seek(SeekFrom::Start(start))?;
    let mut done = 0;
    while done < bytes.len() {
        match file.read(&mut bytes[done..]) {
            Ok(0) => break,
            Ok(n) => done += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        }
    }
    Ok(done)
}

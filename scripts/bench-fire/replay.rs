//! Equal-work control for replay.fire, not the engine's typed JSON decoder.
use std::env;
use std::fs::File;
use std::io::{self, Write};
use std::os::fd::AsFd;
use std::os::unix::fs::FileExt;

fn main() -> io::Result<()> {
    let mut cursor = env::args().nth(1).unwrap().parse::<u64>().unwrap();
    let input = File::from(io::stdin().as_fd().try_clone_to_owned()?);
    let mut output = io::stdout().lock();
    let mut buf = [0; 65536];
    let mut offset = 0;
    loop {
        let n = input.read_at(&mut buf, offset)?;
        let Some(last) = buf[..n].iter().rposition(|&b| b == b'\n') else {
            if n == buf.len() {
                return Err(io::ErrorKind::InvalidData.into());
            }
            if cursor == 0 {
                return Ok(());
            }
            (offset, cursor) = (0, 0);
            continue;
        };
        let mut rows = &buf[..=last];
        offset += rows.len() as u64;
        while cursor != 0 && !rows.is_empty() {
            let stop = rows.iter().position(|&b| b == b',').unwrap();
            let seq = std::str::from_utf8(&rows[7..stop])
                .unwrap()
                .parse::<u64>()
                .unwrap();
            if seq <= cursor {
                rows = &rows[rows.iter().position(|&b| b == b'\n').unwrap() + 1..];
            }
            if seq >= cursor {
                cursor = 0;
            }
        }
        output.write_all(rows)?;
    }
}

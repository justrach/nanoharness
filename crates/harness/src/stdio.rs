//! Bounded byte-oriented readers for subprocess transports.
use std::io;

use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, BufReader};

const MAX_FRAME: usize = 32 * 1024 * 1024;

/// A cancellation-safe JSONL frame reader. Invalid UTF-8 is a property of a
/// frame, not of the pipe. An over-limit frame terminates the transport rather
/// than allocating or waiting indefinitely for its newline.
pub(crate) struct Frames<R> {
    reader: BufReader<R>,
    frame: Vec<u8>,
    limit: usize,
}

impl<R: AsyncRead + Unpin> Frames<R> {
    pub(crate) fn new(reader: R) -> Self {
        Self {
            reader: BufReader::new(reader),
            frame: Vec::new(),
            limit: MAX_FRAME,
        }
    }

    pub(crate) async fn next(&mut self) -> io::Result<Option<Vec<u8>>> {
        loop {
            let chunk = self.reader.fill_buf().await?;
            if chunk.is_empty() {
                return if self.frame.is_empty() {
                    Ok(None)
                } else {
                    Ok(Some(std::mem::take(&mut self.frame)))
                };
            }
            let newline = chunk.iter().position(|&b| b == b'\n');
            let len = newline.unwrap_or(chunk.len());
            if len > self.limit.saturating_sub(self.frame.len()) {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "stdout frame exceeds byte limit",
                ));
            }
            self.frame.extend_from_slice(&chunk[..len]);
            self.reader.consume(len + usize::from(newline.is_some()));
            if newline.is_some() {
                if self.frame.last() == Some(&b'\r') {
                    self.frame.pop();
                }
                return Ok(Some(std::mem::take(&mut self.frame)));
            }
        }
    }

    /// Claude/Cursor tolerate non-protocol lines. Never decode invalid bytes
    /// into a potentially valid JSON message (e.g. an approval request ID).
    pub(crate) async fn next_line(&mut self) -> io::Result<Option<String>> {
        while let Some(bytes) = self.next().await? {
            if let Ok(line) = String::from_utf8(bytes) {
                return Ok(Some(line));
            }
        }
        Ok(None)
    }
}

/// Drain all stderr, retaining only a small lossy tail. Keep the end of a long
/// line, and decode only after a line boundary so fragmented UTF-8 is preserved.
pub(crate) async fn drain_stderr(reader: impl AsyncRead + Unpin, tail: crate::StderrTail) {
    drain_stderr_observing(reader, tail, |_| {}).await;
}

pub(crate) async fn drain_stderr_observing(
    mut reader: impl AsyncRead + Unpin,
    tail: crate::StderrTail,
    observe: impl Fn(&str),
) {
    struct CloseOnDrop(crate::StderrTail);
    impl Drop for CloseOnDrop {
        fn drop(&mut self) {
            self.0.close();
        }
    }
    let tail = CloseOnDrop(tail);
    // `cut`: the line's beginning was already dropped. The tail keeps a
    // long line's end; it masks a handed value cut at that edge too.
    let record = |line: &[u8], cut: bool| {
        let text = String::from_utf8_lossy(line);
        observe(&text);
        let mut start = text.len().saturating_sub(crate::StderrTail::KEEP_BYTES);
        while !text.is_char_boundary(start) {
            start += 1;
        }
        tail.0.push_cut(&text[start..], cut || start > 0);
    };
    const LINE_TAIL: usize = 2048;
    let mut line = Vec::with_capacity(LINE_TAIL);
    let mut cut = false;
    let mut buf = [0; 4096];
    while let Ok(n @ 1..) = reader.read(&mut buf).await {
        for chunk in buf[..n].split_inclusive(|b| *b == b'\n') {
            if chunk.len() >= LINE_TAIL {
                cut |= !line.is_empty() || chunk.len() > LINE_TAIL;
                line.clear();
                line.extend_from_slice(&chunk[chunk.len() - LINE_TAIL..]);
            } else {
                let excess = (line.len() + chunk.len()).saturating_sub(LINE_TAIL);
                cut |= excess > 0;
                line.drain(..excess);
                line.extend_from_slice(chunk);
            }
            if chunk.last() == Some(&b'\n') {
                record(&line, cut);
                line.clear();
                cut = false;
            }
        }
    }
    record(&line, cut);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;
    use tokio::io::AsyncWriteExt;

    #[tokio::test]
    async fn invalid_utf8_does_not_consume_the_next_frame() {
        let input = b"banner \xff\r\n{\"ok\":true}\r\nlast";
        let mut frames = Frames::new(input.as_slice());
        assert_eq!(
            frames.next_line().await.unwrap().as_deref(),
            Some("{\"ok\":true}")
        );
        assert_eq!(frames.next_line().await.unwrap().as_deref(), Some("last"));
        assert_eq!(frames.next_line().await.unwrap(), None);
    }

    #[tokio::test]
    async fn partial_frame_survives_cancellation_and_is_bounded() {
        let (mut peer, read) = tokio::io::duplex(32);
        let mut frames = Frames::new(read);
        frames.limit = 4;
        peer.write_all(b"123").await.unwrap();
        assert!(
            tokio::time::timeout(Duration::from_millis(10), frames.next())
                .await
                .is_err()
        );
        peer.write_all(b"4\n12345").await.unwrap();
        assert_eq!(frames.next().await.unwrap().unwrap(), b"1234");
        assert_eq!(
            frames.next().await.unwrap_err().kind(),
            io::ErrorKind::InvalidData
        );
    }

    #[tokio::test]
    async fn stderr_drains_bad_utf8_and_keeps_end_of_long_lines() {
        let (mut peer, read) = tokio::io::duplex(16);
        let tail = crate::StderrTail::default();
        tokio::time::timeout(Duration::from_secs(2), async {
            let send = async move {
                peer.write_all(&[b'x'; 8192]).await.unwrap();
                peer.write_all(b"\xff end\nlast diagnostic").await.unwrap();
            };
            tokio::join!(send, drain_stderr(read, tail.clone()));
        })
        .await
        .unwrap();
        tail.wait_closed().await;
        assert!(tail.snapshot().unwrap().ends_with("� end\nlast diagnostic"));
    }
}

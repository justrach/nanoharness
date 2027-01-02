//! Single-lane nano-glimmer --session transport. The engine owns the child
//! until unload. Pipe reads never take the progress lock or block Stop.
use super::{
    GlimmerProgressSlot, NativeGlimmerProgress, NativeModelKind, ParsedGlimmerOutput,
    parse_glimmer_output,
};
use std::io::{BufRead, BufReader, Read, Write};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant};
use tokio_util::sync::CancellationToken;

pub(super) struct Session {
    child: Child,
    commands: mpsc::SyncSender<String>,
    frames: mpsc::Receiver<String>,
    diagnostic: Arc<Mutex<String>>,
}

fn read_lines(pipe: impl Read, mut consume: impl FnMut(String) -> bool) {
    let mut reader = BufReader::new(pipe);
    // Bound individual frames even if a custom binary never sends a newline.
    const LIMIT: u64 = 1024 * 1024;
    loop {
        let mut line = String::new();
        match reader.by_ref().take(LIMIT).read_line(&mut line) {
            Ok(0) | Err(_) => break,
            Ok(_) if !line.ends_with('\n') => break,
            _ => {}
        }
        line.truncate(line.trim_end().len());
        if !consume(line) {
            break;
        }
    }
}

impl Session {
    pub(super) fn open(mut cmd: Command, cancel: &CancellationToken) -> Result<Self, String> {
        let mut child = cmd
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| format!("could not start nano-glimmer: {e}"))?;
        let mut input = child.stdin.take().expect("piped stdin");
        let output = child.stdout.take().expect("piped stdout");
        let errors = child.stderr.take().expect("piped stderr");
        let (commands, writer) = mpsc::sync_channel::<String>(1);
        let (reader, frames) = mpsc::sync_channel(16);
        let session = Self {
            child,
            commands,
            frames,
            diagnostic: Arc::default(),
        };
        // Keep both directions cancellable, including a large prompt being
        // written to a process that has stopped consuming input.
        let diagnostic = session.diagnostic.clone();
        std::thread::Builder::new()
            .name("glimmer-errors".into())
            .spawn(move || {
                read_lines(errors, |line| {
                    if !line.is_empty() && line.len() <= 1024 {
                        *diagnostic.lock().unwrap_or_else(|p| p.into_inner()) = line;
                    }
                    true
                });
            })
            .map_err(|e| e.to_string())?;
        std::thread::Builder::new()
            .name("glimmer-output".into())
            .spawn(move || {
                read_lines(output, |line| reader.send(line).is_ok());
            })
            .map_err(|e| e.to_string())?;
        std::thread::Builder::new()
            .name("glimmer-input".into())
            .spawn(move || {
                for command in writer {
                    if input.write_all(command.as_bytes()).is_err() {
                        break;
                    }
                }
            })
            .map_err(|e| e.to_string())?;
        if session.next(cancel)? != "READY" {
            return Err(
                "Expected READY from nano-glimmer. Use NanoAttention 0.3.96 or newer.".into(),
            );
        }
        Ok(session)
    }

    fn next(&self, cancel: &CancellationToken) -> Result<String, String> {
        let start = Instant::now();
        loop {
            if cancel.is_cancelled() {
                return Err("Glimmer stopped".into());
            }
            match self.frames.recv_timeout(Duration::from_millis(100)) {
                Ok(line) => return Ok(line),
                Err(mpsc::RecvTimeoutError::Disconnected) => {
                    let last = self.diagnostic.lock().unwrap_or_else(|p| p.into_inner());
                    return Err(format!(
                        "nano-glimmer closed its output before completing the request. {last}"
                    ));
                }
                Err(mpsc::RecvTimeoutError::Timeout)
                    if start.elapsed() >= Duration::from_secs(600) =>
                {
                    return Err(
                        "No progress from nano-glimmer for ten minutes. Restart the local model."
                            .into(),
                    );
                }
                Err(_) => {}
            }
        }
    }

    pub(super) fn generate(
        &self,
        prompt: &[u32],
        limit: u32,
        kind: NativeModelKind,
        progress: &GlimmerProgressSlot,
        cancel: &CancellationToken,
    ) -> Result<ParsedGlimmerOutput, String> {
        use std::fmt::Write;
        let mut cmd = format!("GENERATE {limit} ");
        for (i, token) in prompt.iter().enumerate() {
            if i != 0 {
                cmd.push(',');
            }
            write!(cmd, "{token}").unwrap();
        }
        cmd.push('\n');
        self.commands
            .try_send(cmd)
            .map_err(|_| "could not send prompt to nano-glimmer")?;
        let publish = |phase, current, total| {
            *progress.lock().unwrap_or_else(|p| p.into_inner()) = Some(NativeGlimmerProgress {
                model: kind,
                phase,
                current,
                total,
            });
        };
        let total = prompt.len() as u32;
        publish("prefill", 0, total);
        let mut prefill = 0;
        let mut decoded = 0;
        let mut stats = String::new();
        loop {
            let line = self.next(cancel)?;
            if line.starts_with("GEN_TOKENS ") {
                let reply = parse_glimmer_output(&line, &stats)?;
                if reply.tokens.is_empty()
                    || reply.tokens.len() > limit as usize
                    || reply.tokens.len() < decoded as usize
                {
                    return Err("invalid output length from nano-glimmer".into());
                }
                return Ok(reply);
            } else if line.starts_with("STATS ") {
                stats = line;
            } else if let Some(reason) = line.strip_prefix("ERROR ") {
                return Err(format!("nano-glimmer rejected the request: {reason}"));
            } else if let Some(pair) = line.strip_prefix("PREFILL ")
                && let Some((done, size)) = pair.split_once(' ')
                && let (Ok(n), Ok(size)) = (done.parse::<u32>(), size.parse::<u32>())
                && size == total
                && decoded == 0
                && n >= prefill
                && n <= total
            {
                prefill = n;
                publish("prefill", n, total);
            } else if let Some(count) = line.strip_prefix("DECODE ")
                && let Ok(n) = count.parse::<u32>()
                && n > decoded
                && n <= limit
            {
                decoded = n;
                publish("decode", n, limit);
            } else {
                return Err("invalid progress frame from nano-glimmer".into());
            }
        }
    }

    pub(super) fn quit(&mut self) {
        if self.commands.try_send("QUIT\n".into()).is_ok() {
            let start = Instant::now();
            while start.elapsed() < Duration::from_secs(1) {
                if !matches!(self.child.try_wait(), Ok(None)) {
                    break;
                }
                std::thread::sleep(Duration::from_millis(10));
            }
        }
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

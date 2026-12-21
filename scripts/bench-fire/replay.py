"""Check the synthetic replay subset and measure each child independently on macOS."""
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path


LIMIT = 10_000_000


def row(seq, text):
    event = {"type": "textDelta", "text": text}
    return json.dumps({"seq": seq, "event": event}, separators=(",", ":"), ensure_ascii=False).encode() + b"\n"


def run(binary, source, cursor, output=subprocess.PIPE, timed=False):
    cmd = [str(binary), str(cursor)]
    if timed:
        cmd = ["/usr/bin/time", "-l", *cmd]
    source.seek(0)
    return subprocess.run(cmd, stdin=source, stdout=output, stderr=subprocess.PIPE, check=True, timeout=30)


def check(binary):
    with tempfile.TemporaryFile() as source:
        assert run(binary, source, 0).stdout == b""
        # Exercise cross-window lines, escaped newlines, gaps, and a torn tail.
        rows = [(1, row(1, "a" * 65000)), (3, row(3, "🌙\n" * 500)), (10, row(10, '"quoted"'))]
        source.write(b"".join(data for _, data in rows) + b'{"seq":11,')
        for cursor in (0, 1, 2, 3, 9, 10, 11):
            expected = b"".join(data for seq, data in rows if seq > cursor or cursor > rows[-1][0])
            assert run(binary, source, cursor).stdout == expected, (binary, cursor)


def profile(binaries):
    with tempfile.TemporaryFile() as source, tempfile.TemporaryFile() as actual:
        for i in range(1, 65537):
            source.write(row(i, "x" * 512))
        size = source.tell()
        print(f"Synthetic journal: {size:,} bytes, 65,536 events")
        for binary in binaries:
            peaks, rss = [], []
            for _ in range(3):
                actual.seek(0)
                actual.truncate()
                result = run(binary, source, 0, actual, timed=True)
                assert actual.tell() == size
                source.seek(0)
                actual.seek(0)
                while True:
                    chunk = source.read(65536)
                    if not chunk:
                        break
                    assert actual.read(len(chunk)) == chunk
                peaks.append(int(re.search(rb"(\d+)\s+peak memory footprint", result.stderr)[1]))
                rss.append(int(re.search(rb"(\d+)\s+maximum resident set size", result.stderr)[1]))
            print(f"{binary.name}: executable {binary.stat().st_size:,}, max footprint {max(peaks):,}, max RSS {max(rss):,} bytes")
            if max(peaks + rss + [binary.stat().st_size]) >= LIMIT:
                raise SystemExit(f"{binary.name} exceeded the {LIMIT:,} byte target")


if __name__ == "__main__":
    if sys.platform != "darwin" or len(sys.argv) < 2 or not __debug__:
        raise SystemExit("macOS: python3 replay.py BINARY [BINARY ...] (assertions required)")
    programs = [Path(arg).resolve(strict=True) for arg in sys.argv[1:]]
    for program in programs:
        check(program)
    profile(programs)

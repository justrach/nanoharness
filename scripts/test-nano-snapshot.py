#!/usr/bin/env python3
"""Exercise a debug desktop snapshot with a disposable profile and no live engine."""

from pathlib import Path
import socket
import subprocess
import sys
import tempfile


def snapshot(executable: Path) -> None:
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="nano-snapshot-") as tmp:
        home = Path(tmp)
        data = home / "data"
        data.mkdir()
        (data / "nano-ui-settings.json").write_text(
            '{"uiMode":"developer","surface":"opaque","appearance":"light"}'
        )
        image = home / "first-frame.png"
        with socket.socket() as reserved:
            reserved.bind(("127.0.0.1", 0))
            env = {
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "HOME": tmp,
                "CODEX_HOME": str(home / "codex"),
                "HARNESS_DATA_DIR": str(data),
                "HARNESS_IPC_PORT": str(reserved.getsockname()[1]),
                # A managed Graff lookup should never be needed for a frame.
                "GRAFF_EXECUTABLE": "/usr/bin/false",
                "HARNESS_NANO_ENGINE_BIN": "/usr/bin/true",
                "HARNESS_AUTO_UPDATE": "0",
                "HARNESS_GRAFF_AUTO_UPDATE": "0",
                "LANG": "en_US.UTF-8",
                "HARNESS_NO_LOGIN_SHELL": "1",
                "HARNESS_SETUP_OFF": "1",
            }
        run = subprocess.run(
            [executable, "--nanoui-hidden", f"--nanoui-snapshot={image}"],
            cwd=home, env=env, capture_output=True, timeout=30,
        )
        if not image.exists() or not image.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
            raise AssertionError("Expected a PNG of the first frame")
        if run.returncode:
            raise AssertionError(f"Snapshot wrote its PNG but exited with {run.returncode}")
        if b"SafeAllocator" in run.stderr and b"release.zig" in run.stderr:
            raise AssertionError("A release check was still allocated at shutdown")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/test-nano-snapshot.py <debug harness-nano>")
    # A response arriving during allocator teardown used to race the main thread.
    for _ in range(5):
        snapshot(Path(sys.argv[1]).resolve(strict=True))
    print("All five native snapshots finished cleanly.")

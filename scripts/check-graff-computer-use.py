#!/usr/bin/env python3
"""Check embedded Computer Use in a staged Mac bundle without launching the GUI."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile


ALIAS = Path("Contents/Resources/bin/nanocua.app/Contents/MacOS/nanocua")
TARGET = Path("../../../../../MacOS/harness")


def private_alias(app, create=False):
    # Do not follow a directory link out of a staged app or replace a file.
    parent = app
    for part in ALIAS.parent.parts:
        parent /= part
        if parent.is_symlink():
            raise ValueError("unexpected symlink in the Computer Use path")
        if create:
            parent.mkdir(exist_ok=True)
    host = app / "Contents/MacOS/harness"
    if host.parent.is_symlink() or host.is_symlink() or not host.is_file():
        raise ValueError("missing or redirected bundled Harness CLI")
    alias = app / ALIAS
    if not alias.is_symlink() and not alias.exists():
        if not create:
            return False
        alias.symlink_to(TARGET)
    if not alias.is_symlink() or alias.readlink() != TARGET or not alias.samefile(app / "Contents/MacOS/harness"):
        raise ValueError("unexpected Computer Use executable")
    return True


def ready(server, has_alias):
    expected = {
        "name": "nanocua", "source": "shipped",
        "transport": "stdio", "state": "ready",
    }
    return (
        isinstance(server, dict)
        and server.get("origin") in (("harness", "nanocua") if has_alias else ("harness",))
        and server.get("enabled") is True
        and all(server.get(k) == v for k, v in expected.items())
        and isinstance(server.get("tools"), list)
        and any(isinstance(tool, dict) and tool.get("name") == "list_apps"
                for tool in server["tools"])
    )


def check(app, stage=False):
    has_alias = private_alias(app)
    try:
        return reconnect(app, has_alias)
    except subprocess.CalledProcessError as exc:
        # Older releases discover a sibling executable and use its exact
        # path to scope input to one turn. No second app is installed.
        if not stage or has_alias or b"nanocua.app is not installed" not in exc.stderr:
            raise
    private_alias(app, create=True)
    try:
        if reconnect(app, True):
            return True
    except Exception:
        (app / ALIAS).unlink()
        raise
    (app / ALIAS).unlink()
    return False


def reconnect(app, has_alias):
    # A fresh user has no standalone nanocua.app, MCP config, or tool cache.
    # reconnect performs the stdio handshake and tools/list locally. It never
    # needs permission to read running apps or a model provider key.
    with tempfile.TemporaryDirectory(prefix="harness-cua-") as tmp:
        home = Path(tmp).resolve()
        (home / "Applications").mkdir()
        (home / "Applications/Harness.app").symlink_to(app, target_is_directory=True)
        result = subprocess.run(
            [app / "Contents/Resources/bin/graff", "mcp", "reconnect", "nanocua", "--json"],
            cwd=home, timeout=20, stdin=subprocess.DEVNULL, capture_output=True,
            env={
                "HOME": str(home), "PATH": "/usr/bin:/bin",
                "GRAFF_NO_UPDATE_CHECK": "1", "GRAFF_NO_TELEMETRY": "1",
                "GRAFF_NO_PLUGINS": "1", "GRAFF_NO_ADOPT": "1",
                "NANOCUA_SOCKET": str(home / "unused.sock"), "HARNESS_CUA_NO_LAUNCH": "1",
            },
            check=True,
        )
        report = json.loads(result.stdout)
        servers = report.get("servers") if isinstance(report, dict) else None
        return isinstance(servers, list) and any(ready(server, has_alias) for server in servers)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--stage", action="store_true", help="add a private CLI link if required by this Graff release")
    args = parser.parse_args()
    try:
        if check(args.app.resolve(), args.stage):
            print("Verified embedded Computer Use through Graff (nanocua / list_apps).")
            return 0
        reason = "the embedded server did not advertise list_apps"
    except subprocess.TimeoutExpired:
        reason = "the connection timed out"
    except subprocess.CalledProcessError as exc:
        reason = f"Graff exited with status {exc.returncode}"
    except (ValueError, OSError) as exc:
        reason = str(exc)
    print(
        f"Graff could not verify the embedded nanocua server in {args.app} ({reason}). "
        "Set GRAFF_BINARY to a Graff build that supports Harness.app and 'harness cua mcp'.",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())

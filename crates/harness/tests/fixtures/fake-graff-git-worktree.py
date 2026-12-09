#!/usr/bin/env python3
"""Offline ACP fixture for Graff-owned worktrees in a real git repository.

It follows graff's own rules (codegraff `src/task_workspace.zig`):
`graff worktree create <name> <base>` refuses with NameCollision when
`.graff/worktrees/<name>` (relative to its cwd) or branch
`worktree-<name>` already exists; `-w <name>` reuses the directory when it
exists and otherwise creates it with the same check. Creation runs
`git worktree add <dest> -b worktree-<name> <base>`. session/load only
accepts the checkout the process runs in, like graff 0.0.302.x."""

import json
import os
import subprocess
import sys

COLLISION = "that workspace name is already a worktree or branch — pick another name"


def git(*args, cwd=None):
    return subprocess.run(["git", *args], cwd=cwd or os.getcwd(), capture_output=True, text=True)


def create(name, base):
    dest = os.path.join(os.getcwd(), ".graff", "worktrees", name)
    branch = "worktree-" + name
    if os.path.exists(dest) or git("show-ref", "--verify", "--quiet", "refs/heads/" + branch).returncode == 0:
        return None
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    added = git("worktree", "add", dest, "-b", branch, base)
    if added.returncode != 0:
        sys.stderr.write(added.stderr)
        sys.exit(1)
    return dest


def reply(request, result=None, error=None):
    body = {"jsonrpc": "2.0", "id": request["id"]}
    body["error" if error else "result"] = error or result or {}
    print(json.dumps(body), flush=True)


args = sys.argv[1:]
if args[:2] == ["worktree", "create"]:
    name, base = args[2:]
    if create(name, base) is None:
        print("✗ " + COLLISION)
        sys.exit(1)
    print("✓ workspace " + name)
    sys.exit(0)

if "-w" in args:
    name = args[args.index("-w") + 1]
    tree = os.path.join(os.getcwd(), ".graff", "worktrees", name)
    if not os.path.isdir(tree) and create(name, "HEAD") is None:
        sys.stderr.write("--worktree '%s': %s\n" % (name, COLLISION))
        sys.exit(1)
    os.chdir(tree)

for line in sys.stdin:
    request = json.loads(line)
    method = request.get("method")
    if method == "initialize":
        reply(request, {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}})
    elif method == "session/load":
        cwd = request.get("params", {}).get("cwd")
        if cwd and os.path.exists(cwd) and os.path.samefile(cwd, os.getcwd()):
            reply(request)
        else:
            reply(request, error={"code": -32602, "message": "Session workspace does not match the selected workspace"})
    elif method == "session/new":
        reply(request, {"sessionId": "fresh", "cwd": os.getcwd()})
    elif method == "session/prompt":
        reply(request, {"stopReason": "end_turn"})
        break
    else:
        reply(request)

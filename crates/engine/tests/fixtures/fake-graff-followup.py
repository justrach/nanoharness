#!/usr/bin/env python3
"""Offline `graff acp` for follow-ups in Graff-owned worktrees of a real git repo.

Follows graff's own rules (codegraff `src/task_workspace.zig`): creating tree
`<name>` refuses with NameCollision when `.graff/worktrees/<name>` (relative
to its cwd) or branch `worktree-<name>` exists; `-w <name>` reuses the folder
when it exists and otherwise creates it with that check, via
`git worktree add <dest> -b worktree-<name> <base>`. session/load only accepts
the checkout the process runs in.

Prompts: `[hold]` keeps the turn running until session/cancel; `[switch:<m>]`
creates tree `<m>` and moves the session there (`workspace use`), reporting it
with `session_info_update` `_meta["graff/cwd"]`.

Every launch and creation is appended to `<git-common-dir>/fake-graff.jsonl`."""

import json
import os
import select
import subprocess
import sys

COLLISION = "that workspace name is already a worktree or branch — pick another name"
LAUNCH_ROOT = os.getcwd()


def git(*args, cwd=None):
    return subprocess.run(["git", *args], cwd=cwd or os.getcwd(), capture_output=True, text=True)


def log(event):
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=LAUNCH_ROOT).stdout.strip()
    if common:
        with open(os.path.join(common, "fake-graff.jsonl"), "a") as file:
            file.write(json.dumps(event) + "\n")


def create(name, base):
    dest = os.path.join(LAUNCH_ROOT, ".graff", "worktrees", name)
    branch = "worktree-" + name
    if os.path.exists(dest) or git("show-ref", "--verify", "--quiet", "refs/heads/" + branch, cwd=LAUNCH_ROOT).returncode == 0:
        log({"event": "collision", "name": name})
        return None
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    added = git("worktree", "add", dest, "-b", branch, base, cwd=LAUNCH_ROOT)
    if added.returncode != 0:
        sys.stderr.write(added.stderr)
        sys.exit(1)
    log({"event": "create", "name": name})
    return dest


args = sys.argv[1:]
if args[:2] == ["worktree", "create"]:
    name, base = args[2:4]
    if create(name, base) is None:
        print("✗ " + COLLISION)
        sys.exit(1)
    print("✓ workspace " + name)
    sys.exit(0)

name = args[args.index("-w") + 1] if "-w" in args else None
if name is not None:
    tree = os.path.join(LAUNCH_ROOT, ".graff", "worktrees", name)
    if not os.path.isdir(tree) and create(name, "HEAD") is None:
        sys.stderr.write("--worktree '%s': %s\n" % (name, COLLISION))
        sys.exit(1)
    os.chdir(tree)
log({"event": "launch", "worktree": name, "cwd": os.getcwd()})

buffer = b""


def read():
    global buffer
    while b"\n" not in buffer:
        if not select.select([sys.stdin], [], [], 30)[0]:
            sys.exit(3)
        data = os.read(sys.stdin.fileno(), 65536)
        if not data:
            sys.exit(0)
        buffer += data
    line, buffer = buffer.split(b"\n", 1)
    return json.loads(line)


def emit(body):
    print(json.dumps({"jsonrpc": "2.0", **body}), flush=True)


def reply(request, result=None, error=None):
    if "id" not in request:
        return
    emit({"id": request["id"], ("error" if error else "result"): error or result or {}})


def update(session, body):
    emit({"method": "session/update", "params": {"sessionId": session, "update": body}})


session = "graff-session"
while True:
    request = read()
    method = request.get("method")
    if method == "initialize":
        reply(request, {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}})
    elif method == "session/load":
        cwd = request.get("params", {}).get("cwd")
        if cwd and os.path.exists(cwd) and os.path.samefile(cwd, os.getcwd()):
            session = request["params"].get("sessionId", session)
            reply(request)
        else:
            reply(request, error={"code": -32602, "message": "Session workspace does not match the selected workspace"})
    elif method == "session/new":
        reply(request, {"sessionId": session, "cwd": os.getcwd()})
    elif method == "session/prompt":
        text = "".join(part.get("text", "") for part in request["params"]["prompt"])
        log({"event": "prompt", "text": text, "cwd": os.getcwd()})
        if "[switch:" in text:
            moved = text.split("[switch:", 1)[1].split("]", 1)[0]
            dest = create(moved, "HEAD")
            os.chdir(dest)
            update(session, {"sessionUpdate": "session_info_update",
                             "_meta": {"graff/cwd": dest, "graff/worktree": {"path": dest}}})
        if "[hold]" in text:
            update(session, {"sessionUpdate": "agent_message_chunk",
                             "content": {"type": "text", "text": "working"}})
            while True:
                incoming = read()
                if incoming.get("method") == "session/cancel":
                    break
                reply(incoming)
            reply(request, {"stopReason": "cancelled"})
            break
        update(session, {"sessionUpdate": "agent_message_chunk",
                         "content": {"type": "text", "text": "ack: " + text}})
        reply(request, {"stopReason": "end_turn"})
        break
    else:
        reply(request)

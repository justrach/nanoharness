#!/usr/bin/env python3
"""Loopback model for graff_worker_interop.rs; never speaks ACP."""
import http.server
import itertools
import json
import pathlib
import socketserver
import sys
import threading
import time
import traceback

root = pathlib.Path(sys.argv[1])
condition = threading.Condition()
started = set()
root_calls = 0
call_ids = itertools.count(1)


def mark(name, text=""):
    (root / name).write_text(text, encoding="utf-8")


def reply(body):
    global root_calls
    messages = body.get("messages", [])
    tools = {entry.get("function", entry).get("name") for entry in body.get("tools", [])}
    if not tools:
        return {"text": "Synthetic title"}
    users = "\n".join(str(m.get("content", "")) for m in messages if m.get("role") == "user")
    # Child tasks are newest, even if the root's text was inherited as context.
    markers = [(users.rfind("NANO_WORKER_" + n), n) for n in ("ALPHA", "BETA")]
    position, worker = max(markers)
    if "subagent" not in tools and position >= 0:
        with condition:
            started.add(worker)
            mark("started-" + worker)
            condition.notify_all()
        if worker == "BETA":
            deadline = time.monotonic() + 90
            while not (root / "release-beta").exists():
                if time.monotonic() > deadline:
                    raise AssertionError("held worker was not released")
                time.sleep(0.02)
            mark("finished-BETA")
        return {"text": "VISIBLE_WORKER_" + worker}
    if "NANO_RESUME" in users:
        # No silent new-session fallback: the second model call must actually
        # contain the prior user turn and assistant answer, not just a new ID.
        assert any(m.get("role") == "user" and "NANO_ROOT" in str(m.get("content", "")) for m in messages), "resume lost first user turn"
        assert any(m.get("role") == "assistant" and "VISIBLE_ROOT_FIRST" in str(m.get("content", "")) for m in messages), "resume lost first assistant answer"
        resumed_at = max(i for i, m in enumerate(messages)
                         if m.get("role") == "user" and "NANO_RESUME" in str(m.get("content", "")))
        results = [m for m in messages[resumed_at + 1:] if m.get("role") == "tool"]
        if not results:
            assert "read_file" in tools, "resume cannot exercise a visible Preview tool"
            return {"tool": "read_file", "arguments": {"path": "alpha.txt"}}
        assert any("Synthetic review input." in str(m.get("content", "")) for m in results), "resume tool result missing"
        mark("resume-history-ok")
        return {"text": "VISIBLE_ROOT_RESUMED"}
    assert "NANO_ROOT" in users, f"unidentified model request: tools={sorted(tools)} users={users!r}"
    if "subagent" not in tools:
        assert "load_tool_schemas" in tools, f"subagent is unavailable: {sorted(tools)}"
        return {"tool": "load_tool_schemas", "arguments": {"tools": ["subagent"]}}
    with condition:
        root_calls += 1
        step = root_calls
    if step == 1:
        return {"tool": "subagent", "arguments": {
            "tasks": [
                {"description": "Read alpha", "prompt": "NANO_WORKER_ALPHA Inspect alpha.txt and report."},
                {"description": "Read beta", "prompt": "NANO_WORKER_BETA Inspect beta.txt and report."},
            ], "isolation": "shared_cwd", "run_in_background": True}}
    assert step == 2, "unexpected root model request"
    with condition:
        assert condition.wait_for(lambda: len(started) == 2, timeout=45), "both workers did not start"
    return {"text": "VISIBLE_ROOT_FIRST"}


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self):
        # Avoid hostname/DNS resolution: only numeric loopback is allowed.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        payload = b'{"data":[]}'
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        body = {}
        try:
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            result = reply(body)
        except Exception:
            mark("fixture-error", traceback.format_exc())
            result = {"text": "FIXTURE_ERROR"}
        message = {"role": "assistant", "content": result.get("text", "")}
        if "tool" in result:
            message["tool_calls"] = [{"id": f"call_{next(call_ids)}", "type": "function", "function": {
                "name": result["tool"], "arguments": json.dumps(result["arguments"])}}]
        finish = "tool_calls" if "tool_calls" in message else "stop"
        usage = {"prompt_tokens": 8, "completion_tokens": 4, "total_tokens": 12}
        if body.get("stream"):
            chunks = []
            if message["content"]:
                chunks.append({"role": "assistant", "content": message["content"]})
            if "tool_calls" in message:
                call = dict(message["tool_calls"][0], index=0)
                chunks.append({"tool_calls": [call]})
            frames = [dict(id="mock", object="chat.completion.chunk", model="mock",
                           choices=[{"index": 0, "delta": chunk, "finish_reason": None}])
                      for chunk in chunks]
            frames.append(dict(id="mock", object="chat.completion.chunk", model="mock", usage=usage,
                               choices=[{"index": 0, "delta": {}, "finish_reason": finish}]))
            payload = b"".join(b"data: " + json.dumps(frame).encode() + b"\n\n" for frame in frames) + b"data: [DONE]\n\n"
            kind = "text/event-stream"
        else:
            payload = json.dumps(dict(id="mock", object="chat.completion", model="mock", usage=usage,
                                      choices=[{"index": 0, "message": message, "finish_reason": finish}])).encode()
            kind = "application/json"
        self.send_response(200)
        self.send_header("content-type", kind)
        self.send_header("content-length", str(len(payload)))
        self.send_header("connection", "close")
        self.end_headers()
        self.wfile.write(payload)
        self.close_connection = True

    def log_message(self, *_args):
        pass


server = Server(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()

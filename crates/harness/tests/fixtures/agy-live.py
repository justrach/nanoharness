#!/usr/bin/env python3
"""Synchronous ACP peer. No clock, network, or access outside the fixture."""
import json
import pathlib
import sys

version, order = pathlib.Path("case").read_text().split()
session = "synthetic-design"


def emit(**frame):
    print(json.dumps(dict(jsonrpc="2.0", **frame)), flush=True)


def receive():
    frame = json.loads(sys.stdin.readline())
    with open("traffic", "a") as output:
        print(frame.get("method", "response"), file=output)
    return frame


def text(value):
    emit(method="session/update", params={
        "sessionId": session, "update": {"sessionUpdate": "agent_message_chunk",
        "content": {"type": "text", "text": value}}})


def completed(request):
    emit(id=request["id"], result={"stopReason": "end_turn"})


init = receive()
assert init["method"] == "initialize"
result = {"protocolVersion": 1}
if version != "missing":
    result["agentInfo"] = {"name": "agy", "version": version}
if order == "extension":
    result["_meta"] = {"steering": {"supported": True}}
emit(id=init["id"], result=result)
new = receive()
assert new["method"] == "session/new"
emit(id=new["id"], result={"sessionId": session})
first = receive()
assert first["method"] == "session/prompt"
text("draft")

if order == "legacy":
    # The test answers only after the mailbox has consumed its correction.
    emit(id="gate", method="elicitation/create", params={
        "sessionId": session, "mode": "form", "message": "Finish draft?",
        "requestedSchema": {"type": "object", "properties": {
            "finish": {"type": "boolean", "title": "Finish draft?"}}}})
    assert receive()["id"] == "gate"
    completed(first)

# New versions cannot finish their first turn without seeing the correction.
second = receive()
assert second["id"] != first["id"]
assert second["params"]["sessionId"] == session
assert second["params"]["prompt"] == [{"type": "text", "text": "Use charcoal"}]
if order == "extension":
    assert second["method"] == "_session/steering"
    emit(id=second["id"], result={"outcome": "injected"})
    text("revised")
    completed(first)
else:
    assert second["method"] == "session/prompt"
    if order != "legacy":
        early, late = (first, second) if order == "original-first" else (second, first)
        completed(early)
        # The client must still drain server requests while the other RPC is open.
        emit(id="barrier", method="fixture/ping", params={"sessionId": session})
        assert receive()["id"] == "barrier"
    text("revised")
    completed(second if order == "legacy" else late)

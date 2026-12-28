#!/usr/bin/env python3
"""Synthetic ACP peer. Interleave updates for two sessions before the first reply."""
import json
import sys


def emit(**fields):
    print(json.dumps({"jsonrpc": "2.0", **fields}), flush=True)


def update(session, kind, **fields):
    emit(method="session/update", params={
        "sessionId": session, "update": {"sessionUpdate": kind, **fields}
    })


def select(session, category, value):
    update(session, "config_option_update", configOptions=[{
        "id": "agent-" + category, "type": "select", "category": category,
        "name": category.title(), "currentValue": value,
        "options": [{"name": value.title(), "value": value}],
    }])


for line in sys.stdin:
    req = json.loads(line)
    if "id" not in req:
        continue
    method = req.get("method")
    result = {}
    if method == "initialize":
        result = {"protocolVersion": 1, "agentCapabilities": {}}
    elif method == "session/new":
        result = {"sessionId": "s-1"}
    elif method == "session/prompt":
        if "mode-only" in req["params"]["prompt"][0]["text"]:
            select("s-1", "mode", "plan")
        else:
            select("s-1", "model", "test-fast")
            update("s-1", "current_mode_update", currentModeId="plan")
        select("other", "model", "test-foreign")
        update("other", "current_mode_update", currentModeId="bypass")
        update("s-1", "agent_message_chunk", content={"type": "text", "text": "OK"})
        result = {"stopReason": "end_turn"}
    emit(id=req["id"], result=result)

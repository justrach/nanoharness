#!/usr/bin/env bash
# Two-device e2e smoke: real edge (wrangler dev), two headless engines, and the
# harness-rpc e2e_driver example proving the doc-queued cross-device command path:
#
#   B queues a Run into the chat doc -> nudge -> A (host) executes via the mock
#   harness -> transcript + session status sync A -> edge -> B.
#
# Both engines run as the SAME user (alice@org1) on different devices — harness's
# one-user-many-devices model; chat/device rooms are claim-on-first-join per user.
#
# Usage: scripts/e2e-smoke.sh   (needs `npm ci` in edge/ once)
# Env:   HARNESS_E2E_EDGE_PORT (default 27640), HARNESS_E2E_A_PORT (27801),
#        HARNESS_E2E_B_PORT (27802), HARNESS_E2E_KEEP_LOGS=1 to keep logs.
#        Each run gets fresh engine data directories under a new temp directory.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v cargo >/dev/null 2>&1 || PATH="$HOME/.cargo/bin:$PATH"
EDGE_PORT="${HARNESS_E2E_EDGE_PORT:-27640}"
EDGE_URL="http://localhost:${EDGE_PORT}"
TOKEN="alice@org1"
ORG="org1"
A_PORT="${HARNESS_E2E_A_PORT:-27801}"
B_PORT="${HARNESS_E2E_B_PORT:-27802}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/harness-e2e.XXXXXX")"
A_DIR="$WORK_DIR/engine-a"
B_DIR="$WORK_DIR/engine-b"
LOG_DIR="$WORK_DIR/logs"
mkdir -p "$A_DIR" "$B_DIR" "$LOG_DIR"
# wrangler dev, minus the Hyperdrive binding (see step 1).
EDGE_CONFIG="$ROOT/edge/.wrangler/e2e-smoke/wrangler.json"

EDGE_PID=""
A_PID=""
B_PID=""
STATUS=1

cleanup() {
  for pid in "$A_PID" "$B_PID"; do
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
    fi
  done
  # The edge runs in its own process group — kill the whole wrangler group
  # (npx → wrangler → workerd children).
  [[ -n "$EDGE_PID" ]] && kill -- -"$EDGE_PID" 2>/dev/null || true
  sleep 1
  for pid in "$A_PID" "$B_PID"; do
    [[ -n "$pid" ]] && kill -9 "$pid" 2>/dev/null || true
  done
  [[ -n "$EDGE_PID" ]] && kill -9 -- -"$EDGE_PID" 2>/dev/null || true
  if [[ "$STATUS" -ne 0 ]]; then
    echo "--- engine A log (tail) ---"; tail -n 40 "$LOG_DIR/engine-a.log" 2>/dev/null || true
    echo "--- engine B log (tail) ---"; tail -n 40 "$LOG_DIR/engine-b.log" 2>/dev/null || true
    echo "--- edge log (tail) ---"; tail -n 40 "$LOG_DIR/edge.log" 2>/dev/null || true
  fi
  if [[ "${HARNESS_E2E_KEEP_LOGS:-0}" != "1" ]]; then
    rm -rf "$WORK_DIR"
  else
    echo "logs and engine data kept in $WORK_DIR"
  fi
}
trap cleanup EXIT

wait_for() { # wait_for <description> <timeout_s> <command...>
  local what="$1" timeout="$2"; shift 2
  local waited=0
  until "$@" >/dev/null 2>&1; do
    sleep 1
    waited=$((waited + 1))
    if [[ "$waited" -ge "$timeout" ]]; then
      echo "FAIL: timed out waiting for $what" >&2
      exit 1
    fi
  done
}

# ── 1. Edge worker (wrangler dev, dev auth: bearer == user@org) ────────────────
if curl -sf -m 3 "$EDGE_URL/health" | grep -q '"auth":"dev"'; then
  echo "edge: reusing healthy dev-mode worker on :$EDGE_PORT"
else
  if [[ ! -d "$ROOT/edge/node_modules/wrangler" ]]; then
    echo "FAIL: edge dependencies are missing; run: (cd edge && npm ci)" >&2
    exit 1
  fi
  # wrangler refuses to start locally while wrangler.jsonc binds Hyperdrive
  # without a local Postgres. Dev auth keeps rooms in memory without it
  # (edge/src/room-actor.ts `roomStore`), so run a copy without the binding.
  mkdir -p "$(dirname "$EDGE_CONFIG")"
  python3 - "$ROOT/edge/wrangler.jsonc" "$EDGE_CONFIG" <<'PY'
import json, os, sys

src, dst = sys.argv[1:3]
text, out, i, in_string = open(src, encoding="utf-8").read(), [], 0, False
while i < len(text):  # drop // comments outside strings (JSONC -> JSON)
    c = text[i]
    if in_string:
        out.append(c)
        if c == "\\":
            out.append(text[i + 1])
            i += 2
            continue
        in_string = c != '"'
    elif c == '"':
        in_string = True
        out.append(c)
    elif text.startswith("//", i):
        newline = text.find("\n", i)
        i = len(text) if newline < 0 else newline
        continue
    else:
        out.append(c)
    i += 1
config = json.loads("".join(out))
config.pop("hyperdrive", None)
config.pop("$schema", None)
config["main"] = os.path.join(os.path.dirname(os.path.abspath(src)), config["main"])
with open(dst, "w", encoding="utf-8") as file:
    json.dump(config, file, indent=2)
PY
  echo "edge: starting wrangler dev on :$EDGE_PORT"
  # Monitor mode gives the background job its own process group on both macOS
  # and Linux, without depending on the Linux-only `setsid` utility.
  set -m
  bash -c "cd '$ROOT/edge' && exec npx wrangler dev --config '$EDGE_CONFIG' --port '$EDGE_PORT' --var AUTH_MODE:dev --persist-to '$WORK_DIR/edge-state'" \
    >"$LOG_DIR/edge.log" 2>&1 &
  EDGE_PID=$!
  set +m
  wait_for "edge /health" 90 curl -sf -m 3 "$EDGE_URL/health"
fi

# ── 2. Build the binaries (workspace target is warm in CI/dev) ─────────────────
echo "build: harness-engine + e2e_driver"
# Two invocations: a single one with `--example` builds ONLY the example
# (the target filter applies across every -p), silently skipping the engine
# bin — the smoke then dies on "No such file or directory". heavy-build.sh
# queues them behind any other build on this machine.
cd "$ROOT"
"$ROOT/scripts/heavy-build.sh" cargo build -q -p harness-engine --bin harness-engine
"$ROOT/scripts/heavy-build.sh" cargo build -q -p harness-rpc --example e2e_driver
TARGET_DIR="$("$ROOT/scripts/heavy-build.sh" cargo metadata --format-version 1 --no-deps | sed -n 's/.*"target_directory":"\([^"]*\)".*/\1/p')"
ENGINE="$TARGET_DIR/debug/harness-engine"
DRIVER="$TARGET_DIR/debug/examples/e2e_driver"

# ── 3. Two headless engines, one user, two devices ─────────────────────────────
start_engine() { # start_engine <data_dir> <ipc_port> <name> <log>
  mkdir -p "$1-home"
  HOME="$1-home" HARNESS_DATA_DIR="$1" HARNESS_IPC_PORT="$2" HARNESS_DEVICE_NAME="$3" \
    HARNESS_EDGE_URL="$EDGE_URL" HARNESS_EDGE_TOKEN="$TOKEN" HARNESS_ORG_ID="$ORG" \
    HARNESS_PROVIDER=mock HARNESS_AUTO_UPDATE=0 HARNESS_GRAFF_AUTO_UPDATE=0 HARNESS_CODEDB_AUTO_INSTALL=0 \
    HARNESS_NO_LOGIN_SHELL=1 RUST_LOG="${RUST_LOG:-info,loro_internal=warn,loro=warn}" \
    "$ENGINE" headless >"$4" 2>&1 &
}

start_engine "$A_DIR" "$A_PORT" "e2e-device-a" "$LOG_DIR/engine-a.log"; A_PID=$!
start_engine "$B_DIR" "$B_PORT" "e2e-device-b" "$LOG_DIR/engine-b.log"; B_PID=$!

# Each engine writes its IPC bearer token once it listens.
wait_for "engine A ipc :$A_PORT" 60 test -s "$A_DIR/ipc-token-$A_PORT"
wait_for "engine B ipc :$B_PORT" 60 test -s "$B_DIR/ipc-token-$B_PORT"
echo "engines: A pid=$A_PID ipc=:$A_PORT  B pid=$B_PID ipc=:$B_PORT"

# ── 4. Drive the cross-device flow through both IPCs ───────────────────────────
set +e
HARNESS_E2E_A_TOKEN="$(cat "$A_DIR/ipc-token-$A_PORT")" \
  HARNESS_E2E_B_TOKEN="$(cat "$B_DIR/ipc-token-$B_PORT")" \
  "$DRIVER" "$A_PORT" "$B_PORT"
STATUS=$?
set -e
exit "$STATUS"

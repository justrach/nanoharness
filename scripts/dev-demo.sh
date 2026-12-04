#!/usr/bin/env bash
# One-command demo: boots a seeded engine (`harness-engine headless`, mock agent)
# and opens the desktop app (`harness-nano`) on it, with no edge or account.
# Made for judging look & feel with real input — no edge, no auth needed.
#
#   scripts/dev-demo.sh            # build, seed demo data, open the app
#   scripts/dev-demo.sh --slow     # pace mock streams (~10s) to watch streaming
#   scripts/dev-demo.sh -- ARGS    # pass ARGS to harness-nano, e.g. an offscreen
#                                  # check: -- --nanoui-snapshot=/tmp/demo.png --nanoui-wait=3
#
# Everything (engine data, app settings, a stand-in HOME, the demo projects)
# lives under $HARNESS_DEMO_DIR (default /tmp/harness-demo); re-runs reuse it.
# The engine listens on $HARNESS_DEMO_IPC_PORT (default 27921) and stops when
# the app quits or on Ctrl-C.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
command -v cargo >/dev/null 2>&1 || PATH="$HOME/.cargo/bin:$PATH"

DEMO_DIR="${HARNESS_DEMO_DIR:-/tmp/harness-demo}"
DAEMON_DIR="$DEMO_DIR/daemon"
UI_DIR="$DEMO_DIR/ui"
DEMO_HOME="$DEMO_DIR/home"
IPC="${HARNESS_DEMO_IPC_PORT:-27921}"
DELAY=""
if [[ "${1:-}" == "--slow" ]]; then DELAY=350; shift; fi
if [[ "${1:-}" == "--" ]]; then shift; fi

if (exec 3<>"/dev/tcp/127.0.0.1/$IPC") 2>/dev/null; then
  echo "▸ something already listens on :$IPC; set HARNESS_DEMO_IPC_PORT to a free port" >&2
  exit 1
fi

echo "▸ building (first run takes a few minutes)…"
"$ROOT/scripts/heavy-build.sh" cargo build -q -p harness-engine --bin harness-engine
"$ROOT/scripts/heavy-build.sh" cargo build -q -p harness-rpc --example rpc_probe
(cd "$ROOT/apps/nano" && "$ROOT/scripts/heavy-build.sh" zig build)
TARGET_DIR="$("$ROOT/scripts/heavy-build.sh" cargo metadata --format-version 1 --no-deps | sed -n 's/.*"target_directory":"\([^"]*\)".*/\1/p')"
ENGINE="$TARGET_DIR/debug/harness-engine"
PROBE="$TARGET_DIR/debug/examples/rpc_probe"
NANO="$ROOT/apps/nano/zig-out/bin/harness-nano"

# Isolated: no edge or account, no auto-updates, no login shell, a stand-in HOME.
DEMO_ENV=(HOME="$DEMO_HOME" HARNESS_IPC_PORT="$IPC" HARNESS_EDGE_URL=http://127.0.0.1:9
  HARNESS_CODEGRAFF_CLIENT_ID= HARNESS_AUTO_UPDATE=0 HARNESS_GRAFF_AUTO_UPDATE=0
  HARNESS_CODEDB_AUTO_INSTALL=0 HARNESS_NO_LOGIN_SHELL=1 RUST_LOG=warn)

echo "▸ starting engine on :$IPC"
mkdir -p "$DAEMON_DIR" "$UI_DIR" "$DEMO_HOME"
TOKEN_FILE="$DAEMON_DIR/ipc-token-$IPC"
rm -f "$TOKEN_FILE"
env "${DEMO_ENV[@]}" HARNESS_DATA_DIR="$DAEMON_DIR" HARNESS_PROVIDER=mock \
  ${DELAY:+HARNESS_MOCK_DELAY_MS=$DELAY} "$ENGINE" headless &
DAEMON_PID=$!
trap 'kill $DAEMON_PID 2>/dev/null || true' EXIT
# The engine writes its IPC bearer token once it listens.
for _ in $(seq 1 240); do
  [[ -s "$TOKEN_FILE" ]] && break
  kill -0 "$DAEMON_PID" 2>/dev/null || { echo "▸ the engine exited before listening" >&2; exit 1; }
  sleep 0.25
done
[[ -s "$TOKEN_FILE" ]] || { echo "▸ the engine did not listen on :$IPC within 60s" >&2; exit 1; }
IPC_TOKEN="$(cat "$TOKEN_FILE")"

probe() { HARNESS_IPC_TOKEN="$IPC_TOKEN" "$PROBE" "ws://127.0.0.1:$IPC" "$@"; }

if [[ ! -f "$DAEMON_DIR/.demo-seeded" ]]; then
  echo "▸ seeding demo chats"
  DEV=$(probe LocalDevice '{}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["deviceId"])')
  # One space per demo folder, created up-front (chats join by space id).
  for project in harness soccertcg aether; do
    sid=$(uuidgen | tr 'A-Z' 'a-z')
    mkdir -p "$DEMO_DIR/projects/$project"
    probe Mutate "{\"op\":\"createSpace\",\"spaceId\":\"$sid\",\"deviceId\":\"$DEV\",\"path\":\"$DEMO_DIR/projects/$project\"}" >/dev/null
    printf -v "SPACE_$project" '%s' "$sid"
  done
  seed() { # title project branch age_hours run
    local id; id=$(uuidgen | tr 'A-Z' 'a-z')
    local space_var="SPACE_$2"
    local sid="${!space_var}"
    probe Mutate "{\"op\":\"createChat\",\"chatId\":\"$id\",\"spaceId\":\"$sid\",\"config\":{\"harness\":\"mock\",\"model\":\"fable-5\",\"reasoning\":null,\"sandbox\":\"workspace-write\"}}" >/dev/null
    probe Mutate "{\"op\":\"renameChat\",\"chatId\":\"$id\",\"title\":\"$1\"}" >/dev/null
    probe Mutate "{\"op\":\"setChatBranch\",\"chatId\":\"$id\",\"branch\":\"$3\"}" >/dev/null
    if [[ "$5" == run ]]; then
      probe QueueCommand "{\"chatId\":\"$id\",\"command\":{\"kind\":\"run\",\"messageId\":\"$(uuidgen)\",\"request\":{\"prompt\":\"Walk me through the streaming pipeline\",\"model\":null,\"reasoning\":null,\"modelOptions\":{},\"cwd\":\"$DEMO_DIR/projects/$2\",\"sandbox\":\"workspace-write\",\"autoApprove\":true,\"resume\":null}}}" >/dev/null
      sleep 1
    fi
    probe Mutate "{\"op\":\"setChatActivity\",\"chatId\":\"$id\",\"lastMessageAt\":$(( ($(date +%s) - $4*3600) * 1000 ))}" >/dev/null
  }
  seed "Native Harness Rust Rewrite"    harness harness/main                 0  run
  seed "Rebalance Player Stats Caps"  soccertcg    harness/rebalance-player-stat-caps  2  run
  seed "Craft Premium TCG Experience" soccertcg    harness/craft-premium-tcg-exp       26 skip
  seed "Initial Context Exploration"  harness        harness/initial-context-exploration 14 skip
  seed "Soccer TCG Repo Creation"     aether       aether/main                       48 skip
  touch "$DAEMON_DIR/.demo-seeded"
fi
# Settings already on file: the app opens on the seeded chats, not first-run setup.
[[ -f "$UI_DIR/nano-ui-settings.json" ]] ||
  echo '{"notificationsEnabled":false,"sharePerformanceStats":false}' >"$UI_DIR/nano-ui-settings.json"

echo "▸ opening harness-nano (composer is live — type into it; --slow shows streaming)"
# HARNESS_NANO_NO_ENGINE_START: attach to the demo engine, never start another.
env "${DEMO_ENV[@]}" HARNESS_DATA_DIR="$UI_DIR" HARNESS_IPC_TOKEN="$IPC_TOKEN" \
  HARNESS_NANO_HARNESS=mock HARNESS_NANO_NO_ENGINE_START=1 "$NANO" "$@"

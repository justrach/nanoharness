#!/usr/bin/env bash
# Boot an iOS simulator and return once SpringBoard has stayed up, so xcodebuild
# launches the test host into a settled simulator instead of cold-booting one.
#
# Why: when xcodebuild has to boot the simulator itself, it launches the test host
# a few seconds after SpringBoard starts. SpringBoard on a fresh boot sometimes
# crashes 6-8 s in ("BUG IN CLIENT OF RUNNINGBOARD: Dealloc called before
# invalidate"), and the SpringBoard that replaces it never gives the already
# running host a window scene, so every test that needs one fails. xcodebuild
# also shuts down a simulator it booted when its tests end, so each xcodebuild
# step would cold-boot again. Booting here first avoids both.
#
# Usage: scripts/ios-sim-ready.sh <simulator udid> [seconds SpringBoard must stay up]

set -euo pipefail

UDID="${1:?usage: $0 <simulator udid> [settle seconds]}"
SETTLE="${2:-15}"

springboard_pid() {
  { xcrun simctl spawn "$UDID" launchctl list 2>/dev/null || true; } |
    awk '$3 == "com.apple.SpringBoard" && $1 != "-" { print $1 }'
}

xcrun simctl boot "$UDID" 2>/dev/null || true # already booted is fine
xcrun simctl bootstatus "$UDID" -b >/dev/null

# SpringBoard must be up and stay the same process for SETTLE seconds. A
# restart inside the window starts the wait again; give up after a few tries.
for attempt in 1 2 3 4; do
  before="$(springboard_pid)"
  sleep "$SETTLE"
  after="$(springboard_pid)"
  if [ -n "$before" ] && [ "$before" = "$after" ]; then
    echo "simulator $UDID ready: SpringBoard pid $after stayed up ${SETTLE}s"
    exit 0
  fi
  echo "SpringBoard changed during settle (${before:-none} -> ${after:-none}), attempt $attempt; waiting again"
  xcrun simctl bootstatus "$UDID" -b >/dev/null
done
echo "SpringBoard on $UDID did not stay up" >&2
exit 1

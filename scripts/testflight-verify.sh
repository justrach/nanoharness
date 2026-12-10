#!/usr/bin/env bash
# Unsigned TestFlight gate, identical on local and hosted Xcode runners.
set -euo pipefail
cd "$(dirname "$0")/../apps/ios"
if [ -d /Applications/Xcode_27.1.app ]; then
  sudo xcode-select -s /Applications/Xcode_27.1.app
fi
xcodebuild -version
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
echo "iOS SDK $sdk"
case "$sdk" in
  2[7-9].[1-9]*|2[8-9].*|[3-9][0-9].*) ;;
  *) echo "::error::iOS SDK $sdk predates iPhone Duo (27.1)"; exit 1 ;;
esac

common=(-project Harness.xcodeproj -scheme Harness -derivedDataPath "$RUNNER_TEMP/DerivedData"
        -IDEPackageSupportDisableManifestSandbox=YES -IDEPackageSupportDisablePluginExecutionSandbox=YES
        SWIFTC_DISABLE_SANDBOX=YES CODE_SIGNING_ALLOWED=NO)
../../scripts/heavy-build.sh xcodebuild "${common[@]}" \
  -destination 'generic/platform=iOS Simulator' build-for-testing

simulator_id="$(xcrun simctl list devices available --json | python3 -c 'import json,sys; d=json.load(sys.stdin); print(next(v["udid"] for runtime,group in d["devices"].items() if "iOS" in runtime for v in group if v["name"].startswith("iPhone")))')"
../../scripts/heavy-build.sh xcodebuild "${common[@]}" \
  -destination "platform=iOS Simulator,id=$simulator_id" \
  -only-testing:HarnessTests/ParityTests \
  -only-testing:HarnessTests/PerfMonitorTests \
  -only-testing:HarnessTests/PerfResourcesTests \
  -only-testing:HarnessTests/PerfOTLPTests \
  -only-testing:HarnessTests/PerfFramesTests \
  -only-testing:HarnessTests/LivePerfTests \
  -only-testing:HarnessTests/TranscriptScrollMatrixTests \
  -only-testing:HarnessTests/BrandMarkTests test

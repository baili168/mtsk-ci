#!/usr/bin/env bash
# Build once for testing, then run without rebuilding. Keeping the xctestrun
# products makes retries and repeated local runs cheap on the Intel runner.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MODE="${1:-tests}"
if [[ ! -f mtsk.xcodeproj/project.pbxproj ]]; then
  echo "run this script from the mtsk repository root" >&2
  exit 2
fi
case "$MODE" in
  unit)
    SCOPE=(-only-testing:mtskTests)
    ;;
  search)
    SCOPE=(-only-testing:mtskTests/SearchCompletionStateTests -only-testing:mtskUITests/SearchDetailFlowSmokeTests)
    ;;
  live)
    # Keep the live network path to one deterministic test class; overriding
    # the target lets the video test owner name it without editing this script.
    SCOPE=(-only-testing:"${MTSK_LIVE_TEST_TARGET:-mtskTests/Y5VideoLiveTests}")
    ;;
  tests|ui|all)
    SCOPE=(-only-testing:mtskTests -only-testing:mtskUITests)
    ;;
  *)
    echo "usage: $0 [unit|tests|search|live]" >&2
    exit 2
    ;;
esac

mkdir -p build
# Keep TestDerivedData on a reused runner: build-for-testing refreshes it and
# the xctestrun lets a retry skip compilation entirely.
rm -rf build/build-for-testing.log build/import.log build/import.xcresult

RUNTIME="${MTSK_SIM_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-26-2}"
DEVICE_NAME="${MTSK_SIM_DEVICE:-iPhone 17}"
xcrun simctl list runtimes > build/simulator-environment.log
xcodebuild -version >> build/simulator-environment.log
SIMULATOR="$(xcrun simctl list devices available -j \
  | jq -er --arg runtime "$RUNTIME" --arg name "$DEVICE_NAME" \
    '.devices[$runtime][] | select(.name == $name) | .udid' | head -n 1)"
printf 'Runtime=%s Device=%s UDID=%s\n' "$RUNTIME" "$DEVICE_NAME" "$SIMULATOR" | tee -a build/simulator-environment.log
xcrun simctl bootstatus "$SIMULATOR" -b

COMMON=(
  -project mtsk.xcodeproj
  -scheme mtsk-FeedbackAudit
  -configuration SelfSigned
  -destination "platform=iOS Simulator,id=$SIMULATOR"
  -parallel-testing-enabled NO
  -onlyUsePackageVersionsFromResolvedFile
  "${SCOPE[@]}"
  ONLY_ACTIVE_ARCH=YES
  DEVELOPMENT_TEAM=
)

xcodebuild build-for-testing "${COMMON[@]}" \
  -derivedDataPath build/TestDerivedData \
  2>&1 | tee build/build-for-testing.log

XCTESTRUN="$(find build/TestDerivedData/Build/Products -name '*.xctestrun' | head -n 1)"
if [[ -z "$XCTESTRUN" ]]; then
  echo "build-for-testing produced no .xctestrun" >&2
  exit 1
fi

# Pass the opt-in flag explicitly into the test runner; shell environment alone
# is not guaranteed to be inherited by the XCTest-hosted app.
set_live_flag() {
  python3 - "$XCTESTRUN" "$1" <<'PY'
import plistlib, sys
path, enabled = sys.argv[1:]
with open(path, 'rb') as file:
    run = plistlib.load(file)
run.setdefault('EnvironmentVariables', {})['MTSK_LIVE_VIDEO_SOURCE'] = enabled
for config in run.get('TestConfigurations', []):
    config.setdefault('EnvironmentVariables', {})['MTSK_LIVE_VIDEO_SOURCE'] = enabled
    for target in config.get('TestTargets', []):
        for field in ('EnvironmentVariables', 'TestingEnvironmentVariables'):
            env = target.setdefault(field, {})
            env['MTSK_LIVE_VIDEO_SOURCE'] = enabled
            env['SIMCTL_CHILD_MTSK_LIVE_VIDEO_SOURCE'] = enabled
with open(path, 'wb') as file:
    plistlib.dump(run, file)
PY
}
if [[ "$MODE" == "live" ]]; then set_live_flag 1; else set_live_flag 0; fi

RETRY_ARGS=(-retry-tests-on-failure -test-iterations 2)
if [[ "$MODE" == "search" ]]; then
  # Search regressions must report a first-attempt failure instead of hiding it
  # behind XCTest's automatic retry. Keep one explicit iteration so Bash 3.2's
  # nounset mode does not reject expanding an empty array.
  RETRY_ARGS=(-test-iterations 1)
fi

xcodebuild test-without-building \
  -xctestrun "$XCTESTRUN" \
  -destination "platform=iOS Simulator,id=$SIMULATOR" \
  "${SCOPE[@]}" \
  -parallel-testing-enabled NO \
  "${RETRY_ARGS[@]}" \
  -resultBundlePath build/import.xcresult \
  ONLY_ACTIVE_ARCH=YES \
  DEVELOPMENT_TEAM= \
  2>&1 | tee build/import.log

# Real-network verification of the user-provided Y5 source. This runs in the
# same job after the deterministic suite, reusing the xctestrun built above so
# it does not need another 40-minute simulator compile. It is opt-in, because
# public CI must not fail when the external video site is unreachable.
if [[ ( "$MODE" == "tests" || "$MODE" == "all" ) && "${MTSK_RUN_LIVE_VIDEO:-0}" == "1" ]]; then
  set_live_flag 1
  # simctl-launched app processes inherit launchctl's environment. Set both the
  # plain and SIMCTL_CHILD_ names because Xcode versions differ in forwarding.
  xcrun simctl spawn "$SIMULATOR" launchctl setenv MTSK_LIVE_VIDEO_SOURCE 1
  xcrun simctl spawn "$SIMULATOR" launchctl setenv SIMCTL_CHILD_MTSK_LIVE_VIDEO_SOURCE 1
  MTSK_LIVE_VIDEO_SOURCE=1 SIMCTL_CHILD_MTSK_LIVE_VIDEO_SOURCE=1 xcodebuild test-without-building \
    -xctestrun "$XCTESTRUN" \
    -destination "platform=iOS Simulator,id=$SIMULATOR" \
    -only-testing:mtskTests/Y5VideoLiveTests/testY5VideoCatalogResolveAndAVPlayerReady \
    -parallel-testing-enabled NO \
    -resultBundlePath build/video-live.xcresult \
    ONLY_ACTIVE_ARCH=YES \
    DEVELOPMENT_TEAM= \
    2>&1 | tee build/video-live.log
fi
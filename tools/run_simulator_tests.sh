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
  diagnostics|tests|all)
    # Pin a public mixed-format subscription in the test target only. Never use
    # a personal backup, ship the fixture in the app, or evaluate source scripts.
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
      fixture="mtskTests/Build38PublicFeed.json"
      [[ ! -e "$fixture" ]] || exit 1
      curl -fsSL --max-time 30 --retry 2 'https://raw.githubusercontent.com/baili168/mtsk-open-source/96bdf5e62b3ddd62062cdfda65647938134856e7/subscription.json' -o "$fixture"
      echo "6ee51b7dba7f701bfd2b68eab7dccaffc523bcbb64f60ef7f055860507747fb0  $fixture" | shasum -a 256 -c -
    fi
    ;;
esac
case "$MODE" in
  unit)
    SCOPE=(-only-testing:mtskTests)
    ;;
  diagnostics)
    SCOPE=(-only-testing:mtskTests/DiagnosticExportTests -only-testing:mtskUITests/AboutDiagnosticsUITests
           -only-testing:mtskTests/PortableRestoreTests -only-testing:mtskTests/LocalBackupArchiveTests
           -only-testing:mtskTests/BackupIdentityTests -only-testing:mtskTests/StrictSourceBackupTests
           -only-testing:mtskUITests/BackupPickerSmokeTests
           -only-testing:mtskTests/ChapterBodyTitleTests -only-testing:mtskTests/ThemeLoginStatusTests
           -only-testing:mtskTests/BookshelfEarlyAddTests -only-testing:mtskTests/ChapterCatalogOrderTests
           -only-testing:mtskUITests/ReaderListeningDismissalUITests -only-testing:mtskUITests/DiscoverEarlyAddCatalogUITests
           -only-testing:mtskTests/ReaderRapidTurnTests -only-testing:mtskTests/ReaderZoneTapTests -only-testing:mtskUITests/ReaderRapidTapUITests
           -only-testing:mtskTests/ReaderPageTurnPolicyTests
           -only-testing:mtskTests/ReaderIssueCatalogTests -only-testing:mtskUITests/ReaderIssueCatalogUITests
           -only-testing:mtskTests/ReaderSourceSwitchTests -only-testing:mtskUITests/ReaderSourceSwitchUITests
           -only-testing:mtskTests/ReaderSourceCompatibilityTests -only-testing:mtskUITests/CatalogShareImportUITests
           -only-testing:mtskTests/SourceSubscriptionTests -only-testing:mtskTests/SourceBatchImportTests
           -only-testing:mtskTests/SourceMutationIsolationTests -only-testing:mtskTests/FeedBindingTests
           -only-testing:mtskTests/FeedUpdateTests -only-testing:mtskUITests/SourceFeedsUITests
           -only-testing:mtskUITests/SourceImportSmokeTests -only-testing:mtskUITests/SourceDetailNavigationUITests
           -only-testing:mtskUITests/HomeShareJSONUITests -only-testing:mtskUITests/ExternalDocumentShareUITests
           -only-testing:mtskTests/VideoPlaybackTests -only-testing:mtskTests/MediaDetailCatalogTests
           -only-testing:mtskUITests/VideoCatalogUITests)
    ;;
  search)
    UNIT_SCOPE=(-only-testing:mtskTests/SearchCompletionStateTests
                -only-testing:mtskTests/ChapterBodyTitleTests
                -only-testing:mtskTests/SourceSubscriptionTests
                -only-testing:mtskTests/SourceBatchImportTests)
    UI_SCOPE=(-only-testing:mtskUITests/SearchDetailFlowSmokeTests
              -only-testing:mtskUITests/SourceDetailNavigationUITests
              -only-testing:mtskUITests/SourceImportSmokeTests)
    UI_SCOPE+=(-only-testing:mtskUITests/SourceFeedsUITests)
    HOSTED_SCOPE=-only-testing:mtskTests/HostedSearchTests
    SCOPE=("${UNIT_SCOPE[@]}" "${UI_SCOPE[@]}" "$HOSTED_SCOPE")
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
    echo "usage: $0 [unit|tests|search|diagnostics|live]" >&2
    exit 2
    ;;
esac

mkdir -p build
# Keep TestDerivedData on a reused runner: build-for-testing refreshes it and
# the xctestrun lets a retry skip compilation entirely.
if [[ "$MODE" == search && "${MTSK_REUSE_SEARCH_BUILD:-0}" == 1 ]]; then
  grep -Fq '** TEST BUILD SUCCEEDED **' build/build-for-testing.log || exit 1
  : > build/import.log
else
  rm -rf build/build-for-testing.log build/import.log build/import.xcresult
fi

RUNTIME="${MTSK_SIM_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-16-2}"
DEVICE_NAME="${MTSK_SIM_DEVICE:-iPhone 14}"
EXPECTED_ID="${IOS16_UDID:-}"
if [[ "$MODE" == search && "${MTSK_REUSE_SEARCH_BUILD:-0}" == 1 ]]; then
  EXPECTED_ID=''
elif [[ "$RUNTIME" != com.apple.CoreSimulator.SimRuntime.iOS-16-2 ]]; then
  echo 'iOS 16.2 is required. A newer simulator may only supplement the original run.' >&2
  exit 2
fi
xcrun simctl list runtimes > build/simulator-environment.log
xcodebuild -version >> build/simulator-environment.log
SIMULATOR="$(xcrun simctl list devices available -j \
  | jq -r --arg runtime "$RUNTIME" --arg name "$DEVICE_NAME" --arg id "$EXPECTED_ID" \
    'first(.devices[$runtime][]? | select(.name == $name and ($id == "" or .udid == $id)) | .udid) // empty')"
if [[ -z "$SIMULATOR" ]]; then
  echo "Required simulator missing: $RUNTIME / $DEVICE_NAME" >&2
  exit 1
fi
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

if [[ "$MODE" != search || "${MTSK_REUSE_SEARCH_BUILD:-0}" != 1 ]]; then
  xcodebuild build-for-testing "${COMMON[@]}" \
    -derivedDataPath build/TestDerivedData \
    2>&1 | tee build/build-for-testing.log
fi

XCTESTRUN="$(find build/TestDerivedData/Build/Products -name 'mtsk-FeedbackAudit_*.xctestrun' | head -n 1)"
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

reboot_simulator() {
  local reason="$1"
  {
    printf '\n=== Reboot simulator: %s ===\n' "$reason"
    xcrun simctl shutdown "$SIMULATOR"
    xcrun simctl bootstatus "$SIMULATOR" -b
  } 2>&1 | tee -a build/simulator-environment.log
}

run_tests_without_building() {
  local result_bundle="$1"
  local test_log="$2"
  shift 2
  xcodebuild test-without-building \
    -xctestrun "$XCTESTRUN" \
    -destination "platform=iOS Simulator,id=$SIMULATOR" \
    "$@" \
    -parallel-testing-enabled NO \
    -resultBundlePath "$result_bundle" \
    ONLY_ACTIVE_ARCH=YES \
    DEVELOPMENT_TEAM= \
    2>&1 | tee -a "$test_log"
}

# On CI, capture the simulator app during a prolonged stall after tapping a
# result. This diagnostic never launches the runner or changes test outcomes.
sample_search_stalls() {
  local previous='' tap log=build/import.log pid count=0
  while (( count < 6 )); do
    sleep 5
    tap=$(awk '/Tap "search.result\.|Hosted selection / { line=NR } /detail.back.button|Hosted completed detail visible|Test Case / { line=0 } END { print line+0 }' "$log")
    if [[ "$tap" != 0 && "$tap" != "$previous" ]] && (( $(date +%s) - $(stat -f %m "$log") >= 8 )); then
      pid=$(pgrep -f '/mtsk.app/mtsk( |$)' | head -n 1) || continue
      previous=$tap
      count=$((count + 1))
      mkdir -p "$result_dir/search-samples"
      sample "$pid" 2 10 -file "$result_dir/search-samples/tap-$tap.txt" || true
    fi
  done
}

if [[ "$MODE" == "search" || "$MODE" == "tests" || "$MODE" == "all" ]]; then
  # A reused workspace may already have result bundles. xcodebuild requires
  # fresh paths, so retain prior attempts under their own directories.
  if [[ "${MTSK_REUSE_SEARCH_BUILD:-0}" == 1 ]]; then
    mkdir -p build/modern-search
    result_dir=$(mktemp -d build/modern-search/search-results.XXXXXX)
  else
    result_dir=$(mktemp -d build/search-results.XXXXXX)
  fi

  # The iOS 16 runner can become stale during the long first compilation.
  # Reboot before exercising the state tests, then isolate UI runner startup.
  reboot_simulator "after build-for-testing, before state tests"
  unit_status=0
  if [[ "$MODE" == search ]]; then
    run_tests_without_building "$result_dir/state.xcresult" build/import.log "${UNIT_SCOPE[@]}" || unit_status=$?
  else
    UI_SCOPE+=(-only-testing:mtskUITests/SourceFeedsUITests)
    HOSTED_SCOPE=-only-testing:mtskTests/HostedSearchTests
    run_tests_without_building "$result_dir/state.xcresult" build/import.log -only-testing:mtskTests \
      -skip-testing:mtskTests/HostedSearchTests || unit_status=$?
  fi

  # Only the hosted target receives these arguments. XCUITest launches its own fixtures.
  python3 - "$XCTESTRUN" <<'PY'
import plistlib, sys
from pathlib import Path
path = Path(sys.argv[1])
plan = plistlib.loads(path.read_bytes())
targets = [target for cfg in plan.get('TestConfigurations', []) for target in cfg['TestTargets']]
if not targets:
    targets = [plan['mtskTests']]
for target in targets:
    if target.get('IsUITestBundle'):
        continue
    args = target.setdefault('CommandLineArguments', [])
    for arg in ['-ui-test-reading-fixture', '-ui-test-search-multi-source-finish', '-ui-test-search-manual-pagination']:
        if arg not in args:
            args.append(arg)
# __TESTROOT__ is relative to this file.
path.with_name('hosted.xctestrun').write_bytes(plistlib.dumps(plan))
PY
  original_plan="$XCTESTRUN"
  XCTESTRUN="$(dirname "$original_plan")/hosted.xctestrun"
  if [[ "$MODE" == search && "${GITHUB_ACTIONS:-}" == true ]]; then
    sample_search_stalls &
    sampler_pid=$!
    trap 'kill "$sampler_pid" 2>/dev/null || true' EXIT
  fi
  hosted_status=0
  run_tests_without_building "$result_dir/hosted.xcresult" build/import.log "$HOSTED_SCOPE" -test-timeouts-enabled YES -default-test-execution-time-allowance 120 || hosted_status=$?
  grep -Fq "Test Case '-[mtskTests.HostedSearchTests testStreamFinishResubmitAndNavigateAcrossPages]' passed" build/import.log || hosted_status=65
  XCTESTRUN="$original_plan"
  if [[ "$MODE" != search ]]; then
    bash tools/ShareSender/install.sh "$SIMULATOR"
    ui_status=0
    run_tests_without_building build/import.xcresult build/import.log -only-testing:mtskUITests \
      -retry-tests-on-failure -test-iterations 2 || ui_status=$?
    if [[ $unit_status != 0 || $hosted_status != 0 || $ui_status != 0 ]]; then exit 65; fi
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
      grep -Eq 'testPublicFeedOnRestoredLibraryKeepsEnabledRowsAndRespectsNewDefaults.*passed' build/import.log || exit 65
    fi
    for suite in ExternalDocumentShareUITests ReaderIssueCatalogUITests ReaderIssueCatalogTests SourceFeedsUITests SourceDetailNavigationUITests; do
      grep -Fq "Test Suite '$suite' passed" build/import.log || { echo "Missing passing suite: $suite" >&2; exit 65; }
    done
  else
  open -a Simulator --args -CurrentDeviceUDID "$SIMULATOR" || echo 'Simulator.app unavailable, continuing headless'
  xcrun simctl bootstatus "$SIMULATOR" -b
  xcrun simctl io "$SIMULATOR" screenshot "$result_dir/before-ui.png" || echo 'Screenshot unavailable'
  for attempt in 1 2; do
    printf '\n=== Search UI attempt %s ===\n' "$attempt" | tee -a build/import.log
    ui_log="$result_dir/ui-$attempt.log"
    if run_tests_without_building "$result_dir/ui-$attempt.xcresult" "$ui_log" "${UI_SCOPE[@]}" | tee -a build/import.log; then
      break
    else
      status=$?
    fi
    # Retry only a pre-test connection failure. Preserve every result bundle.
    if [[ $attempt == 2 || $status != 65 ]] ||
       ! grep -Eq 'mtskUITests-Runner .*The test runner hung before establishing connection\.' "$ui_log" ||
       grep -Ei 'Test Case |Test Suite .SearchDetailFlowSmokeTests|XCTAssert|crash|event loop idle|signal [0-9]+' "$ui_log"; then
      exit "$status"
    fi
    reboot_simulator "before the single UI runner startup retry"
  done
  if [[ $unit_status != 0 ]]; then exit "$unit_status"; fi
  if [[ $hosted_status != 0 ]]; then exit "$hosted_status"; fi
  for suite in "${UNIT_SCOPE[@]}" "${UI_SCOPE[@]}"; do
    grep -Fq "Test Suite '${suite##*/}' passed" build/import.log || { echo "Missing passing suite: $suite" >&2; exit 65; }
  done
  fi
elif [[ "$MODE" == diagnostics ]]; then
  reboot_simulator "after build-for-testing, before diagnostics"
  bash tools/ShareSender/install.sh "$SIMULATOR"
  run_tests_without_building build/import.xcresult build/import.log "${SCOPE[@]}"
  if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    grep -Eq 'testPublicFeedOnRestoredLibraryKeepsEnabledRowsAndRespectsNewDefaults.*passed' build/import.log || exit 65
  fi
  for suite in "${SCOPE[@]}"; do
    grep -Fq "Test Suite '${suite##*/}' passed" build/import.log || { echo "Missing passing suite: $suite" >&2; exit 65; }
  done
else
  if [[ "$MODE" == ui ]]; then
    reboot_simulator "after build-for-testing, before all suites"
    bash tools/ShareSender/install.sh "$SIMULATOR"
  fi
  run_tests_without_building build/import.xcresult build/import.log "${SCOPE[@]}" \
    -retry-tests-on-failure -test-iterations 2
fi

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

#!/usr/bin/env bash
set -euo pipefail
mkdir -p build
exec > >(tee build/ios16-install.log) 2>&1
run_with_timeout() {
  local seconds="$1"; shift
  "$@" & local pid=$!
  local deadline=$((SECONDS + seconds))
  while kill -0 "$pid" 2>/dev/null; do
    if (( SECONDS >= deadline )); then
      echo "Timed out after ${seconds}s: $*" >&2
      kill -TERM "$pid" 2>/dev/null || true
      sleep 2
      kill -KILL "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      return 124
    fi
    sleep 1
  done
  wait "$pid"
}
runtime=com.apple.CoreSimulator.SimRuntime.iOS-16-2
name='MTSK, iPhone 14'
echo "Xcode:"
xcodebuild -version
echo "Available runtimes before setup:"
xcrun simctl list runtimes -j | jq -r '.runtimes[] | [.identifier, .isAvailable, .platform] | @tsv' || true
if ! xcrun simctl list runtimes -j | jq -e --arg id "$runtime" 'any(.runtimes[]; .identifier == $id and .isAvailable)' >/dev/null; then
  echo "iOS 16.2 runtime is missing; running first-launch setup with a deadline"
  run_with_timeout 120 sudo xcodebuild -runFirstLaunch || { echo "xcodebuild -runFirstLaunch failed or timed out" >&2; exit 41; }
fi
if ! xcrun simctl list runtimes -j | jq -e --arg id "$runtime" 'any(.runtimes[]; .identifier == $id and .isAvailable)' >/dev/null; then
  echo "Downloading iOS 16.2 runtime with a 180-second deadline"
  if ! run_with_timeout 180 xcodebuild -downloadPlatform iOS -buildVersion 16.2; then
    echo "iOS 16.2 runtime download failed or timed out" >&2
    xcrun simctl list runtimes -j || true
    exit 42
  fi
fi
if ! xcrun simctl list runtimes -j | jq -e --arg id "$runtime" 'any(.runtimes[]; .identifier == $id and .isAvailable)' >/dev/null; then
  echo "iOS 16.2 runtime is still unavailable after setup/download" >&2
  xcrun simctl list runtimes -j || true
  exit 43
fi
device=$(run_with_timeout 60 xcrun simctl create "$name" com.apple.CoreSimulator.SimDeviceType.iPhone-14 "$runtime")
if [[ -z "$device" ]]; then echo "simctl create returned an empty device UDID" >&2; exit 44; fi
{
  echo "MTSK_SIM_RUNTIME=$runtime"
  echo "MTSK_SIM_DEVICE=$name"
  echo "IOS16_UDID=$device"
} >> "$GITHUB_ENV"
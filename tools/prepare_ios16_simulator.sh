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
list_runtimes() {
  local json
  if ! json=$(run_with_timeout 30 xcrun simctl list runtimes -j); then
    echo "xcrun simctl list runtimes timed out or failed" >&2
    exit 45
  fi
  printf '%s\n' "$json" | tee build/simctl-runtimes.json
}
has_runtime() {
  jq -e --arg id "$1" 'any(.runtimes[]; .identifier == $id and .isAvailable)' build/simctl-runtimes.json >/dev/null
}
runtime=com.apple.CoreSimulator.SimRuntime.iOS-16-2
name='MTSK, iPhone 14'
echo "Xcode:"
xcodebuild -version
echo "Available runtimes before setup:"
list_runtimes
if ! has_runtime "$runtime"; then
  echo "iOS 16.2 runtime is missing; running first-launch setup with a deadline"
  run_with_timeout 120 sudo xcodebuild -runFirstLaunch || { echo "xcodebuild -runFirstLaunch failed or timed out" >&2; exit 41; }
  list_runtimes
fi
if ! has_runtime "$runtime"; then
  echo "Downloading iOS 16.2 runtime with a 180-second deadline"
  if ! run_with_timeout 180 xcodebuild -downloadPlatform iOS -buildVersion 16.2; then
    echo "iOS 16.2 runtime download failed or timed out" >&2
    list_runtimes || true
    exit 42
  fi
  list_runtimes
fi
if ! has_runtime "$runtime"; then
  echo "iOS 16.2 runtime is still unavailable after setup/download" >&2
  list_runtimes || true
  exit 43
fi
device=$(run_with_timeout 60 xcrun simctl create "$name" com.apple.CoreSimulator.SimDeviceType.iPhone-14 "$runtime")
if [[ -z "$device" ]]; then echo "simctl create returned an empty device UDID" >&2; exit 44; fi
{
  echo "MTSK_SIM_RUNTIME=$runtime"
  echo "MTSK_SIM_DEVICE=$name"
  echo "IOS16_UDID=$device"
} >> "$GITHUB_ENV"
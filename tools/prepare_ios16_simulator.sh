#!/usr/bin/env bash
# Shared setup for all iOS test jobs, including the Build32 comparison.
set -euo pipefail
mkdir -p build
exec > >(tee build/ios16-install.log) 2>&1
runtime=com.apple.CoreSimulator.SimRuntime.iOS-16-2
name='MTSK iPhone 14'
sudo xcodebuild -runFirstLaunch
if ! xcrun simctl list runtimes -j | jq -e --arg id "$runtime" 'any(.runtimes[]; .identifier == $id and .isAvailable)' >/dev/null; then
  xcodebuild -downloadPlatform iOS -buildVersion 16.2
fi
device=$(xcrun simctl create "$name" com.apple.CoreSimulator.SimDeviceType.iPhone-14 "$runtime")
{
  echo "MTSK_SIM_RUNTIME=$runtime"
  echo "MTSK_SIM_DEVICE=$name"
  echo "IOS16_UDID=$device"
} >> "$GITHUB_ENV"

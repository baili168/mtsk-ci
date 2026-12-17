#!/usr/bin/env bash
# Called only by the simulator test runner. No target or fixture is added to the IPA.
set -euo pipefail
device="${1:?Usage: bash tools/ShareSender/install.sh SIMULATOR_UDID}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
arch="$(uname -m)"
case "$arch" in
  arm64|x86_64) ;;
  *) echo "Unexpected simulator architecture: $arch" >&2; exit 1 ;;
esac
out="$(mktemp -d "${TMPDIR:-/tmp}/ShareSender.XXXXXXXX")/ShareSender.app"
mkdir -p "$out"
cp "$root/tools/ShareSender/Info.plist" "$out/Info.plist"
plutil -lint "$out/Info.plist"
xcrun --sdk iphonesimulator swiftc -swift-version 5 -parse-as-library -O \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -target "$arch-apple-ios16.0-simulator" -module-name ShareSender \
  "$root/tools/ShareSender/ShareSender.swift" \
  "$root/mtsk/Core/XBSKernel/Codec/XBSEncoder.swift" -o "$out/ShareSender"
codesign --force --sign - --timestamp=none "$out"
xcrun simctl install "$device" "$out"
xcrun simctl get_app_container "$device" com.baili.tests.ShareSender app

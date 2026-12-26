#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "macOS/Xcode required for Swift CryptoKit and native application builds." >&2
  exit 2
fi
command -v xcodegen >/dev/null || { echo "Install XcodeGen: brew install xcodegen" >&2; exit 2; }
swift test
xcodegen generate
xcodebuild -project MacLocker.xcodeproj -scheme MacCompanion -configuration Debug -destination 'platform=macOS' -derivedDataPath DerivedData/mac CODE_SIGNING_ALLOWED=NO build
xcodebuild -project MacLocker.xcodeproj -scheme MacLockerPolicyLab -configuration Debug -destination 'platform=macOS' -derivedDataPath DerivedData/lab CODE_SIGNING_ALLOWED=NO build
xcodebuild -project MacLocker.xcodeproj -scheme ParentRemote -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData/ios CODE_SIGNING_ALLOWED=NO build
bash Scripts/experiment-probe-test.sh
mkdir -p DerivedData/experiments
swiftc Experiments/SessionLockProbe.swift -o DerivedData/experiments/SessionLockProbe
# The unit tests use fake links; an available iPhone simulator hosts the test bundle.
DEVICE_ID="$(xcrun simctl list devices available -j | python3 -c 'import json,sys; devices=json.load(sys.stdin)["devices"]; print(next(d["udid"] for r in sorted(devices,reverse=True) if "iOS" in r for d in devices[r] if d.get("isAvailable") and d["name"].startswith("iPhone")))')"
xcodebuild -project MacLocker.xcodeproj -scheme ParentRemote -configuration Debug -destination "id=$DEVICE_ID" -derivedDataPath DerivedData/ios-test CODE_SIGNING_ALLOWED=NO test

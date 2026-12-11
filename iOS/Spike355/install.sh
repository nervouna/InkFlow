#!/bin/bash
# Builds the #355 harness (Release, team T7976FL2LP) for the iPhone named $1 and installs it there.
# Needs Xcode signed in to the team, XcodeGen and the Metal Toolchain (xcodebuild -downloadComponent MetalToolchain).
set -euo pipefail
cd "$(dirname "$0")"
device=${1:-Pulsar}
xcodegen generate --quiet
xcodebuild -project Spike355.xcodeproj -scheme Spike355 -configuration Release \
  -destination "platform=iOS,name=$device" -derivedDataPath ../../build/spike355-dd \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  SPIKE_COMMIT="$(git rev-parse --short HEAD)" build
xcrun devicectl device install app --device "$device" \
  ../../build/spike355-dd/Build/Products/Release-iphoneos/Spike355.app

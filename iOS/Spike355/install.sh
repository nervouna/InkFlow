#!/bin/bash
# Builds the #355 harness (Release, signed for team T7976FL2LP) and installs it on the iPhone given as $1.
# Needs Xcode signed in to the team (Xcode > Settings > Accounts).
set -euo pipefail
cd "$(dirname "$0")"
device=${1:-Pulsar}
xcodegen generate --quiet
xcodebuild -project Spike355.xcodeproj -scheme Spike355 -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath ../../build/spike355-dd \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  SPIKE_COMMIT="$(git rev-parse --short HEAD)" build
xcrun devicectl device install app --device "$device" \
  ../../build/spike355-dd/Build/Products/Release-iphoneos/Spike355.app

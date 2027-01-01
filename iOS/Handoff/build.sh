#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
    "")
        project=Handoff
        spec=project.yml
        ;;
    --qwen)
        : "${SPIKE_389:?Set SPIKE_389 to the local Spike389 directory with its prepared runtime}"
        project=HandoffLocal
        spec=qwen.yml
        ;;
    *)
        echo "Usage: bash iOS/Handoff/build.sh [--qwen]" >&2
        exit 2
        ;;
esac
bash make-fixture.sh
xcodegen generate --spec "$spec"
derived="$PWD/.build/$project"
xcodebuild -project "$project.xcodeproj" -scheme Handoff -configuration Release \
    -destination "generic/platform=iOS" -derivedDataPath "$derived" -jobs 2 CODE_SIGNING_ALLOWED=NO build
products="$derived/Build/Products/Release-iphoneos"
app="$products/Handoff.app"
keyboard="$app/PlugIns/HandoffKeyboard.appex"
test -x "$products/HandoffHost.app/HandoffHost"
test -x "$keyboard/HandoffKeyboard"
cmp .build/fixture.pcm "$keyboard/fixture.pcm"
otool -L "$keyboard/HandoffKeyboard" > "$derived/keyboard-libraries"
if grep -Eq 'HandoffDecoder|CoreAI' "$derived/keyboard-libraries"; then
    echo "Companion decoder linked into keyboard" >&2
    exit 1
fi
if [[ "$project" == HandoffLocal ]]; then
    test -x "$app/Frameworks/HandoffDecoder.framework/HandoffDecoder"
else
    test ! -e "$app/Frameworks/HandoffDecoder.framework"
fi
python3 - "$app/Info.plist" "$keyboard/Info.plist" <<'PY'
import plistlib
from pathlib import Path
import sys

app, keyboard = [plistlib.loads(Path(path).read_bytes()) for path in sys.argv[1:]]
assert not app.get("UIBackgroundModes")
assert "NSMicrophoneUsageDescription" not in app and "NSMicrophoneUsageDescription" not in keyboard
assert keyboard["CFBundleIdentifier"] == app["CFBundleIdentifier"] + ".keyboard"
extension = keyboard["NSExtension"]
assert extension["NSExtensionPointIdentifier"] == "com.apple.keyboard-service"
assert extension["NSExtensionAttributes"]["RequestsOpenAccess"] is True
print("PASS unsigned device products, synthetic input, extension flags and decoder isolation")
PY

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
    "") ;;
    --speech) bash make-fixture.sh ;;
    *)
        echo "Usage: bash iOS/Handoff/test.sh [--speech]" >&2
        exit 2
        ;;
esac
mkdir -p .build
scratch=$(mktemp -d "$PWD/.build/inputs.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 6 -warnings-as-errors -parse-as-library -module-cache-path .build/cache \
    Shared/*.swift Keyboard/{ApplePass,Playback}.swift App/Responder.swift Tests/*.swift -o .build/check
TMPDIR="$scratch" .build/check "$@"

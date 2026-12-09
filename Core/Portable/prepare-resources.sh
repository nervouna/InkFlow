#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
bash Core/scripts/resource-dependencies.sh
bash Core/scripts/prepare-chinese.sh --sources-only
python3 Core/Portable/build-native.py
mkdir -p build/portable
work=$(mktemp -d "$PWD/build/portable/resources.XXXXXX")
bash Core/scripts/prepare-rime.sh "$work/shared"
export CARGO_TARGET_DIR="$PWD/build/portable/cargo"
cargo run --locked --release --manifest-path Core/Portable/Cargo.toml --bin prepare-resources -- \
  "$work/shared" "$work/prepared"
echo "PASS production resources: $work"

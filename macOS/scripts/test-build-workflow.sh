#!/bin/bash
set -euo pipefail
fail() { echo "FAIL ${BASH_SOURCE[1]##*/}:${BASH_LINENO[0]}" >&2; exit 1; }
cd "$(dirname "$0")/../.."
fixture=$(mktemp -d "${TMPDIR:-/tmp}/inkflow-build-workflow.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
repo="$fixture/repo"
mkdir -p "$repo/macOS/scripts" "$repo/macOS/Resources" "$repo/macOS/Licenses" \
  "$repo/Core/scripts" "$repo/build/portable/prefix/lib" "$repo/build/InkFlow.app/Contents"
cp macOS/scripts/{build,build-number,build-summary}.sh "$repo/macOS/scripts/"
mkdir -p "$repo/.git" "$fixture/bin"
cat > "$fixture/bin/git" <<'STUB'
#!/bin/bash
[[ "$*" == 'rev-parse --git-common-dir' ]] || exit 98
printf '%s/.git\n' "$BUILD_FIXTURE_REPO"
STUB
chmod +x "$fixture/bin/git"
export PATH="$fixture/bin:$PATH" BUILD_FIXTURE_REPO="$repo"
cp macOS/Info.plist "$repo/macOS/Info.plist"
printf resource > "$repo/macOS/Resources/resource"
printf license > "$repo/macOS/Licenses/license"
printf old > "$repo/build/InkFlow.app/Contents/sentinel"
printf librime > "$repo/build/portable/prefix/lib/librime.1.dylib"
sparkle_framework="$repo/build/swiftpm/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
mkdir -p "$sparkle_framework/Versions/B/Resources" \
  "$sparkle_framework/Versions/B/XPCServices/Installer.xpc" \
  "$sparkle_framework/Versions/B/XPCServices/Downloader.xpc" "$sparkle_framework/Versions/B/Updater.app"
printf helper > "$sparkle_framework/Versions/B/Autoupdate"
printf framework > "$sparkle_framework/Versions/B/Sparkle"
ln -s B "$sparkle_framework/Versions/Current"
ln -s Versions/Current/Sparkle "$sparkle_framework/Sparkle"
ln -s Versions/Current/Resources "$sparkle_framework/Resources"
for name in dependencies prepare-packaged-cache; do printf '#!/bin/bash\nexit 0\n' > "$repo/macOS/scripts/$name.sh"; done
printf '#!/bin/bash\nexit 0\n' > "$repo/Core/scripts/build-portable.sh"
printf 'import os, sys\nos.makedirs(sys.argv[1], exist_ok=True)\n' > "$repo/Core/scripts/dictionary-notices.py"
cat > "$repo/Core/scripts/prepare-chinese.sh" <<'STUB'
#!/bin/bash
[[ "${1:-}" == --sources-only ]] || exit 2
mkdir -p build/dictionary-sources
printf 'pinned dictionary source\n' > build/dictionary-sources/fresh.yaml
STUB
cat > "$repo/Core/scripts/prepare-rime.sh" <<'STUB'
#!/bin/bash
bash Core/scripts/prepare-chinese.sh --sources-only
STUB
cat > "$repo/macOS/scripts/quality-metadata.sh" <<'STUB'
#!/bin/bash
output="$1/Contents/Resources/QualityBuild.json"
mkdir -p "$(dirname "$output")"
printf '{"sourceRevision":"fixture","sourceDirty":false,%s}\n' \
  '"sourceTreeSHA256":"source-sha","bundleSHA256":"bundle-sha"' > "$output"
STUB
cat > "$repo/macOS/scripts/build-icon.sh" <<'STUB'
#!/bin/bash
mkdir -p build; printf icon > build/AppIcon.icns
STUB
cat > "$repo/macOS/scripts/build-dictionary-worker.sh" <<'STUB'
#!/bin/bash
mkdir -p "$(dirname "$1")"; printf worker > "$1"; chmod +x "$1"
STUB
cat > "$repo/macOS/scripts/swift-package.sh" <<'STUB'
swiftpm_scratch="$PWD/build/swiftpm"
build_swift_product() {
  if [[ "$1" == quality-build-metadata ]]; then
    printf '#!/bin/bash\nexit 0\n' > "$2"
    chmod +x "$2"; return
  fi
  [[ "${FAIL_APP_BUILD:-0}" != 1 ]] || return 19
  mkdir -p "$(dirname "$2")"; printf app > "$2"; chmod +x "$2"
}
STUB
chmod +x "$repo/macOS/scripts/"*.sh
(
  cd "$repo"
  if FAIL_APP_BUILD=1 bash macOS/scripts/build.sh >/dev/null 2>&1; then exit 1; fi
  [[ $(cat build/InkFlow.app/Contents/sentinel) == old ]] || fail
  rm -rf build/dictionary-sources
  source_before=$(shasum -a 256 macOS/Info.plist)
  bash macOS/scripts/build.sh > "$fixture/first-summary"
  first=$(plutil -extract CFBundleVersion raw build/InkFlow.app/Contents/Info.plist)
  grep -Fxq "| Build | $first |" "$fixture/first-summary"
  grep -Fxq '| Source commit | fixture |' "$fixture/first-summary"
  grep -Fxq '| Source dirty | false |' "$fixture/first-summary"
  bash macOS/scripts/build.sh > "$fixture/second-summary"
  second=$(plutil -extract CFBundleVersion raw build/InkFlow.app/Contents/Info.plist)
  [[ "$second" == "$((first + 1))" && $(shasum -a 256 macOS/Info.plist) == "$source_before" ]] || fail
  grep -Fxq "| Build | $second |" "$fixture/second-summary"
  pids=()
  for ((i=0; i<8; i++)); do bash macOS/scripts/build-number.sh > "$fixture/number.$i" & pids+=("$!"); done
  for pid in "${pids[@]}"; do wait "$pid"; done
  [[ $(cat "$fixture"/number.* | sort -u | wc -l | tr -d ' ') == 8 ]] || fail
  [[ $(cat build/build-number/last) == "$((second + 8))" ]] || fail
  mkdir -p "$fixture/linked/macOS/scripts"
  cp macOS/scripts/build-number.sh "$fixture/linked/macOS/scripts/"
  cp macOS/Info.plist "$fixture/linked/macOS/Info.plist"
  linked=$(bash "$fixture/linked/macOS/scripts/build-number.sh")
  [[ "$linked" == "$((second + 9))" && $(cat build/build-number/last) == "$linked" ]] || fail
  plutil -replace CFBundleVersion -string "$((linked + 20))" "$fixture/linked/macOS/Info.plist"
  [[ $(bash "$fixture/linked/macOS/scripts/build-number.sh") == "$((linked + 21))" ]] || fail
  mkdir build/app-build.lock
  if bash macOS/scripts/build.sh >/dev/null 2>&1; then exit 1; fi
  [[ -d build/app-build.lock ]] || fail
  rmdir build/app-build.lock
  printf invalid > build/build-number/last
  if bash macOS/scripts/build.sh > "$fixture/failed-summary" 2>&1; then exit 1; fi
  ! grep -Fq '| Artifact metadata |' "$fixture/failed-summary" || fail
  [[ $(plutil -extract CFBundleVersion raw build/InkFlow.app/Contents/Info.plist) == "$second" ]] || fail
  [[ -s build/dictionary-sources/fresh.yaml ]] || fail
  [[ -x build/InkFlow.app/Contents/MacOS/InkFlow && ! -e build/InkFlow.app/Contents/sentinel ]] || fail
  [[ $(cat build/InkFlow.app/Contents/Frameworks/librime.1.dylib) == librime && ! -e build/InkFlow.app/Contents/Frameworks/rime-plugins ]] || fail
  [[ -s build/InkFlow.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate ]] || fail
  [[ -d build/InkFlow.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc ]] || fail
  [[ -d build/InkFlow.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc ]] || fail
  [[ -d build/InkFlow.app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app ]] || fail
  [[ -z $(find build -maxdepth 1 -name 'app-stage.*' -print) ]] || fail
)
echo 'PASS build workflow: cold source bootstrap, staging assembly, old-bundle preservation and fresh replacement'

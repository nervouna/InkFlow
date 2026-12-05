#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
/bin/ps -p "$$" -o pid= >/dev/null || { echo 'Desktop process access unavailable; input-source state is unknown. Run installation outside the restricted sandbox.' >&2; exit 1; }
source macOS/scripts/sparkle-signing.sh
app="$PWD/build/InkFlow.app"
mode="${1:-}"
case "$mode" in
  --debug) signing=(--sign -); entitlements=macOS/Debug.entitlements ;;
  --developer-id)
    plist="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/.release.local.plist"
    identity="${INKFLOW_SIGN_IDENTITY:-$(plutil -extract INKFLOW_SIGN_IDENTITY raw "$plist" 2>/dev/null || true)}"
    if [[ -z "$identity" ]]; then
      echo "Set INKFLOW_SIGN_IDENTITY (Developer ID SHA1, OU T7976FL2LP) or add it to $plist" >&2
      exit 2
    fi
    signing=(--options runtime --timestamp --sign "$identity"); entitlements=macOS/DeveloperID.entitlements ;;
  *) echo 'Usage: install.sh --developer-id | --debug (development debugging only)' >&2; exit 2 ;;
esac
if [[ "$mode" == --developer-id ]]; then
  bash macOS/scripts/verify-developer-id.sh "$identity" T7976FL2LP
fi
[[ -x "$app/Contents/MacOS/InkFlow" ]] || { echo 'Run macOS/scripts/build.sh first.' >&2; exit 1; }
[[ -s "$app/Contents/Frameworks/librime.1.dylib" ]] || { echo 'Missing librime; rebuild InkFlow first.' >&2; exit 1; }
codesign --force "${signing[@]}" "$app/Contents/Frameworks/librime.1.dylib"
[[ -x "$app/Contents/MacOS/InkFlowDictionaryWorker" ]] || { echo "Missing dictionary helper; rebuild InkFlow first." >&2; exit 1; }
codesign --force "${signing[@]}" "$app/Contents/MacOS/InkFlowDictionaryWorker"
[[ -x "$app/Contents/MacOS/InkFlowUpdater" ]] || {
  echo 'Missing update helper; rebuild InkFlow first.' >&2
  exit 1
}
codesign --force "${signing[@]}" "$app/Contents/MacOS/InkFlowUpdater"
sign_sparkle "$app" "${signing[@]}"
codesign --force "${signing[@]}" --entitlements "$entitlements" "$app"
codesign --verify --deep --strict "$app"
metadata=$(codesign -dvvv "$app" 2>&1)
if [[ "$mode" == --developer-id ]]; then
  verify_sparkle_developer_id "$app" T7976FL2LP
  [[ "$metadata" == *'TeamIdentifier=T7976FL2LP'* ]] || { echo 'Unexpected signing team.' >&2; exit 1; }
  [[ "$metadata" == *'Authority=Developer ID Application:'* ]] || { echo 'Expected Developer ID Application signature.' >&2; exit 1; }
fi
[[ "$metadata" == *'Identifier=io.damao.inputmethod.inkflow'* ]] || { echo 'Unexpected bundle identifier.' >&2; exit 1; }
library=/Library
target="$library/Input Methods/InkFlow.app"
stage="$library/Application Support/io.damao.inkflow.installer"
legacy="$HOME/Library/Input Methods/InkFlow.app"
updating=false
if [[ -e "$target" || -e "$legacy" ]]; then
  updating=true
fi
new_location=false
if [[ ! -e "$target" ]]; then
  new_location=true
fi
[[ ! -L "$target" ]] || { echo 'Refusing to replace a symlinked installation.' >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/inkflow-install.XXXXXX")
cleanup() {
  rm -rf "$work"
  sudo rm -rf "$stage"
}
trap cleanup EXIT
sudo rm -rf "$stage"
sudo mkdir -p -m 755 "$stage" "$library/Input Methods"
sudo ditto "$app" "$stage/InkFlow.app"
sudo chown -R root:wheel "$stage"
sudo chmod -R go-w "$stage"
codesign --verify --deep --strict "$stage/InkFlow.app"
build=$(plutil -extract CFBundleVersion raw "$stage/InkFlow.app/Contents/Info.plist")
bash macOS/scripts/register.sh "$target" --prepare-update "$work/state.json" "$build"
sudo cp build/register-input-source "$stage/register-input-source"
sudo "$stage/register-input-source" "$target" --commit-update "$stage/InkFlow.app" "$build"
rm -rf "$legacy"
pkgutil --forget io.damao.inputmethod.inkflow.pkg --volume "$HOME" >/dev/null 2>&1 || true
codesign --verify --deep --strict "$target"
bash macOS/scripts/register.sh "$target" --finish-update "$work/state.json" | tee "$work/finish.log"
echo "Installed and verified fresh process: $target ($mode)"
if [[ "$updating" == true ]]; then
  if grep -Fxq 'input_source_state_restored=1' "$work/finish.log"; then
    echo '更新完成：新进程路径和构建号已核验，原输入源状态已恢复。实际输入及语音仍需手动试用。'
  else
    echo '请在系统设置 → 键盘 → 文本输入 → 编辑中确认已添加墨流拼音（英文系统显示 InkFlow Pinyin），然后从输入菜单选择。'
  fi
else
  echo '首次安装：在系统设置 → 键盘 → 文本输入 → 编辑中添加墨流拼音（英文系统显示 InkFlow Pinyin），然后从输入菜单选择。'
fi
if [[ "$new_location" == true ]]; then
  echo '墨流拼音首次装入 /Library/Input Methods：请注销并重新登录一次，安全输入下才会生效。'
fi

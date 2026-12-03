#!/bin/bash
set -euo pipefail
fail() { echo "FAIL ${BASH_SOURCE[1]##*/}:${BASH_LINENO[0]}" >&2; exit 1; }
cd "$(dirname "$0")/../.."
fixture=$(mktemp -d "${TMPDIR:-/tmp}/inkflow-pkg-tests.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
repo="$fixture/repo"
mkdir -p "$repo/macOS/scripts" "$repo/build" "$fixture/home"
cp macOS/scripts/build-pkg.sh "$repo/macOS/scripts/"
cp -R macOS/Package "$repo/macOS/Package"
cat > "$repo/macOS/scripts/swift-package.sh" <<'STUB'
build_swift_product() {
  [[ "$1 $3" == 'register-input-source release' ]] || return 99
  cat > "$2" <<'TOOL'
#!/bin/bash
# fixture register-input-source
echo "tool:${RUN_AS:-root}:$*" >> "$EVENTS"
[[ "${TOOL_FAILURE:-}" != "$2" ]] || exit 1
if [[ "$2" == --prepare-update ]]; then mkdir -p "$(dirname "$3")"; printf 'fixture state\n' > "$3"; fi
if [[ "$2" == --commit-update ]]; then
  echo "legacy_present_at_swap=$([[ -e "$HOME/Library/Input Methods/InkFlow.app" ]] && echo 1 || echo 0)" >> "$EVENTS"
  [[ ! -e "$1" ]] || /bin/mv "$1" "$3.old"
  /bin/mv "$3" "$1"
fi
if [[ "$2" == --finish-update ]]; then
  [[ -s "$3" ]]
  echo "legacy_present_at_finish=$([[ -e "$HOME/Library/Input Methods/InkFlow.app" ]] && echo 1 || echo 0)" >> "$EVENTS"
fi
TOOL
  chmod +x "$2"
}
STUB

app="$fixture/InkFlow.app"
mkdir -p "$app/Contents/MacOS"
cp macOS/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string 42 "$app/Contents/Info.plist"
printf '#!/bin/sh\n' > "$app/Contents/MacOS/InkFlow"
chmod +x "$app/Contents/MacOS/InkFlow"
mkdir -p "$app/Contents/Resources"
printf data > "$app/Contents/Resources/shared.dat"
chmod 666 "$app/Contents/Resources/shared.dat"
unsealed="$fixture/unsealed/InkFlow.app"
mkdir -p "$fixture/unsealed"
cp -R "$app" "$unsealed"
codesign --sign - "$app"
out="$fixture/out/InkFlow.pkg"
build_pkg() { (cd "$repo" && bash macOS/scripts/build-pkg.sh "$@"); }

if build_pkg > "$fixture/output" 2>&1; then exit 1; fi
grep -Fq 'Usage: build-pkg.sh' "$fixture/output"
if build_pkg "$unsealed" "$fixture/unsealed.pkg" > "$fixture/output" 2>&1; then exit 1; fi
[[ $(<"$fixture/output") == 'Application signature does not verify; sign it first with install.sh or the release flow.' ]] || fail
[[ ! -e "$fixture/unsealed.pkg" && -z "$(ls -A "$repo/build")" ]] || fail
if build_pkg "$fixture/missing.app" "$out" > "$fixture/output" 2>&1; then exit 1; fi
[[ ! -e "$out" ]] || fail
build_pkg "$app" "$out" > "$fixture/output" 2>&1
[[ -s "$out" ]] || fail
build_pkg "$app" "$out" > "$fixture/output" 2>&1
[[ -z "$(ls -A "$repo/build")" ]] || fail

pkgutil --expand "$out" "$fixture/expanded"
distribution="$fixture/expanded/Distribution"
grep -Fq 'enable_currentUserHome="false"' "$distribution"
grep -Fq 'enable_anywhere="false"' "$distribution"
grep -Fq 'enable_localSystem="true"' "$distribution"
grep -Fq 'onConclusion="RequireLogout"' "$distribution"
minimum=$(plutil -extract LSMinimumSystemVersion raw macOS/Info.plist)
grep -Fq "<os-version min=\"$minimum\"/>" "$distribution"

[[ $(plutil -extract 0.BundleIsRelocatable raw macOS/Package/component.plist) == false ]] || fail
component=("$fixture/expanded"/*.pkg)
[[ ${#component[@]} -eq 1 ]] || fail
grep -Fq 'install-location="/Library/Application Support/io.damao.inkflow.installer"' "${component[0]}/PackageInfo"
grep -Fq 'auth="root"' "${component[0]}/PackageInfo"
[[ -z "$(lsbom "${component[0]}/Bom" | awk -F'\t' '$3 != "0/0"')" ]] || fail
[[ -z "$(bsdtar -tvf "${component[0]}/Payload" | awk '$3 != "0" || $4 != "0"')" ]] || fail
[[ -z "$(bsdtar -tvf "${component[0]}/Payload" | awk 'substr($1, 6, 1) == "w" || substr($1, 9, 1) == "w"')" ]] || fail
[[ -z "$(lsbom "${component[0]}/Bom" | awk -F'\t' '{ n = length($2) } substr($2, n - 1, 2) ~ /[2367]/')" ]] || fail
grep -Fq 'relocatable="false"' "${component[0]}/PackageInfo"
grep -Fq '<relocate/>' "${component[0]}/PackageInfo"

pkgutil --payload-files "$out" > "$fixture/payload"
[[ -z "$(grep -Ev '^\.$|^\./InkFlow\.app(/|$)' "$fixture/payload")" ]] || fail
grep -Fxq './InkFlow.app/Contents/Info.plist' "$fixture/payload"
grep -Fxq './InkFlow.app/Contents/MacOS/InkFlow' "$fixture/payload"

sentence=$(sed -n "s/.*echo '\(请在系统设置[^']*\)'.*/\1/p" macOS/scripts/install.sh)
[[ -n "$sentence" ]] || fail
grep -Fq "$sentence" "$fixture/expanded/Resources/conclusion.html"
[[ -s "$fixture/expanded/Resources/welcome.html" ]] || fail
version=$(plutil -extract CFBundleShortVersionString raw macOS/Info.plist)
grep -Fq "<b>墨流拼音 $version</b>" "$fixture/expanded/Resources/welcome.html"
! grep -Fq '<li>' "$fixture/expanded/Resources/welcome.html" || fail
cat > "$fixture/notes.md" <<'NOTES'
### 更新内容

- 第一条 `.json.gz` & <b>
- 第二条见[说明](https://example.com)

[安装与更新说明](https://example.com)
NOTES
build_pkg "$app" "$fixture/notes.pkg" --notes "$fixture/notes.md" > "$fixture/output" 2>&1
pkgutil --expand "$fixture/notes.pkg" "$fixture/notes-expanded"
welcome="$fixture/notes-expanded/Resources/welcome.html"
grep -Fq "<b>$version 更新内容</b>" "$welcome"
grep -Fxq '<li>第一条 <code>.json.gz</code> &amp; &lt;b&gt;</li>' "$welcome"
grep -Fxq '<li>第二条见说明</li>' "$welcome"
[[ $(grep -c '<li>' "$welcome") == 2 ]] || fail
printf '### 其他\n\n- 不算\n' > "$fixture/other.md"
! build_pkg "$app" "$fixture/other.pkg" --notes "$fixture/other.md" > "$fixture/output" 2>&1 || fail
grep -Fq 'Release notes have no 更新内容 items.' "$fixture/output"
[[ ! -e "$fixture/other.pkg" && -z "$(ls -A "$repo/build")" ]] || fail
! build_pkg "$app" "$fixture/other.pkg" --bogus > "$fixture/output" 2>&1 || fail
grep -Fq 'Usage: build-pkg.sh' "$fixture/output"
placeholder="$fixture/placeholder.md"
bash .agents/skills/inkflow-release/scripts/placeholder-notes.sh HEAD > "$placeholder"
[[ $(head -n 1 "$placeholder") == '<!-- inkflow-ci-placeholder-notes -->' ]] || fail
build_pkg "$app" "$fixture/placeholder.pkg" --notes "$placeholder" > "$fixture/output" 2>&1
pkgutil --expand "$fixture/placeholder.pkg" "$fixture/placeholder-expanded"
[[ $(grep -Fc '<li>Placeholder from a CI dry run. Replace it with the public notes before publishing.</li>' \
  "$fixture/placeholder-expanded/Resources/welcome.html") == 1 ]] || fail

scripts="${component[0]}/Scripts"
for file in preinstall postinstall register-input-source; do [[ -x "$scripts/$file" ]] || fail; done
listing=$(ls -A "$scripts" | sort | tr '\n' ' ')
label=io.damao.inputmethod.inkflow.updater
[[ $listing == "build-number common $label.plist postinstall preinstall register-input-source " ]] || fail
daemon_plist="$scripts/$label.plist"
source_plist="$(cd "$scripts" && pwd)/$label.plist"
cmp "$daemon_plist" "macOS/Package/$label.plist" || fail
plutil -lint "$daemon_plist" >/dev/null
[[ $(plutil -extract Label raw "$daemon_plist") == "$label" ]] || fail
program='/Library/Input Methods/InkFlow.app/Contents/MacOS/InkFlowUpdater'
[[ $(plutil -extract Program raw "$daemon_plist") == "$program" ]] || fail
[[ $(/usr/libexec/PlistBuddy -c "Print :MachServices:$label" "$daemon_plist") == true ]] || fail
[[ $(plutil -extract MachServices raw "$daemon_plist") == "$label" ]] || fail
[[ $(plutil -extract AssociatedBundleIdentifiers.0 raw "$daemon_plist") == io.damao.inputmethod.inkflow ]] || fail
[[ $(plutil -extract AssociatedBundleIdentifiers raw "$daemon_plist") == 1 ]] || fail
for key in RunAtLoad KeepAlive StandardOutPath StandardErrorPath ProgramArguments; do
  ! plutil -extract "$key" raw "$daemon_plist" >/dev/null 2>&1 || fail
done
grep -Fq 'fixture register-input-source' "$scripts/register-input-source"
[[ $(<"$scripts/build-number") == 42 ]] || fail
! grep -Eq 'killall|pkill|kill ' "$scripts/preinstall" "$scripts/postinstall" || fail
! grep -Eq 'chown|chmod' "$scripts/preinstall" "$scripts/postinstall" "$scripts/common" || fail

export HOME="$fixture/home" EVENTS="$fixture/events"
volume="$fixture/volume"
me=$(id -un)
mkdir -p "$volume/dev" "$volume/usr/bin" "$volume/usr/sbin" "$volume/bin" "$volume/Library/Application Support" \
  "$volume/Library/LaunchDaemons"
: > "$volume/dev/console"
cat > "$volume/usr/bin/stat" <<'STUB'
#!/bin/bash
if [[ -n "${NOBODY:-}" ]]; then echo root; else exec /usr/bin/stat "$@"; fi
STUB
cat > "$volume/usr/bin/sudo" <<'STUB'
#!/bin/bash
[[ "$1" == -u && "$3" == -H && "${SESSION:-}" == aqua ]] || exit 64
export RUN_AS=$2
shift 3
exec "$@"
STUB
cat > "$volume/bin/launchctl" <<'STUB'
#!/bin/bash
case "$1" in
  asuser) export SESSION=aqua; shift 2; exec "$@" ;;
  bootout)
    echo "launchctl:$*" >> "$EVENTS"
    [[ -z "${BOOTOUT_FAILURE:-}" ]] ;;
  bootstrap)
    echo "launchctl:$*" >> "$EVENTS"
    echo "loaded_after_swap=$([[ "$(<"$TARGET/Contents/marker")" == new ]] && echo 1 || echo 0)" >> "$EVENTS"
    echo "loaded_plist_matches=$(cmp -s "$3" "$PLIST" && echo 1 || echo 0)" >> "$EVENTS"
    [[ -z "${LOAD_FAILURE:-}" ]] ;;
  *) exit 64 ;;
esac
STUB
cat > "$volume/usr/bin/install" <<'STUB'
#!/bin/bash
echo "install:$*" >> "$EVENTS"
[[ "${INSTALL_FAILURE:-}" != 1 ]] || exit 1
[[ "$1 $2 $3 $4 $5 $6" == '-m 644 -o root -g wheel' ]] || exit 64
exec /usr/bin/install -m "$2" "$7" "$8"
STUB
cat > "$volume/usr/sbin/chown" <<'STUB'
#!/bin/bash
echo "chown-called:$*" >> "$EVENTS"
STUB
cat > "$volume/usr/sbin/pkgutil" <<'STUB'
#!/bin/bash
echo "pkgutil:${RUN_AS:-root}:$*" >> "$EVENTS"
STUB
chmod +x "$volume"/usr/bin/* "$volume"/usr/sbin/* "$volume/bin/launchctl"
target="$volume/Library/Input Methods/InkFlow.app"
stage="$volume/Library/Application Support/io.damao.inkflow.installer"
daemon="$volume/Library/LaunchDaemons/$label.plist"
export TARGET="$target" PLIST="$daemon_plist"
legacy="$HOME/Library/Input Methods/InkFlow.app"
state="$HOME/Library/Caches/io.damao.inkflow.installer/state.json"
data="$HOME/Library/Application Support/InkFlow/dictionary.db"
mkdir -p "$(dirname "$data")"
printf 'personal data\n' > "$data"
run() {
  "$scripts/$1" "$fixture/InkFlow.pkg" "$stage" "$volume" "$volume"
}
payload() {
  mkdir -p "$stage/InkFlow.app/Contents"
  printf new > "$stage/InkFlow.app/Contents/marker"
}
reset() {
  rm -rf "$stage" "$target" "$daemon" "$HOME/Library/Input Methods" "$HOME/Library/Caches"
  mkdir -p "$legacy/Contents" "$target/Contents" "$stage"
  printf old > "$target/Contents/marker"
  : > "$EVENTS"
}
swapped() {
  [[ "$(<"$target/Contents/marker")" == new ]] || fail
}
untouched() {
  [[ "$(<"$target/Contents/marker")" == old && -d "$legacy" && ! -e "$stage" && ! -e "$state" ]] || fail
}

reset
printf stale > "$stage/leftover"
run preinstall > "$fixture/output" 2>&1
[[ ! -e "$stage" && -s "$state" ]] || fail
payload
run postinstall > "$fixture/output" 2>&1
cat > "$fixture/expected" <<EXPECTED
tool:$me:$target --prepare-update $state 42
tool:root:$target --commit-update $stage/InkFlow.app 42
legacy_present_at_swap=1
install:-m 644 -o root -g wheel $source_plist $daemon
launchctl:bootout system/$label
launchctl:bootstrap system $daemon
loaded_after_swap=1
loaded_plist_matches=1
pkgutil:$me:--forget io.damao.inputmethod.inkflow.pkg --volume $HOME
tool:$me:$target --finish-update $state
legacy_present_at_finish=0
EXPECTED
diff "$EVENTS" "$fixture/expected" >&2 || fail
swapped
[[ ! -e "$legacy" && ! -e "$stage" && ! -e "$state" && -d "$HOME/Library/Input Methods" ]] || fail
[[ "$(stat -f %Lp "$target")" == 755 ]] || fail
cmp "$daemon" "$daemon_plist" || fail
[[ "$(stat -f %Lp "$daemon")" == 644 ]] || fail
[[ ! -s "$fixture/output" ]] || fail

reset
payload
! TOOL_FAILURE=--prepare-update run preinstall > "$fixture/output" 2>&1 || fail
[[ ! -e "$stage" && -d "$legacy" && "$(<"$target/Contents/marker")" == old ]] || fail
! grep -q 'commit-update\|pkgutil' "$EVENTS" || fail

reset
run preinstall > /dev/null 2>&1
payload
! TOOL_FAILURE=--commit-update run postinstall > "$fixture/output" 2>&1 || fail
untouched
[[ "$(wc -l < "$fixture/output")" -eq 1 ]] || fail
grep -Fq '再次运行' "$fixture/output"
! grep -q 'finish-update\|pkgutil\|install:\|launchctl' "$EVENTS" || fail
[[ ! -e "$daemon" ]] || fail

reset
run preinstall > /dev/null 2>&1
payload
! TOOL_FAILURE=--finish-update run postinstall > "$fixture/output" 2>&1 || fail
swapped
[[ ! -e "$legacy" && ! -e "$stage" && ! -e "$state" ]] || fail
[[ "$(wc -l < "$fixture/output")" -eq 1 ]] || fail
grep -Fq '再次运行' "$fixture/output"

reset
run preinstall > /dev/null 2>&1
payload
LOAD_FAILURE=1 run postinstall > "$fixture/output" 2>&1 || fail
swapped
[[ "$(wc -l < "$fixture/output")" -eq 1 ]] || fail
grep -Fq 'updater could not be loaded' "$fixture/output"
grep -Fxq "launchctl:bootstrap system $daemon" "$EVENTS" || fail
grep -Fxq "tool:$me:$target --finish-update $state" "$EVENTS" || fail
[[ ! -e "$legacy" && ! -e "$stage" && ! -e "$state" ]] || fail

reset
run preinstall > /dev/null 2>&1
payload
INSTALL_FAILURE=1 run postinstall > "$fixture/output" 2>&1 || fail
swapped
[[ "$(wc -l < "$fixture/output")" -eq 1 ]] || fail
grep -Fq 'updater could not be loaded' "$fixture/output"
! grep -q 'launchctl:bootstrap' "$EVENTS" || fail
grep -Fxq "tool:$me:$target --finish-update $state" "$EVENTS" || fail
[[ ! -e "$daemon" && ! -e "$legacy" && ! -e "$stage" && ! -e "$state" ]] || fail

reset
run preinstall > /dev/null 2>&1
payload
BOOTOUT_FAILURE=1 run postinstall > "$fixture/output" 2>&1 || fail
[[ ! -s "$fixture/output" ]] || fail
grep -Fxq "launchctl:bootstrap system $daemon" "$EVENTS" || fail

reset
NOBODY=1 run preinstall > "$fixture/output" 2>&1
[[ ! -e "$stage" ]] || fail
payload
NOBODY=1 run postinstall > "$fixture/output" 2>&1
cat > "$fixture/expected" <<EXPECTED
tool:root:$target --commit-update $stage/InkFlow.app 42
legacy_present_at_swap=1
install:-m 644 -o root -g wheel $source_plist $daemon
launchctl:bootout system/$label
launchctl:bootstrap system $daemon
loaded_after_swap=1
loaded_plist_matches=1
EXPECTED
[[ "$(<"$EVENTS")" == "$(<"$fixture/expected")" ]] || fail
swapped
[[ -d "$legacy" && ! -e "$stage" ]] || fail

[[ "$(<"$data")" == 'personal data' ]] || fail
[[ -z "$(ls -A "$(dirname "$data")" | grep -v '^dictionary.db$')" ]] || fail
shims="$fixture/shims"
mkdir -p "$shims"
cat > "$shims/security" <<'STUB'
#!/bin/bash
[[ "$*" == 'find-identity -v -p basic' ]] || exit 64
printf '  1) %s "Developer ID Application: Fixture (T7976FL2LP)"\n' "$APP_IDENTITY"
[[ "${NO_INSTALLER:-}" == 1 ]] || printf '  2) %s "Developer ID Installer: Fixture (T7976FL2LP)"\n' "$INSTALLER_IDENTITY"
STUB
cat > "$shims/codesign" <<'STUB'
#!/bin/bash
# Verification is read-only: it reaches the real codesign and is not a signing event.
[[ "$1" != --verify ]] || exec /usr/bin/codesign "$@"
echo "codesign:$*" >> "$EVENTS"
printf '# signed\n' >> "${!#}"
STUB
cat > "$shims/productbuild" <<'STUB'
#!/bin/bash
args=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sign) echo "productbuild-sign:$2" >> "$EVENTS"; shift 2 ;;
    --timestamp) echo 'productbuild-timestamp' >> "$EVENTS"; shift ;;
    *) args+=("$1"); shift ;;
  esac
done
exec /usr/bin/productbuild "${args[@]}"
STUB
chmod +x "$shims"/*
export APP_IDENTITY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA INSTALLER_IDENTITY=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
signed="$fixture/signed/InkFlow.pkg"
signed_pkg() { PATH="$shims:$PATH" build_pkg "$@"; }
for arguments in "--sign" "--sign $APP_IDENTITY" "--sign $APP_IDENTITY $INSTALLER_IDENTITY extra" "--unknown"; do
  # shellcheck disable=SC2086
  if signed_pkg "$app" "$signed" $arguments > "$fixture/output" 2>&1; then exit 1; fi
  grep -Fq 'Usage: build-pkg.sh' "$fixture/output"
done
if signed_pkg "$app" "$signed" --sign not-a-hash "$INSTALLER_IDENTITY" > "$fixture/output" 2>&1; then exit 1; fi
if NO_INSTALLER=1 signed_pkg "$app" "$signed" --sign "$APP_IDENTITY" "$INSTALLER_IDENTITY" > "$fixture/output" 2>&1; then exit 1; fi
grep -Fq 'Developer ID Installer' "$fixture/output"
[[ ! -e "$signed" ]] || fail
: > "$EVENTS"
signed_pkg "$app" "$signed" --sign "$APP_IDENTITY" "$INSTALLER_IDENTITY" > "$fixture/output" 2>&1
grep -Fq ', signed;' "$fixture/output"
grep -Eq "^codesign:--force --options runtime --timestamp --sign $APP_IDENTITY .*/register-input-source$" "$EVENTS"
[[ $(grep -c '^codesign:' "$EVENTS") -eq 1 ]] || fail
grep -Fxq 'productbuild-sign:Developer ID Installer: Fixture (T7976FL2LP)' "$EVENTS"
grep -Fxq 'productbuild-timestamp' "$EVENTS"
pkgutil --expand-full "$signed" "$fixture/signed-expanded"
grep -Fxq '# signed' "$fixture/signed-expanded/InkFlow-component.pkg/Scripts/register-input-source"
[[ -z "$(ls -A "$repo/build")" ]] || fail
: > "$EVENTS"
PATH="$shims:$PATH" build_pkg "$app" "$fixture/plain.pkg" > "$fixture/output" 2>&1
grep -Fq ', unsigned;' "$fixture/output"
[[ ! -s "$EVENTS" ]] || fail
echo 'PASS installer package: system domain and logout, root-owned payload, user and root steps, migration'

#!/bin/bash
set -euo pipefail
fail() { echo "FAIL ${BASH_SOURCE[1]##*/}:${BASH_LINENO[0]}" >&2; exit 1; }
cd "$(dirname "$0")/../.."
fixture=$(mktemp -d "${TMPDIR:-/tmp}/inkflow-install-tests.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
repo="$fixture/repo"
mkdir -p "$repo/macOS/scripts" "$repo/build/InkFlow.app/Contents/MacOS" \
  "$repo/build/InkFlow.app/Contents/Frameworks" "$fixture/bin" "$fixture/home"
cp macOS/scripts/install.sh macOS/scripts/verify-developer-id.sh macOS/scripts/sparkle-signing.sh "$repo/macOS/scripts/"
source "$repo/macOS/scripts/sparkle-signing.sh"
while IFS= read -r component; do mkdir -p "$component"; done < <(sparkle_components "$repo/build/InkFlow.app")
sed -i '' "s|/bin/ps -p|$fixture/bin/ps -p|" "$repo/macOS/scripts/install.sh"
sed -i '' "s|^library=/Library\$|library=$fixture/Library|" "$repo/macOS/scripts/install.sh"
cp macOS/Info.plist macOS/DeveloperID.entitlements macOS/Debug.entitlements "$repo/macOS/"
printf executable > "$repo/build/InkFlow.app/Contents/MacOS/InkFlow"
printf worker > "$repo/build/InkFlow.app/Contents/MacOS/InkFlowDictionaryWorker"
printf updater > "$repo/build/InkFlow.app/Contents/MacOS/InkFlowUpdater"
printf rime > "$repo/build/InkFlow.app/Contents/Frameworks/librime.1.dylib"
cp macOS/Info.plist "$repo/build/InkFlow.app/Contents/Info.plist"
plutil -replace CFBundleVersion -string 7 "$repo/build/InkFlow.app/Contents/Info.plist"
chmod +x "$repo/build/InkFlow.app/Contents/MacOS/"*
cat > "$repo/macOS/scripts/register.sh" <<'STUB'
set -e
echo "register:$1:$2" >> "$EVENTS"
if [[ "$2" == --prepare-update ]]; then
  [[ "${LIFECYCLE_FAILURE:-}" != prepare ]] || exit 1
  [[ ! -f "$1/old-marker" ]] || echo old-intact-before-stop >> "$EVENTS"
  echo "expected-build:$4" >> "$EVENTS"
  printf 'fixture lifecycle snapshot\n' > "$3"
elif [[ "$2" == --finish-update ]]; then
  [[ ! -f "$1/old-marker" ]] || exit 1
  [[ "${LIFECYCLE_FAILURE:-}" != finish ]] || exit 1
  echo "legacy_present_at_finish=$([[ -e "$HOME/Library/Input Methods/InkFlow.app" ]] && echo 1 || echo 0)" >> "$EVENTS"
  if [[ "${INPUT_SOURCE_UNCONFIRMED:-}" == 1 ]]; then
    echo 'input_source_state_restored=unconfirmed'
  else
    echo 'input_source_state_restored=1'
  fi
else
  exit 99
fi
STUB
cat > "$repo/build/register-input-source" <<'STUB'
#!/bin/bash
# Fixture models the helper's exchanged slots; real atomic semantics are covered
# by InputSourceLifecycleTests using the shared replacement primitive.
[[ "${AS_ROOT:-}" == 1 && "$2" == --commit-update ]] || exit 99
echo "commit:$1:$3:$4" >> "$EVENTS"
echo "legacy_present_at_swap=$([[ -e "$HOME/Library/Input Methods/InkFlow.app" ]] && echo 1 || echo 0)" >> "$EVENTS"
[[ "${REPLACE_FAILURE:-}" != before-candidate ]] || exit 1
stage=$(dirname "$3")
if [[ -e "$1" ]]; then /bin/mv "$1" "$stage/old"; fi
/bin/mv "$3" "$1"
if [[ -e "$stage/old" ]]; then /bin/mv "$stage/old" "$3"; fi
[[ "${REPLACE_FAILURE:-}" != after-candidate ]] || exit 1
STUB
cat > "$fixture/bin/sudo" <<'STUB'
#!/bin/bash
echo "sudo:$*" >> "$EVENTS"
AS_ROOT=1 exec "$@"
STUB
cat > "$fixture/bin/chown" <<'STUB'
#!/bin/bash
echo "chown:$*" >> "$EVENTS"
STUB
cat > "$fixture/bin/pkgutil" <<'STUB'
#!/bin/bash
echo "pkgutil:$*" >> "$EVENTS"
STUB
cat > "$fixture/bin/ps" <<'STUB'
#!/bin/bash
[[ "${DESKTOP_DENIED:-0}" != 1 ]] || exit 1
STUB
cat > "$repo/macOS/scripts/refresh-menu.sh" <<'STUB'
echo refresh >> "$EVENTS"
STUB
cat > "$fixture/bin/security" <<'STUB'
#!/bin/bash
if [[ "$1 $2" == 'find-identity -v' ]]; then
  name='Developer ID Application: Fixture (T7976FL2LP)'
  [[ "${IDENTITY_KIND:-developer-id}" != development ]] || name='Apple Development: Fixture (T7976FL2LP)'
  printf '  1) %s "%s"\n' "$TEST_IDENTITY" "$name"
elif [[ "$1" == find-certificate ]]; then
  printf '%s\n' '-----BEGIN CERTIFICATE-----' fixture '-----END CERTIFICATE-----'
else exit 99
fi
STUB
cat > "$fixture/bin/openssl" <<'STUB'
#!/bin/bash
if [[ "$*" == *-fingerprint* ]]; then
  printf 'sha1 Fingerprint=%s\n' "$(sed 's/../&:/g;s/:$//' <<< "$TEST_IDENTITY")"
else
  printf 'organizationalUnitName = %s\n' "${CERT_TEAM:-T7976FL2LP}"
fi
STUB
cat > "$fixture/bin/codesign" <<'STUB'
#!/bin/bash
echo "codesign:$*" >> "$EVENTS"
if [[ "$1" == --verify ]]; then
  case "${!#}" in
    */build/InkFlow.app) phase=source ;;
    */io.damao.inkflow.installer/InkFlow.app) phase=staged ;;
    */Library/Input\ Methods/InkFlow.app) phase=installed ;;
    */Contents/Frameworks/Sparkle.framework*) phase=sparkle ;;
    *) exit 99 ;;
  esac
  if [[ "${VERIFY_FAILURE:-}" == "$phase" ]]; then
    echo "verification-rejected:$phase" >> "$EVENTS"
    exit 1
  fi
fi
if [[ "$1" == -dvvv ]]; then
  printf 'Authority=%s: Fixture\nTeamIdentifier=%s\nIdentifier=io.damao.inputmethod.inkflow\n' \
    "${SIGNED_AUTHORITY:-Developer ID Application}" "${SIGNED_TEAM:-T7976FL2LP}" >&2
fi
STUB
cat > "$fixture/bin/ditto" <<'STUB'
#!/bin/bash
if [[ "${DITTO_FAILURE:-}" == before-stage-copy && "$2" == */io.damao.inkflow.installer/InkFlow.app ]]; then
  exit 1
fi
/usr/bin/ditto "$@"
STUB
cat > "$fixture/bin/mv" <<'STUB'
#!/bin/bash
echo 'FAIL: installation must delegate replacement to the atomic helper' >&2
exit 99
STUB
chmod +x "$fixture/bin/"* "$repo/macOS/scripts/"*.sh "$repo/build/register-input-source"
export TEST_IDENTITY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
export EVENTS="$fixture/events" HOME="$fixture/home" PATH="$fixture/bin:$PATH"
install() { (cd "$repo" && INKFLOW_SIGN_IDENTITY="$TEST_IDENTITY" bash macOS/scripts/install.sh "$@"); }
assert_no_persistent_backups() {
  local backups=("$repo/build/backups"/installation.*)
  [[ ${#backups[@]} -eq 0 ]] || fail
}
shopt -s nullglob
library="$fixture/Library"
target="$library/Input Methods/InkFlow.app"
stage="$library/Application Support/io.damao.inkflow.installer"
legacy="$HOME/Library/Input Methods/InkFlow.app"
data="$HOME/Library/Application Support/InkFlow/dictionary.db"
mkdir -p "$(dirname "$data")"
printf 'personal data\n' > "$data"
install_old() {
  rm -rf "$target" "$legacy"
  mkdir -p "$target/Contents" "$legacy/Contents"
  printf old > "$target/old-marker"
}
installed_new() {
  [[ ! -e "$target/old-marker" && -x "$target/Contents/MacOS/InkFlow" ]] || fail
}
installed_old() {
  [[ -f "$target/old-marker" && ! -e "$stage" ]] || fail
}

if install > "$fixture/output" 2>&1; then exit 1; fi
grep -Fq 'Usage: install.sh --developer-id | --debug (development debugging only)' "$fixture/output"

: > "$EVENTS"
if IDENTITY_KIND=development install --developer-id > "$fixture/output" 2>&1; then exit 1; fi
grep -Fq 'not an available valid Developer ID Application' "$fixture/output"
[[ ! -s "$EVENTS" && ! -e "$target" ]] || fail

: > "$EVENTS"
if CERT_TEAM=WRONGTEAM install --developer-id > "$fixture/output" 2>&1; then exit 1; fi
grep -Fq 'OU does not match the InkFlow team.' "$fixture/output"
[[ ! -s "$EVENTS" && ! -e "$target" ]] || fail

: > "$EVENTS"
if SIGNED_AUTHORITY='Apple Development' install --developer-id > "$fixture/output" 2>&1; then exit 1; fi
grep -Fq 'Expected Developer ID Application signature.' "$fixture/output"
[[ ! -e "$target" ]] || fail
! grep -q '^register:\|^sudo:' "$EVENTS" || fail

helper="$repo/build/InkFlow.app/Contents/MacOS/InkFlowUpdater"
/bin/mv "$helper" "$helper.away"
: > "$EVENTS"
! install --developer-id > "$fixture/output" 2>&1 || fail
grep -Fq 'Missing update helper' "$fixture/output"
[[ ! -e "$target" ]] || fail
! grep -q '^register:\|^sudo:' "$EVENTS" || fail
/bin/mv "$helper.away" "$helper"

: > "$EVENTS"
install --developer-id > "$fixture/output" 2>&1
installed_new
physical_helper="$(cd "$repo" && pwd)/build/InkFlow.app/Contents/MacOS/InkFlowUpdater"
grep -Fxq "codesign:--force --options runtime --timestamp --sign $TEST_IDENTITY $physical_helper" "$EVENTS" || fail
! grep -q 'LaunchDaemons\|launchctl' "$EVENTS" || fail
[[ ! -e "$stage" ]] || fail
cmp "$repo/build/InkFlow.app/Contents/MacOS/InkFlow" "$target/Contents/MacOS/InkFlow"
grep -Fq '请注销并重新登录一次' "$fixture/output"
grep -Fxq 'expected-build:7' "$EVENTS"
cat > "$fixture/expected" <<EXPECTED
sudo:rm -rf $stage
sudo:mkdir -p -m 755 $stage $library/Input Methods
sudo:ditto $(cd "$repo" && pwd)/build/InkFlow.app $stage/InkFlow.app
sudo:chown -R root:wheel $stage
sudo:chmod -R go-w $stage
sudo:cp build/register-input-source $stage/register-input-source
sudo:$stage/register-input-source $target --commit-update $stage/InkFlow.app 7
sudo:rm -rf $stage
EXPECTED
grep '^sudo:' "$EVENTS" > "$fixture/actual"
diff "$fixture/actual" "$fixture/expected" >&2 || fail
grep -Fxq "chown:-R root:wheel $stage" "$EVENTS"
grep -Fxq "commit:$target:$stage/InkFlow.app:7" "$EVENTS"
assert_no_persistent_backups

install_old
: > "$EVENTS"
! DITTO_FAILURE=before-stage-copy install --developer-id > "$fixture/output" 2>&1 || fail
installed_old
[[ -d "$legacy" ]] || fail
! grep -q '^register:\|^commit:\|^pkgutil:' "$EVENTS" || fail
assert_no_persistent_backups

install_old
: > "$EVENTS"
! REPLACE_FAILURE=before-candidate install --developer-id > "$fixture/output" 2>&1 || fail
installed_old
[[ -d "$legacy" ]] || fail
! grep -q '^pkgutil:\|:--finish-update' "$EVENTS" || fail
assert_no_persistent_backups

for phase in source staged installed; do
  install_old
  : > "$EVENTS"
  if VERIFY_FAILURE="$phase" install --developer-id > "$fixture/output" 2>&1; then
    echo "FAIL: accepted $phase signature verification failure" >&2
    exit 1
  fi
  grep -Fxq "verification-rejected:$phase" "$EVENTS"
  ! grep -Fq 'Installed' "$fixture/output" || fail
  ! grep -Fq ':--finish-update' "$EVENTS" || fail
  ! grep -Fxq refresh "$EVENTS" || fail
  [[ ! -e "$stage" ]] || fail
  if [[ "$phase" == installed ]]; then
    [[ ! -e "$target/old-marker" && ! -e "$legacy" ]] || fail
    grep -Fxq old-intact-before-stop "$EVENTS"
    grep -Fq ':--prepare-update' "$EVENTS"
  else
    installed_old
    [[ -d "$legacy" ]] || fail
    ! grep -q '^register:\|^commit:' "$EVENTS" || fail
  fi
done

install_old
: > "$EVENTS"
! REPLACE_FAILURE=after-candidate install --developer-id > "$fixture/output" 2>&1 || fail
[[ -e "$target" && ! -e "$target/old-marker" && ! -e "$stage" && -d "$legacy" ]] || fail
! grep -q '^pkgutil:' "$EVENTS" || fail

install_old
: > "$EVENTS"
! LIFECYCLE_FAILURE=prepare install --developer-id > "$fixture/output" 2>&1 || fail
installed_old
[[ -d "$legacy" ]] || fail
! grep -Fq 'Installed and verified' "$fixture/output" || fail

: > "$EVENTS"
! DESKTOP_DENIED=1 install --developer-id > "$fixture/output" 2>&1 || fail
[[ ! -s "$EVENTS" ]] || fail
installed_old
grep -Fq 'state is unknown' "$fixture/output"

! LIFECYCLE_FAILURE=finish install --developer-id > "$fixture/output" 2>&1 || fail
installed_new
[[ ! -e "$stage" && ! -e "$legacy" ]] || fail
grep -Fq 'old-intact-before-stop' "$EVENTS"
! grep -Fq 'Installed and verified' "$fixture/output" || fail

install_old
: > "$EVENTS"
install --developer-id > "$fixture/output" 2>&1
installed_new
cmp "$repo/build/InkFlow.app/Contents/MacOS/InkFlow" "$target/Contents/MacOS/InkFlow"
cat > "$fixture/expected" <<EXPECTED
register:$target:--prepare-update
commit:$target:$stage/InkFlow.app:7
pkgutil:--forget io.damao.inputmethod.inkflow.pkg --volume $HOME
register:$target:--finish-update
EXPECTED
[[ "$(grep -E '^(register|commit|pkgutil):' "$EVENTS")" == "$(<"$fixture/expected")" ]] || fail
grep -Fxq 'legacy_present_at_swap=1' "$EVENTS"
grep -Fxq 'legacy_present_at_finish=0' "$EVENTS"
[[ ! -e "$legacy" && ! -e "$stage" ]] || fail
if grep -Fxq refresh "$EVENTS"; then
  echo 'FAIL: routine update restarted the input menu agent' >&2
  exit 1
fi
grep -Fq '原输入源状态已恢复' "$fixture/output"
! grep -Fq '请注销并重新登录一次' "$fixture/output" || fail
assert_no_persistent_backups

: > "$EVENTS"
INPUT_SOURCE_UNCONFIRMED=1 install --developer-id > "$fixture/output" 2>&1
[[ -x "$target/Contents/MacOS/InkFlow" ]] || fail
grep -Fq 'Installed and verified fresh process' "$fixture/output"
grep -Fq '编辑中确认已添加墨流拼音' "$fixture/output"
! grep -Fq '原输入源状态已恢复' "$fixture/output" || fail
[[ ! -e "$stage" ]] || fail
assert_no_persistent_backups
[[ "$(<"$data")" == 'personal data' ]] || fail
[[ -z "$(ls -A "$(dirname "$data")" | grep -v '^dictionary.db$')" ]] || fail

cp macOS/scripts/register.sh "$repo/macOS/scripts/register.sh"
sed -i '' "s|/bin/ps -p|$fixture/bin/ps -p|" "$repo/macOS/scripts/register.sh"
cat > "$repo/macOS/scripts/swift-package.sh" <<'STUB'
build_swift_product() { echo compiler >> "$EVENTS"; }
STUB
cat > "$repo/build/register-input-source" <<'STUB'
#!/bin/bash
[[ "$2" == --verify-enabled ]] || exit 99
echo readonly-query >> "$EVENTS"
echo 'parent_enabled=unconfirmed'
echo 'Connection invalid' >&2
STUB
chmod +x "$repo/build/register-input-source"
: > "$EVENTS"
if DESKTOP_DENIED=1 bash "$repo/macOS/scripts/register.sh" ignored --verify-enabled > "$fixture/output" 2>&1; then exit 1; fi
[[ ! -s "$EVENTS" ]] || fail
if bash "$repo/macOS/scripts/register.sh" ignored --verify-enabled > "$fixture/output" 2>&1; then exit 1; fi
grep -Fq 'enabled state is unknown' "$fixture/output"
grep -Fq readonly-query "$EVENTS"
grep -Fq '"/Library/Input Methods/InkFlow.app"' macOS/scripts/register.sh
echo 'PASS install: /Library staging, sudo scope, per-user copy migrated after the swap, stage removed, failures safe'

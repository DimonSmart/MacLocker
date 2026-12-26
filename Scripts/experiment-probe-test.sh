#!/bin/bash
# Portable mocked preflight checks. No system account or device is touched.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
probe="$here/experiment-probe.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"

cat > "$tmp/bin/mock" <<'MOCK'
#!/bin/bash
case "${0##*/}" in
  uname) case "$1" in -s) echo "${MOCK_OS:-Darwin}";; -m) echo arm64;; *) exit 88;; esac;;
  id)
    case "$*" in
      -u) echo "${MOCK_OPERATOR_UID:-501}";;
      -Gn) echo "${MOCK_OPERATOR_GROUPS:-staff admin}";;
      '-Gn maclocker-test')
        [[ ${MOCK_CHILD_LOOKUP:-yes} == yes ]] || exit 1
        echo "${MOCK_CHILD_GROUPS:-staff}";;
      *) exit 88;;
    esac;;
  sw_vers) case "$1" in -productVersion) echo 15.7;; -buildVersion) echo 24G000;; *) exit 88;; esac;;
  xcodebuild) [[ $1 == -version ]] || exit 88; echo 'Xcode 16.4';;
  dscl)
    [[ "$*" == '. -read /Users/maclocker-test UniqueID' ]] || exit 88
    [[ ${MOCK_CHILD_EXISTS:-yes} == yes ]] || exit 1
    echo "UniqueID: ${MOCK_CHILD_UID:-502}";;
  stat) [[ "$*" == '-f %u /dev/console' ]] || exit 88; echo "${MOCK_CONSOLE_UID:-501}";;
  fdesetup) [[ $1 == status ]] || exit 88; echo 'FileVault is On.';;
  sysadminctl) [[ "$*" == '-secureTokenStatus maclocker-test' ]] || exit 88; echo 'PRIVATE_DEVICE_NAME: ENABLED for PRIVATE_ACCOUNT_NAME' >&2;;
  system_profiler) printf '    State: On\n    Address: PRIVATE_MAC_ADDRESS\n    Devices: PRIVATE_DEVICE_NAME\n';;
  *) exit 88;;
esac
MOCK
chmod +x "$tmp/bin/mock"
for cmd in uname id sw_vers xcodebuild dscl stat fdesetup sysadminctl system_profiler; do
  ln -s mock "$tmp/bin/$cmd"
done
export PATH="$tmp/bin:$PATH"

run() {
  local expected=$1 pattern=$2; shift 2
  local output actual=0
  output=$(env "$@" "$probe" 2>&1) || actual=$?
  if [[ "$actual" != "$expected" ]] || ! grep -Fq "$pattern" <<< "$output"; then
    printf 'FAIL: expected %s / %s; got %s\n%s\n' "$expected" "$pattern" "$actual" "$output" >&2
    exit 1
  fi
  if grep -Fq PRIVATE_ <<< "$output"; then
    echo 'FAIL: private mock device/account data leaked' >&2; exit 1
  fi
  printf 'PASS: %s\n' "$pattern"
}
run 0 'prerequisites only'
run 0 'Primary console user: disposable test account' MOCK_CONSOLE_UID=502
run 0 'Primary console user: other/none/unknown' MOCK_CONSOLE_UID=0
run 69 'requires macOS' MOCK_OS=Linux
run 77 'without sudo' MOCK_OPERATOR_UID=0
run 77 'separate local administrator' MOCK_OPERATOR_GROUPS=staff
run 78 'missing or ineligible' MOCK_CHILD_EXISTS=no
run 78 'missing or ineligible' MOCK_CHILD_UID=500
run 78 'missing or ineligible' MOCK_CHILD_UID=501
run 78 'membership could not be established' MOCK_CHILD_LOOKUP=no
run 77 'test account is an administrator' MOCK_CHILD_GROUPS='staff admin'
# Verify non-test name cannot be queried (argument guard before account access).
actual=0
output=$("$probe" actual-child 2>&1) || actual=$?
if [[ "$actual" != 64 ]] || ! grep -Fq "Only the disposable account" <<< "$output"; then
  echo 'FAIL: accepted nondisposable account argument or attempted to inspect it' >&2; exit 1
fi
echo 'PASS: rejects nondisposable account argument'
echo '12 mocked cases passed; this is not physical-device verification.'

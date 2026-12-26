#!/bin/bash
# Read-only preparation check, deliberately no sudo, no radio changes, no account writes.
# Output avoids actual account names, addresses, identifiers, credentials or recovery keys.
set -u
export LC_ALL=C

usage() {
  cat <<'HELP'
Usage: Scripts/experiment-probe.sh [maclocker-test]
Run from an administrator's normal macOS login session (not as root).
The optional name must be a dedicated throwaway local standard test account.
This check never changes accounts, FileVault, preferences, services or radios.
It only reports observations; it cannot certify that account restrictions work.
HELP
}

if [[ ${1:-} == --help || ${1:-} == -h ]]; then usage; exit 0; fi
if [[ $# -gt 1 ]]; then usage >&2; exit 64; fi
if [[ $(uname -s) != Darwin ]]; then
  echo 'This read-only experiment probe requires macOS.' >&2
  exit 69
fi
if [[ $(id -u) == 0 ]]; then
  echo 'Run from the parent administrator account without sudo.' >&2
  exit 77
fi
account=${1:-maclocker-test}
if [[ "$account" != maclocker-test ]]; then
  echo 'Only the disposable account named maclocker-test is accepted by this probe.' >&2
  exit 64
fi

printf 'UTC: %s\n' "$(date -u +%FT%TZ)"
printf 'macOS: %s (%s)\n' "$(sw_vers -productVersion)" "$(sw_vers -buildVersion)"
printf 'CPU architecture: %s\n' "$(uname -m)"
if command -v xcodebuild >/dev/null 2>&1; then
  version=$(xcodebuild -version 2>/dev/null | head -n 1)
  [[ -n "$version" ]] && printf 'Xcode: %s\n' "$version" || echo 'Xcode: unavailable/not selected'
else
  echo 'Xcode: unavailable'
fi

# id reports effective memberships, including membership beyond direct directory entries.
operator_admin=no
if id -Gn 2>/dev/null | tr ' ' '\n' | grep -Fxq admin; then operator_admin=yes; fi
printf 'Operator is admin: %s\n' "$operator_admin"
if [[ "$operator_admin" != yes ]]; then
  echo 'STOP: a separate local administrator account is required.' >&2
  exit 77
fi

# Restrict the preflight to the local directory and the fixed disposable user.
uid_line=$(dscl . -read "/Users/$account" UniqueID 2>/dev/null || true)
test_uid=${uid_line#UniqueID: }
if ! [[ "$test_uid" =~ ^[0-9]+$ ]] || [[ "$test_uid" -lt 501 || "$test_uid" == "$(id -u)" ]]; then
  echo 'Disposable local standard account: missing or ineligible'
  echo 'Create maclocker-test manually in System Settings (Standard); do not reuse an existing family account.' >&2
  exit 78
fi
if ! groups=$(id -Gn "$account" 2>/dev/null); then
  echo 'STOP: account membership could not be established.' >&2
  exit 78
fi
if printf '%s\n' "$groups" | tr ' ' '\n' | grep -Fxq admin; then
  echo 'STOP: disposable test account is an administrator.' >&2
  exit 77
fi
echo 'Disposable local account: present, non-admin, distinct from operator'
console_uid=$(stat -f %u /dev/console 2>/dev/null || true)
case "$console_uid" in
  "$(id -u)") echo 'Primary console user: operator';;
  "$test_uid") echo 'Primary console user: disposable test account';;
  *) echo 'Primary console user: other/none/unknown';;
esac

fv=$(fdesetup status 2>/dev/null || true)
case "$fv" in
  *'FileVault is On'*) echo 'FileVault: on';;
  *'FileVault is Off'*) echo 'FileVault: off';;
  *) echo 'FileVault: unknown';;
esac
# secureTokenStatus is read-only. Report only the status, not its raw output.
st=$(sysadminctl -secureTokenStatus "$account" 2>&1 || true)
case "$st" in
  *'ENABLED'*) echo 'Disposable account secure token: enabled';;
  *'DISABLED'*) echo 'Disposable account secure token: disabled';;
  *) echo 'Disposable account secure token: unknown';;
esac

# system_profiler may contain MAC addresses and Bluetooth device names; discard everything
# except the explicit controller state if it is available. Lack of a result is not failure.
bluetooth=$(system_profiler SPBluetoothDataType -detailLevel mini 2>/dev/null | awk -F ': ' '/^[[:space:]]*State: (On|Off)$/ {print $2; exit}')
printf 'Bluetooth controller reported state: %s\n' "${bluetooth:-unknown}"
echo 'Touch ID, FileVault preboot authorization, BLE availability under user switching, and application privacy permissions: verify manually.'
echo 'Result: prerequisites only. Do not enable a real restriction until recovery has been rehearsed.'

#!/usr/bin/env bash
# Tests for the helpers in lib.sh. Run: bash ec2/test_lib.sh
set -uo pipefail

lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
export RATTLE_CONFIG=/dev/null

# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

failures=0

pass() { echo "PASS $1"; }
fail() {
  echo "FAIL $1: $2"
  failures=$((failures + 1))
}

expect_eq() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "expected '$3', got '$2'"; fi
}

expect_status() {
  if [[ "$2" -eq "$3" ]]; then pass "$1"; else fail "$1" "expected exit $3, got $2"; fi
}

RATTLE_ACCOUNT=123456789012
check_account 123456789012 2>/dev/null
expect_status "check_account accepts RATTLE_ACCOUNT" $? 0
check_account 111111111111 2>/dev/null
expect_status "check_account rejects another account" $? 1
unset RATTLE_ACCOUNT
check_account 111111111111 2>/dev/null
expect_status "check_account accepts any account without RATTLE_ACCOUNT" $? 0

expect_eq "subnet_id reads RATTLE_SUBNET_ID" "$(RATTLE_SUBNET_ID=subnet-9 subnet_id)" subnet-9
err=$(unset RATTLE_SUBNET_ID; subnet_id 2>&1 >/dev/null)
expect_status "subnet_id without RATTLE_SUBNET_ID fails" $? 1
if [[ "$err" == *RATTLE_SUBNET_ID* ]]; then pass "subnet_id names the missing setting"; else fail "subnet_id names the missing setting" "$err"; fi
expect_eq "security_group_id reads RATTLE_SECURITY_GROUP_ID" "$(RATTLE_SECURITY_GROUP_ID=sg-9 security_group_id)" sg-9
(unset RATTLE_SECURITY_GROUP_ID; security_group_id) >/dev/null 2>&1
expect_status "security_group_id without RATTLE_SECURITY_GROUP_ID fails" $? 1

config=$(mktemp)
echo 'RATTLE_SUBNET_ID=subnet-from-file' >"$config"
expect_eq "lib.sh reads settings from RATTLE_CONFIG" \
  "$(RATTLE_CONFIG=$config bash -c 'source "$1"; echo "$RATTLE_SUBNET_ID"' _ "$lib")" subnet-from-file
rm -f "$config"

expect_eq "bootstrap_status ok" "$(bootstrap_status $'boot\nRATTLE_BOOTSTRAP=ok\n')" ok
expect_eq "bootstrap_status failed" "$(bootstrap_status 'RATTLE_BOOTSTRAP=failed')" failed
expect_eq "bootstrap_status empty" "$(bootstrap_status '')" unknown
expect_eq "bootstrap_status no status line" "$(bootstrap_status 'login:')" unknown
expect_eq "bootstrap_status last line wins" "$(bootstrap_status $'RATTLE_BOOTSTRAP=failed\nRATTLE_BOOTSTRAP=ok')" ok

expect_eq "single_instance one id" "$(single_instance i-1)" i-1
single_instance 2>/dev/null
expect_status "single_instance none" $? 1
err=$(single_instance i-1 i-2 2>&1 >/dev/null)
status=$?
expect_status "single_instance several" "$status" 1
if [[ "$err" == *"i-1 i-2"* ]]; then pass "single_instance lists the ids"; else fail "single_instance lists the ids" "$err"; fi

real_home=$HOME
HOME=$(mktemp -d)
mkdir -p "$HOME/.ssh"
unset RATTLE_SSH_KEY
find_ssh_key >/dev/null 2>&1
expect_status "find_ssh_key with no key" $? 1
touch "$HOME/.ssh/id_rsa.pub"
expect_eq "find_ssh_key falls back to rsa" "$(find_ssh_key)" "$HOME/.ssh/id_rsa.pub"
touch "$HOME/.ssh/id_ed25519.pub"
expect_eq "find_ssh_key prefers ed25519" "$(find_ssh_key)" "$HOME/.ssh/id_ed25519.pub"
touch "$HOME/custom.pub"
expect_eq "find_ssh_key honours RATTLE_SSH_KEY" "$(RATTLE_SSH_KEY="$HOME/custom.pub" find_ssh_key)" "$HOME/custom.pub"
RATTLE_SSH_KEY="$HOME/missing.pub" find_ssh_key >/dev/null 2>&1
expect_status "find_ssh_key rejects a missing RATTLE_SSH_KEY" $? 1
printf 'ssh-ed25519 AAAA x@y\n' >"$HOME/plain.pub"
expect_eq "ssh_key_line quotes the key" "$(ssh_key_line "$HOME/plain.pub")" "'ssh-ed25519 AAAA x@y'"
printf "ssh-ed25519 AAAA it's: me\nsecond-line\n" >"$HOME/odd.pub"
expect_eq "ssh_key_line keeps the first line and escapes quotes" "$(ssh_key_line "$HOME/odd.pub")" "'ssh-ed25519 AAAA it''s: me'"
printf 'garbage\n' >"$HOME/bad.pub"
ssh_key_line "$HOME/bad.pub" >/dev/null 2>&1
expect_status "ssh_key_line rejects a non-SSH key" $? 1
rm -rf "$HOME"
HOME=$real_home

if [[ $failures -gt 0 ]]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"

#!/usr/bin/env bash
# Tests build-base.sh finish against a stub aws CLI: it must never make an image unless the
# build reported ok. Run: bash ec2/test_build_base.sh
set -uo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
stub_dir=$(mktemp -d)
trap 'rm -rf "$stub_dir"' EXIT

# Answers come from FAKE_* variables; every mutating call is logged to $stub_dir/mutations
cat >"$stub_dir/aws" <<'EOF'
#!/usr/bin/env bash
args="$*"
case "$args" in
  *"sts get-caller-identity"*) echo 123456789012 ;;
  *"describe-instances --instance-ids"*"Key=='project'"*) printf '%b\n' "${FAKE_TAGS:-rattle\tbase-build\tNone}" ;;
  *"describe-images"*) echo None ;;
  *"describe-instances --filters"*) echo "$FAKE_IDS" ;;
  *"describe-instances"*State.Name*) echo "$FAKE_STATE" ;;
  *"describe-instances"*PublicIpAddress*) echo "${FAKE_ADDRESS:-10.0.1.5}" ;;
  *"ssm get-parameter"*) echo ami-ubuntu ;;
  *"run-instances --dry-run"*) echo "An error occurred (DryRunOperation)" >&2; exit 254 ;;
  *"run-instances --image-id"*) echo i-new ;;
  *"wait instance-running"*) ;;
  *"get-console-output"*) printf '%s\n' "$FAKE_CONSOLE" ;;
  *"create-image"* | *"terminate-instances"* | *"stop-instances"*) echo "$args" >>"$STUB_DIR/mutations"; exit 1 ;;
  *) echo "unexpected aws call: $args" >&2; exit 3 ;;
esac
EOF
chmod +x "$stub_dir/aws"
export PATH="$stub_dir:$PATH" STUB_DIR="$stub_dir"
export RATTLE_CONFIG=/dev/null RATTLE_REGION=us-east-1 RATTLE_SUBNET_ID=subnet-1 RATTLE_SECURITY_GROUP_ID=sg-1

failures=0
run_finish() {
  rm -f "$stub_dir/mutations"
  output=$(bash "$script_dir/build-base.sh" finish "$@" 2>&1)
  status=$?
}
check() {
  local name=$1 want_status=$2 want_text=$3
  if [[ $status -eq $want_status && "$output" == *"$want_text"* && ! -e "$stub_dir/mutations" ]]; then
    echo "PASS $name"
  else
    echo "FAIL $name: exit $status, output: $output, mutations: $(cat "$stub_dir/mutations" 2>/dev/null)"
    failures=$((failures + 1))
  fi
}

export FAKE_IDS=i-abc FAKE_CONSOLE=""
for state in pending running stopping; do
  FAKE_STATE=$state run_finish
  check "finish while $state changes nothing" 0 "Still building"
done

FAKE_STATE=stopped FAKE_CONSOLE="login:" run_finish
check "finish with no status line refuses" 1 "--assume-ok"

FAKE_STATE=stopped FAKE_CONSOLE="RATTLE_BOOTSTRAP=failed" run_finish
check "finish after a failed build refuses" 1 "status 'failed'"

FAKE_IDS="i-abc i-def" FAKE_STATE=stopped run_finish
check "finish with two build instances refuses" 1 "Several instances match: i-abc i-def"

FAKE_STATE=running run_finish --assume-ok
check "finish --assume-ok while running changes nothing" 0 "Still building"

FAKE_STATE=stopped FAKE_CONSOLE="login:" run_finish
check "inspection instructions stop the instance again" 1 "sudo shutdown -h +60"

rm -f "$stub_dir/mutations"
output=$(FAKE_TAGS='rattle\tbox-instance\tsully' bash "$script_dir/build-base.sh" discard --instance-id i-x 2>&1)
status=$?
check "discard refuses an instance that is not a base build" 1 "not a Rattle base build"

key=$(mktemp)
printf "ssh-ed25519 AAAA it's: me\nsecond-line\n" >"$key"
ud=$(RATTLE_SSH_KEY=$key bash "$script_dir/build-base.sh" start --commit 3237c1496bb7566637d2bacf51c67d8c984d4e56 --print-user-data)
if python3 -c '
import sys, yaml
d = yaml.safe_load(sys.stdin)
assert d["ssh_authorized_keys"] == ["ssh-ed25519 AAAA it'"'"'s: me"], d["ssh_authorized_keys"]
assert any("+780" in " ".join(map(str, c)) for c in d["bootcmd"]), d.get("bootcmd")
' <<<"$ud"; then echo "PASS user data quotes the key and has a shutdown backstop"; else echo "FAIL user data"; failures=$((failures + 1)); fi
rm -f "$key"

key=$(mktemp)
echo "ssh-ed25519 AAAATEST sully" >"$key"
rm -f "$stub_dir/mutations"
output=$(RATTLE_SSH_KEY=$key bash "$script_dir/build-base.sh" start --commit 3237c1496bb7566637d2bacf51c67d8c984d4e56 2>&1)
status=$?
check "start exits cleanly after launching" 0 "Started i-new (10.0.1.5)"
if [[ "$output" == *"unbound variable"* ]]; then echo "FAIL start cleanup: $output"; failures=$((failures + 1)); fi

output=$(FAKE_ADDRESS=54.1.2.3 RATTLE_SSH_KEY=$key bash "$script_dir/build-base.sh" start --commit 3237c1496bb7566637d2bacf51c67d8c984d4e56 2>&1)
status=$?
check "start reports the public address when there is one" 0 "Started i-new (54.1.2.3)"

output=$(RATTLE_SUBNET_ID="" RATTLE_SSH_KEY=$key bash "$script_dir/build-base.sh" start --commit 3237c1496bb7566637d2bacf51c67d8c984d4e56 2>&1)
status=$?
check "start without RATTLE_SUBNET_ID launches nothing" 1 "RATTLE_SUBNET_ID"
rm -f "$key"

if grep -q "DPkg::Lock::Timeout" "$script_dir/bootstrap.sh"; then echo "PASS bootstrap waits for the apt lock"; else echo "FAIL bootstrap waits for the apt lock"; failures=$((failures + 1)); fi

if [[ $failures -gt 0 ]]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"

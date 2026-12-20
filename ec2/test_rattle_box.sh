#!/usr/bin/env bash
# Tests rattle-box against a stub aws CLI. Run: bash ec2/test_rattle_box.sh
set -uo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
stub_dir=$(mktemp -d)
trap 'rm -rf "$stub_dir"' EXIT

# Every call is logged to $STUB_DIR/calls, every mutating call also to $STUB_DIR/mutations
cat >"$stub_dir/aws" <<'EOF'
#!/usr/bin/env bash
args="$*"
echo "$args" >>"$STUB_DIR/calls"
case "$args" in
  *"sts get-caller-identity"*) echo 123456789012 ;;
  *"describe-instances --instance-ids"*"Key=='project'"*) printf '%b\n' "${FAKE_TAGS:-rattle\tbox-instance\tsully}" ;;
  *"describe-images"*) echo ami-1 ;;
  *"run-instances --dry-run"*)
    if [[ "${FAKE_DRYRUN:-}" == denied ]]; then echo "An error occurred (UnauthorizedOperation)" >&2; else echo "An error occurred (DryRunOperation)" >&2; fi
    exit 254 ;;
  *"describe-instances --filters"*"role,Values=box-instance"*"Name=tag:owner"*) echo "$FAKE_IDS" ;;
  *"describe-instances --filters"*"role,Values=box-instance"*) printf 'sully\ti-abc\trunning\tm7i.xlarge\t10.0.1.5\t2026-12-19T10:00:00+00:00\n' ;;
  *"run-instances --image-id"*) if [[ "${FAKE_LAUNCH:-}" == ok ]]; then echo i-new; else echo "$args" >>"$STUB_DIR/mutations"; exit 1; fi ;;
  *"wait instance-running"*) ;;
  *"describe-instances"*PublicIpAddress*) echo "${FAKE_ADDRESS:-10.0.1.9}" ;;
  *"run-instances"* | *"terminate-instances"* | *"start-instances"*) echo "$args" >>"$STUB_DIR/mutations"; exit 1 ;;
  *) echo "unexpected aws call: $args" >&2; exit 3 ;;
esac
EOF
chmod +x "$stub_dir/aws"
export PATH="$stub_dir:$PATH" STUB_DIR="$stub_dir"
export RATTLE_CONFIG=/dev/null RATTLE_REGION=us-east-1 RATTLE_SUBNET_ID=subnet-1 RATTLE_SECURITY_GROUP_ID=sg-1 RATTLE_OWNER=sully

home=$(mktemp -d)
mkdir -p "$home/.ssh"
echo "ssh-ed25519 AAAATEST sully" >"$home/.ssh/id_ed25519.pub"

failures=0
run_box() {
  rm -f "$stub_dir/calls" "$stub_dir/mutations"
  output=$(HOME=${RUN_HOME:-$home} bash "$script_dir/rattle-box" "$@" 2>&1)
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
check_no_aws() {
  if [[ -e "$stub_dir/calls" ]]; then
    echo "FAIL $1: called aws: $(cat "$stub_dir/calls")"
    failures=$((failures + 1))
  else
    echo "PASS $1"
  fi
}

run_box help
check "help prints usage" 0 "rattle-box up"
check_no_aws "help needs no AWS"

empty_home=$(mktemp -d)
RUN_HOME=$empty_home run_box up
check "up without an SSH key stops" 1 "No SSH public key found"
check_no_aws "up without an SSH key calls no AWS"

FAKE_IDS=i-abc run_box up
check "up with an existing box refuses" 1 "already have a box: i-abc"

FAKE_IDS="i-abc i-def" run_box ssh
check "ssh with two boxes refuses" 1 "Several instances match: i-abc i-def"

FAKE_IDS="" run_box down
check "down with no box refuses" 1 "No matching instance"

FAKE_IDS="" run_box list
check "list shows every box" 0 "sully"

RATTLE_OWNER='bad owner' run_box list
check "owner with a space is rejected" 1 "RATTLE_OWNER"

FAKE_IDS="" run_box up
if grep -q "run-instances --image-id" "$stub_dir/mutations" 2>/dev/null; then echo "PASS up launches after a successful dry run"; else echo "FAIL up launches after a successful dry run: exit $status, output: $output"; failures=$((failures + 1)); fi
if grep -q -- "--subnet-id subnet-1 --security-group-ids sg-1" "$stub_dir/mutations" 2>/dev/null; then echo "PASS up launches into RATTLE_SUBNET_ID with RATTLE_SECURITY_GROUP_ID"; else echo "FAIL up uses the network settings: $(cat "$stub_dir/mutations" 2>/dev/null)"; failures=$((failures + 1)); fi

FAKE_IDS="" FAKE_LAUNCH=ok run_box up
check "up exits cleanly after launching" 0 "Started i-new (10.0.1.9)"
if [[ "$output" == *"unbound variable"* ]]; then echo "FAIL up cleanup: $output"; failures=$((failures + 1)); fi

FAKE_IDS="" FAKE_DRYRUN=denied run_box up
check "up stops when the dry run is denied" 1 "Cannot launch"

FAKE_TAGS='rattle\tbox-instance\tother' run_box down --instance-id i-x
check "down refuses another owner's box" 1 "not your Rattle box"

bad_home=$(mktemp -d)
mkdir -p "$bad_home/.ssh"
echo garbage >"$bad_home/.ssh/id_ed25519.pub"
RUN_HOME=$bad_home run_box up
check "up rejects a non-SSH key file" 1 "does not look like an SSH public key"
check_no_aws "up with a bad key calls no AWS"

rm -rf "$home" "$empty_home" "$bad_home"
if [[ $failures -gt 0 ]]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"

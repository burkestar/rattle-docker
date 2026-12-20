#!/usr/bin/env bash
# Builds the Rattle base image: compiles the compiler on a 32 GiB instance that stops itself,
# then snapshots it. See README.md.
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$script_dir/lib.sh"

build_type=c7i.4xlarge
image_wait_seconds=7200

usage() {
  cat <<'EOF'
Usage:
  build-base.sh start   [--commit SHA] [--print-user-data]
  build-base.sh finish  [--instance-id ID] [--assume-ok]
  build-base.sh discard [--instance-id ID]

start    Launch the build instance. Rattle compiles for 4 to 6 hours, then the instance stops itself.
finish   Once it has stopped, save it as a rattle-base image and terminate it.
         --assume-ok: you read RATTLE_BOOTSTRAP=ok in /var/log/rattle-bootstrap.log yourself
         (use it when the console output has expired).
discard  Terminate the build instance without making an image.
EOF
}

user_data() {
  local key_line=$1 commit=$2
  cat <<EOF
#cloud-config
ssh_authorized_keys:
  - $key_line
# Every boot, even if the user data or bootstrap.sh breaks: never leave a c7i.4xlarge running
bootcmd:
  - [shutdown, -h, "+780", "Rattle base build backstop"]
write_files:
  - path: /opt/rattle-bootstrap.sh
    permissions: "0755"
    encoding: b64
    content: $(base64 <"$script_dir/bootstrap.sh" | tr -d '\n')
runcmd:
  - [bash, /opt/rattle-bootstrap.sh, "$commit"]
EOF
}

main_commit() {
  git ls-remote https://github.com/anthropics/rattle.git refs/heads/main | cut -f1
}

cmd_start() {
  local commit="" print_only=false key key_line ud id ip
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --commit) commit=$2; shift 2 ;;
      --print-user-data) print_only=true; shift ;;
      *) usage >&2; exit 2 ;;
    esac
  done
  key=$(find_ssh_key) || exit 1
  key_line=$(ssh_key_line "$key") || exit 1
  [[ -n "$commit" ]] || commit=$(main_commit)
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "Not a full commit SHA: $commit"

  if $print_only; then
    user_data "$key_line" "$commit"
    return
  fi

  rattle_auth_check
  local ami
  ami=$(ubuntu_ami)
  rattle_preflight "$ami" "$build_type"

  ud=$(mktemp)
  # Expanded now: $ud is local and gone by the time the EXIT trap runs
  # shellcheck disable=SC2064
  trap "rm -f '$ud'" EXIT
  user_data "$key_line" "$commit" >"$ud"

  id=$(rattle_aws ec2 run-instances \
    --image-id "$ami" \
    --instance-type "$build_type" \
    --subnet-id "$(subnet_id)" \
    --security-group-ids "$(security_group_id)" \
    --instance-initiated-shutdown-behavior stop \
    --metadata-options HttpTokens=required,HttpEndpoint=enabled \
    --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=100,VolumeType=gp3,DeleteOnTermination=true}' \
    --user-data "file://$ud" \
    --tag-specifications \
    "ResourceType=instance,Tags=[{Key=Name,Value=rattle-base-build},{Key=project,Value=rattle},{Key=role,Value=base-build},{Key=rattle_commit,Value=$commit}]" \
    "ResourceType=volume,Tags=[{Key=project,Value=rattle}]" \
    --query 'Instances[0].InstanceId')
  rattle_aws ec2 wait instance-running --instance-ids "$id"
  ip=$(instance_address "$id")

  cat <<EOF
Started $id ($ip), building Rattle $commit.
Follow the build: ssh ubuntu@$ip tail -f /var/log/rattle-bootstrap.log
Run build-base.sh finish in 4 to 6 hours. You can close your laptop meanwhile.
EOF
}

pick_build_instance() {
  local requested=$1 out ids=()
  if [[ -n "$requested" ]]; then
    instance_tags_ok "$requested" base-build || die "$requested is not a Rattle base build."
    echo "$requested"
    return
  fi
  out=$(rattle_aws ec2 describe-instances \
    --filters "Name=tag:project,Values=rattle" "Name=tag:role,Values=base-build" \
    "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].InstanceId')
  read -r -a ids <<<"$out"
  single_instance ${ids[@]+"${ids[@]}"}
}

wait_for_image() {
  local image=$1 state waited=0
  while true; do
    state=$(rattle_aws ec2 describe-images --image-ids "$image" --query 'Images[0].State')
    case "$state" in
      available) return 0 ;;
      failed | error | invalid) die "Image $image ended in state $state." ;;
    esac
    [[ $waited -lt $image_wait_seconds ]] ||
      die "Image $image still $state after $((image_wait_seconds / 60)) minutes. Run finish again later."
    echo "Image $image is $state, waiting..."
    sleep 30
    waited=$((waited + 30))
  done
}

create_base_image() {
  local id=$1 commit name tags
  commit=$(instance_field "$id" "Tags[?Key=='rattle_commit'].Value | [0]")
  name="rattle-base-${commit:0:12}-$(date -u +%Y%m%d%H%M)"
  tags="Tags=[{Key=Name,Value=$name},{Key=project,Value=rattle},{Key=role,Value=base},{Key=rattle_commit,Value=$commit},{Key=source_instance,Value=$id}]"
  rattle_aws ec2 create-image --instance-id "$id" --name "$name" --no-reboot \
    --description "Rattle compiler bootstrap at $commit" \
    --tag-specifications "ResourceType=image,$tags" "ResourceType=snapshot,$tags" \
    --query ImageId
}

console_status() {
  local id=$1 out status
  out=$(rattle_aws ec2 get-console-output --instance-id "$id" --latest --query Output 2>/dev/null || true)
  status=$(bootstrap_status "$out")
  if [[ "$status" == unknown ]]; then
    out=$(rattle_aws ec2 get-console-output --instance-id "$id" --query Output 2>/dev/null || true)
    status=$(bootstrap_status "$out")
  fi
  echo "$status"
}

finish_image() {
  local id=$1 image=$2
  wait_for_image "$image"
  rattle_aws ec2 terminate-instances --instance-ids "$id" >/dev/null
  echo "Base image $image is ready and $id is terminating. Next: the Packer build in ec2/README.md."
}

cmd_finish() {
  local requested="" assume_ok=false id image state ip status
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --instance-id) requested=$2; shift 2 ;;
      --assume-ok) assume_ok=true; shift ;;
      *) usage >&2; exit 2 ;;
    esac
  done
  rattle_auth_check
  id=$(pick_build_instance "$requested") || exit 1

  # A previous finish may have timed out while the snapshot was still being taken
  image=$(rattle_aws ec2 describe-images --owners self \
    --filters "Name=tag:source_instance,Values=$id" "Name=state,Values=pending,available" \
    --query 'Images[0].ImageId')
  if [[ -n "$image" && "$image" != None ]]; then
    finish_image "$id" "$image"
    return
  fi

  state=$(instance_field "$id" State.Name)
  ip=$(instance_address "$id")

  # Only a stopped instance has a complete disk to image
  if $assume_ok && [[ "$state" == stopped ]]; then
    image=$(create_base_image "$id")
    finish_image "$id" "$image"
    return
  fi

  case "$state" in
    pending | running | stopping)
      echo "Still building (or failed and waiting for inspection): ssh ubuntu@$ip tail /var/log/rattle-bootstrap.log"
      ;;
    stopped)
      status=$(console_status "$id")
      if [[ "$status" == ok ]]; then
        image=$(create_base_image "$id")
        finish_image "$id" "$image"
        return
      fi
      cat >&2 <<EOF
No image made: the console shows bootstrap status '$status'.
The console output expires about an hour after the instance stops. To read the build log
(a stopped instance may get a new public IP when it starts: check with describe-instances):
  aws ec2 start-instances --region $RATTLE_REGION --instance-ids $id
  ssh ubuntu@$ip tail -50 /var/log/rattle-bootstrap.log
  ssh ubuntu@$ip sudo shutdown -h +60    # stop it again when you are done (backstop: 13 hours)
Once it has stopped, if the log ends with RATTLE_BOOTSTRAP=ok:
  build-base.sh finish --instance-id $id --assume-ok
Otherwise:
  build-base.sh discard --instance-id $id
EOF
      exit 1
      ;;
    *) die "Instance $id is $state." ;;
  esac
}

cmd_discard() {
  local requested="" id
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --instance-id) requested=$2; shift 2 ;;
      *) usage >&2; exit 2 ;;
    esac
  done
  rattle_auth_check
  id=$(pick_build_instance "$requested") || exit 1
  rattle_aws ec2 terminate-instances --instance-ids "$id" >/dev/null
  echo "Terminating $id."
}

case "${1:-}" in
  start) shift; cmd_start "$@" ;;
  finish) shift; cmd_finish "$@" ;;
  discard) shift; cmd_discard "$@" ;;
  -h | --help | help) usage ;;
  *) usage >&2; exit 2 ;;
esac

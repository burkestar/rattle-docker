#!/usr/bin/env bash
# Shared helpers for build-base.sh and rattle-box. Sourced, never run.
# Keep it Bash 3.2 compatible: that is what macOS ships.

# Settings come from the environment, or from rattle.env next to these scripts (see rattle.env.example).
# Values in rattle.env replace the environment's.
_rattle_config=${RATTLE_CONFIG:-"$(dirname "${BASH_SOURCE[0]}")/rattle.env"}
# shellcheck source=/dev/null
[[ -r "$_rattle_config" ]] && source "$_rattle_config"
RATTLE_REGION=${RATTLE_REGION:-${AWS_REGION:-${AWS_DEFAULT_REGION:-}}}

rattle_aws() {
  aws --region "$RATTLE_REGION" --output text "$@"
}

die() {
  echo "$*" >&2
  exit 1
}

# Prints the value of setting $1, or stops if it is empty
setting() {
  [[ -n "${!1:-}" ]] || die "Set $1 in the environment or in ec2/rattle.env (see ec2/README.md)."
  echo "${!1}"
}

# Optional guard against launching in the wrong account
check_account() {
  if [[ -n "${RATTLE_ACCOUNT:-}" && "$1" != "$RATTLE_ACCOUNT" ]]; then
    echo "Expected AWS account $RATTLE_ACCOUNT (RATTLE_ACCOUNT), got $1. Check AWS_PROFILE." >&2
    return 1
  fi
}

rattle_auth_check() {
  local account
  setting RATTLE_REGION >/dev/null
  account=$(rattle_aws sts get-caller-identity --query Account 2>/dev/null) ||
    die "AWS credentials missing or expired: check AWS_PROFILE, or run aws sso login"
  check_account "$account" || exit 1
}

# A dry-run launch proves the caller may start this image and type before anything is created
rattle_preflight() {
  local subnet sg out
  subnet=$(subnet_id) || exit 1
  sg=$(security_group_id) || exit 1
  out=$(rattle_aws ec2 run-instances --dry-run --image-id "$1" --instance-type "$2" \
    --subnet-id "$subnet" --security-group-ids "$sg" 2>&1) || true # a successful dry run exits non-zero too
  [[ "$out" == *DryRunOperation* ]] || die "Cannot launch instances here: $out"
}

bootstrap_status() {
  local line status=unknown
  while IFS= read -r line; do
    case "$line" in
      *RATTLE_BOOTSTRAP=ok*) status=ok ;;
      *RATTLE_BOOTSTRAP=failed*) status=failed ;;
    esac
  done <<<"$1"
  echo "$status"
}

single_instance() {
  if [[ $# -eq 0 ]]; then
    echo "No matching instance." >&2
    return 1
  fi
  if [[ $# -gt 1 ]]; then
    echo "Several instances match: $*. Pass --instance-id." >&2
    return 1
  fi
  echo "$1"
}

find_ssh_key() {
  local key
  if [[ -n "${RATTLE_SSH_KEY:-}" ]]; then
    [[ -r "$RATTLE_SSH_KEY" ]] && echo "$RATTLE_SSH_KEY" && return 0
  else
    for key in "$HOME/.ssh/id_ed25519.pub" "$HOME/.ssh/id_rsa.pub"; do
      [[ -r "$key" ]] && echo "$key" && return 0
    done
  fi
  echo "No SSH public key found. Set RATTLE_SSH_KEY." >&2
  return 1
}

# The first line of a public key file, as a quoted YAML scalar for cloud-config
ssh_key_line() {
  local line=""
  IFS= read -r line <"$1" || true
  case "$line" in
    ssh-* | ecdsa-* | sk-*) ;;
    *)
      echo "$1 does not look like an SSH public key." >&2
      return 1
      ;;
  esac
  printf "'%s'\n" "$(printf '%s' "$line" | sed "s/'/''/g")"
}

# Guards --instance-id: only act on Rattle instances of the expected role (and owner)
instance_tags_ok() {
  local tags project role owner
  tags=$(rattle_aws ec2 describe-instances --instance-ids "$1" \
    --query "Reservations[0].Instances[0].[Tags[?Key=='project']|[0].Value, Tags[?Key=='role']|[0].Value, Tags[?Key=='owner']|[0].Value]") ||
    return 1
  read -r project role owner <<<"$tags"
  [[ "$project" == rattle && "$role" == "$2" ]] || return 1
  [[ -z "${3:-}" || "$owner" == "$3" ]]
}

# The subnet needs outbound internet access (apt, GitHub, Bazel downloads) and a route from you for SSH
subnet_id() {
  setting RATTLE_SUBNET_ID
}

# Must allow SSH (port 22) from where you run these scripts and Packer
security_group_id() {
  setting RATTLE_SECURITY_GROUP_ID
}

instance_field() {
  rattle_aws ec2 describe-instances --instance-ids "$1" --query "Reservations[0].Instances[0].$2"
}

# Where to SSH: the public IP if the instance has one, otherwise the private IP
instance_address() {
  instance_field "$1" "PublicIpAddress || Reservations[0].Instances[0].PrivateIpAddress"
}

latest_ami() {
  local id
  id=$(rattle_aws ec2 describe-images --owners self \
    --filters "Name=tag:project,Values=rattle" "Name=tag:role,Values=$1" "Name=state,Values=available" \
    --query 'sort_by(Images,&CreationDate)[-1].ImageId')
  [[ -n "$id" && "$id" != None ]] || die "No Rattle image with role $1 yet."
  echo "$id"
}

ubuntu_ami() {
  rattle_aws ssm get-parameter \
    --name /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id \
    --query Parameter.Value
}

#!/usr/bin/env bash
# Builds the Rattle compiler on the base build instance. cloud-init runs it as root at first boot:
#   bootstrap.sh <rattle commit>
# It reports RATTLE_BOOTSTRAP=ok|failed on the serial console, which build-base.sh finish reads,
# and stops the instance. No AWS credentials are used.
set -Eeuo pipefail

commit=$1
log=/var/log/rattle-bootstrap.log
bazelisk_version=v1.31.0
bazelisk_sha256=37c6c243a5a0d2cb6a16a74012c108c47ae9eb5c0455251881e66e7f393a4ce1

report() {
  echo "RATTLE_BOOTSTRAP=$1" | tee -a "$log" >/dev/ttyS0
}

# A hung build would otherwise run a c7i.4xlarge forever; each later shutdown replaces this one
shutdown -h +720 "Rattle bootstrap took more than 12 hours"

on_error() {
  report failed
  shutdown -h +240 "Rattle bootstrap failed; stopping in 4 hours"
}
trap on_error ERR

exec >>"$log" 2>&1
echo "Building Rattle at $commit"

export DEBIAN_FRONTEND=noninteractive
# apt-daily often holds the dpkg lock for the first minutes after boot
apt-get -o DPkg::Lock::Timeout=900 update
apt-get -o DPkg::Lock::Timeout=900 install -y build-essential git curl ca-certificates

# The bootstrap peaks close to 32 GiB
fallocate -l 8G /swapfile
chmod 600 /swapfile
mkswap /swapfile
swapon /swapfile
echo '/swapfile none swap sw 0 0' >>/etc/fstab

curl -fsSL -o /usr/local/bin/bazel \
  "https://github.com/bazelbuild/bazelisk/releases/download/${bazelisk_version}/bazelisk-linux-amd64"
echo "${bazelisk_sha256}  /usr/local/bin/bazel" | sha256sum -c -
chmod 755 /usr/local/bin/bazel

sudo -u ubuntu -H RATTLE_COMMIT="$commit" bash -euo pipefail -c '
  curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal
  source "$HOME/.cargo/env"
  git clone --filter=blob:none https://github.com/anthropics/rattle.git "$HOME/rattle"
  cd "$HOME/rattle"
  git checkout "$RATTLE_COMMIT"
  (cd antt && rustup target add x86_64-unknown-linux-musl)
  cd rattle
  ./bootstrap.sh
  test -x build/rattle
'

ln -sf /home/ubuntu/rattle/rattle/build/rattle /usr/local/bin/rattle
report ok
shutdown -h now

# Bootstrap the compiler on EC2

Rattle's `./bootstrap.sh` takes four to six hours on 12 cores and needs 32 GiB of memory. These scripts run it on an EC2 instance that shuts itself down when it is done, so your laptop does not have to stay awake. Packer then turns the result into an image for on-demand boxes and downloads the compiler for a release of this repository.

```
build-base.sh start   ──▶ c7i.4xlarge (16 vCPU, 32 GiB), Ubuntu 24.04
                          installs rustup, gcc and Bazelisk, clones Rattle at a commit,
                          runs ./bootstrap.sh, reports to the serial console, powers off
build-base.sh finish  ──▶ saves the stopped disk as a rattle-base image, terminates the instance
packer build          ──▶ m7i.xlarge from rattle-base: proves a sample program, downloads
                          dist/rattle, publishes a rattle-<timestamp> image for boxes
rattle-box up         ──▶ an on-demand box from the newest rattle-<timestamp> (optional)
```

The scripts use your own AWS credentials. The instances get no IAM role and hold no credentials.

## What you need

- An AWS account, the AWS CLI v2 and credentials (`AWS_PROFILE`, or `aws sso login`).
- [Packer](https://developer.hashicorp.com/packer/install) 1.16 or later (tested with 1.16.3).
- An SSH key: `~/.ssh/id_ed25519.pub`, `~/.ssh/id_rsa.pub`, or `RATTLE_SSH_KEY`.
- A subnet with outbound internet access, and a security group that allows SSH (port 22) from you.
- Bash 3.2 or later, so macOS works out of the box.

## Set up once

The simplest network is a default subnet, which gives instances a public IP, and a security group that lets in SSH from your current IP address:

```bash
export AWS_REGION=us-east-1
vpc=$(aws ec2 describe-vpcs --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text)
subnet=$(aws ec2 describe-subnets --filters Name=vpc-id,Values="$vpc" Name=default-for-az,Values=true \
  --query 'Subnets[0].SubnetId' --output text)
sg=$(aws ec2 create-security-group --group-name rattle-ssh --description "SSH to Rattle builders" \
  --vpc-id "$vpc" --query GroupId --output text)
aws ec2 authorize-security-group-ingress --group-id "$sg" --protocol tcp --port 22 \
  --cidr "$(curl -fsS https://checkip.amazonaws.com)/32"
echo "subnet=$subnet sg=$sg"
```

Then copy `rattle.env.example` to `rattle.env` and fill in the settings:

| Setting | Required | Meaning |
|---|---|---|
| `RATTLE_REGION` | yes | AWS region (defaults to `AWS_REGION`) |
| `RATTLE_SUBNET_ID` | yes | Subnet for the instances |
| `RATTLE_SECURITY_GROUP_ID` | yes | Security group that allows SSH from you |
| `RATTLE_ACCOUNT` | no | Refuse to run in any other AWS account |
| `RATTLE_SSH_KEY` | no | Public key to install on the instances |
| `RATTLE_OWNER` | no | Owner tag of your box (default `$USER`) |

SSH goes to an instance's public IP when it has one, otherwise to its private IP. A private subnet works if you can reach it, for example over a VPN; for Packer, also pass `-var ssh_interface=private_ip`.

## 1. Build the compiler

```bash
bash ec2/build-base.sh start                  # Rattle's main branch; or --commit <full sha>
```

This launches the build and returns. Follow it with the `ssh ... tail -f` command it prints, or close your laptop. The instance powers off when the build ends, and shutdown timers stop it after 12 hours (13 at most) if the build hangs.

Four to six hours later:

```bash
bash ec2/build-base.sh finish
```

`finish` reads the result from the instance's console output, saves the disk as a `rattle-base` image and terminates the instance. AWS keeps the console output for only about an hour after the instance stops. If it has expired, `finish` prints how to start the instance and read `/var/log/rattle-bootstrap.log`: if the log ends with `RATTLE_BOOTSTRAP=ok`, run `finish --assume-ok`. To throw a build away, run `discard`.

## 2. Make the box image and download the compiler

```bash
source ec2/rattle.env
cd ec2/packer
packer init . && packer build .
```

This takes about 30 minutes. Packer starts an instance from `rattle-base`, proves the `cat` example, writes the compiler to `dist/rattle` with `dist/rattle.sha256` and `dist/rattle.commit`, cleans up, and saves the `rattle-<timestamp>` image.

## 3. Use a box (optional)

```bash
bash ec2/rattle-box up      # m7i.xlarge, 16 GiB; --type to change
bash ec2/rattle-box ssh     # starts it again if it stopped
bash ec2/rattle-box list
bash ec2/rattle-box down    # terminates it and its disk
```

A box stops itself 10 hours after each boot. Each owner has one box.

## 4. Publish a release

To release a new compiler from this repository:

1. In the `Dockerfile`, set `RATTLE_COMMIT` to the contents of `dist/rattle.commit`, `RATTLE_BIN_SHA256` to the hash in `dist/rattle.sha256`, and the tag in `RATTLE_BIN_URL` to `rattle-<first 7 characters of the commit>`. Commit and push.
2. Add Rattle's license files and create the release:

   ```bash
   commit=$(cat dist/rattle.commit)
   curl -fsSL -o dist/LICENSE "https://raw.githubusercontent.com/anthropics/rattle/$commit/LICENSE"
   curl -fsSL -o dist/NOTICE "https://raw.githubusercontent.com/anthropics/rattle/$commit/NOTICE"
   gh release create "rattle-${commit:0:7}" dist/rattle dist/LICENSE dist/NOTICE \
     --title "Rattle compiler ${commit:0:7}" --notes "Built from anthropics/rattle@$commit. SHA-256: $(cut -d' ' -f1 dist/rattle.sha256)"
   ```

Publishing the release starts `.github/workflows/release.yml`. It checks the compiler against the Dockerfile's SHA-256, signs it, attaches the signature as `rattle.sigstore.json`, and builds, pushes and signs the image. Keep immutable releases turned off in the repository settings, or the signature cannot be attached. If the workflow fails, fix it on `main` and run it again for the same release: `gh workflow run release.yml -f tag=rattle-<short commit>`.

## Clean up

Images and snapshots stay until you delete them. Deregister old `rattle-base-*` and `rattle-*` images and delete their snapshots in the EC2 console.

**Cost:** one compiler build is about 6 hours of `c7i.4xlarge` and the Packer build about 30 minutes of `m7i.xlarge`. Each image keeps a 100 GiB snapshot, and a box costs `m7i.xlarge` per hour it runs plus its 100 GiB disk while it exists.

## Tests

```bash
bash ec2/test_lib.sh && bash ec2/test_build_base.sh && bash ec2/test_rattle_box.sh
```

The tests run the scripts against a stub `aws` command; they need no AWS account.

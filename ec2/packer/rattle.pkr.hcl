packer {
  required_plugins {
    amazon = {
      version = "1.8.4"
      source  = "github.com/hashicorp/amazon"
    }
  }
}

variable "region" {
  type    = string
  default = env("RATTLE_REGION")
  validation {
    condition     = length(var.region) > 0
    error_message = "Set RATTLE_REGION, or pass -var region=..."
  }
}

# The same subnet and security group as build-base.sh: outbound internet, and SSH from you
variable "subnet_id" {
  type    = string
  default = env("RATTLE_SUBNET_ID")
  validation {
    condition     = length(var.subnet_id) > 0
    error_message = "Set RATTLE_SUBNET_ID, or pass -var subnet_id=..."
  }
}

variable "security_group_id" {
  type    = string
  default = env("RATTLE_SECURITY_GROUP_ID")
  validation {
    condition     = length(var.security_group_id) > 0
    error_message = "Set RATTLE_SECURITY_GROUP_ID, or pass -var security_group_id=..."
  }
}

# public_ip, or private_ip if you reach the subnet over a VPN or a peered network
variable "ssh_interface" {
  type    = string
  default = "public_ip"
  validation {
    condition     = contains(["public_ip", "private_ip"], var.ssh_interface)
    error_message = "Set ssh_interface to public_ip or private_ip."
  }
}

# 16 GiB is enough to check proofs and compile programs; the 32 GiB bootstrap ran in build-base.sh
variable "instance_type" {
  type    = string
  default = "m7i.xlarge"
}

locals {
  rattle_tags = {
    project = "rattle"
  }
}

source "amazon-ebs" "rattle" {
  ami_name        = "rattle-${formatdate("YYYYMMDDhhmm", timestamp())}"
  ami_description = "Rattle compiler with a warm Bazel cache, for rattle-box"
  instance_type   = var.instance_type
  region          = var.region

  # The newest image made by scripts/build-base.sh finish
  source_ami_filter {
    filters = {
      "tag:project" = "rattle"
      "tag:role"    = "base"
    }
    most_recent = true
    owners      = ["self"]
  }

  subnet_id                   = var.subnet_id
  security_group_id           = var.security_group_id
  associate_public_ip_address = var.ssh_interface == "public_ip"
  ssh_interface               = var.ssh_interface
  ssh_username                = "ubuntu"
  ssh_clear_authorized_keys   = true

  imds_support = "v2.0"
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  launch_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = 100
    volume_type           = "gp3"
    delete_on_termination = true
  }

  run_tags        = local.rattle_tags
  run_volume_tags = local.rattle_tags
  snapshot_tags   = local.rattle_tags
  tags = merge(local.rattle_tags, {
    role          = "box"
    rattle_commit = "{{ .SourceAMITags.rattle_commit }}"
    base_ami      = "{{ .SourceAMI }}"
  })

  aws_polling {
    delay_seconds = 30
    max_attempts  = 400
  }
}

build {
  sources = ["source.amazon-ebs.rattle"]

  provisioner "shell" {
    # Exit 2 means done with recoverable warnings, which 24.04 reports for deprecated keys
    inline = ["sudo cloud-init status --wait || [ $? -eq 2 ]"]
  }

  # Bootstrap leftovers. Bazel builds AnTT with its own rules_rust toolchain, so none of these are
  # needed afterwards; the smoke test below proves it.
  provisioner "shell" {
    inline = [
      "du -sh ~/.cargo ~/.rustup ~/rattle ~/rattle/antt/target ~/rattle/rattle/build/stage* 2>/dev/null || true",
      "rm -rf ~/rattle/rattle/build/stage1 ~/rattle/rattle/build/stage2 ~/rattle/rattle/build/stage3 ~/rattle/rattle/build/stage4 ~/rattle/rattle/build/stage5",
      "rm -rf ~/rattle/antt/target ~/.cargo/registry ~/.cargo/git",
      "df -h /",
    ]
  }

  # Proves the cat example: checks the logic and the standard library, which warms the Bazel cache
  # for every box. Fails the build unless it echoes its input.
  provisioner "shell" {
    inline = [
      "set -eu",
      "cd ~/rattle/rattle",
      "out=$(echo hello | bazel run //tests/programs/cat)",
      "echo \"cat printed: $out\"",
      "test \"$out\" = hello",
    ]
  }

  # The release files for rattle-docker: dist/rattle, its SHA-256 and the Rattle commit
  provisioner "shell" {
    inline = ["git -C ~/rattle rev-parse HEAD > /tmp/rattle.commit"]
  }

  provisioner "shell-local" {
    inline = ["mkdir -p ${path.root}/../../dist"]
  }

  provisioner "file" {
    direction   = "download"
    source      = "/home/ubuntu/rattle/rattle/build/rattle"
    destination = "${path.root}/../../dist/rattle"
  }

  provisioner "file" {
    direction   = "download"
    source      = "/tmp/rattle.commit"
    destination = "${path.root}/../../dist/rattle.commit"
  }

  provisioner "shell-local" {
    inline = ["cd ${path.root}/../../dist && shasum -a 256 rattle | tee rattle.sha256"]
  }

  provisioner "file" {
    source      = "${path.root}/files/rattle-autostop.service"
    destination = "/tmp/rattle-autostop.service"
  }

  provisioner "file" {
    source      = "${path.root}/files/99-rattle"
    destination = "/tmp/99-rattle"
  }

  provisioner "shell" {
    inline = [
      "set -eu",
      "commit=$(git -C ~/rattle rev-parse HEAD)",
      "sudo install -m 0644 /tmp/rattle-autostop.service /etc/systemd/system/rattle-autostop.service",
      "sudo systemctl enable rattle-autostop.service",
      "sed \"s/@COMMIT@/$commit/\" /tmp/99-rattle | sudo tee /etc/update-motd.d/99-rattle >/dev/null",
      "sudo chmod 0755 /etc/update-motd.d/99-rattle",
      "rm /tmp/rattle-autostop.service /tmp/99-rattle /tmp/rattle.commit",
      # Keys from the base build must not reach engineers' boxes; rattle-box adds each owner's key
      "sudo truncate -s0 /home/ubuntu/.ssh/authorized_keys",
      "sudo cloud-init clean --logs --machine-id",
    ]
  }
}

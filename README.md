# rattle-docker

A Docker image with a prebuilt [Rattle](https://github.com/anthropics/rattle) compiler, and `rattlec`, a command that compiles Rattle programs on your machine through it.

Building Rattle's compiler takes four to six hours and 32 GiB of memory. This image skips that: pull it and compile programs in seconds.

> **Unofficial.** This project is not made, endorsed or supported by Anthropic. Rattle is a research preview and is not security audited: do not compile untrusted code with it.

## Requirements

- Docker, on either:
  - an x86-64 machine with AVX2 (Linux, or Windows with WSL 2), or
  - an Apple Silicon Mac with Docker Desktop, with Rosetta turned on (Settings, General, "Use Rosetta for x86_64/amd64 emulation").
- 16 GiB of memory for Docker (Docker Desktop: Settings, Resources).
- About 3 GB of disk for the image.

## Install

```bash
docker pull --platform linux/amd64 ghcr.io/burkestar/rattle:latest
curl -fsSL -o ~/.local/bin/rattlec https://raw.githubusercontent.com/burkestar/rattle-docker/main/rattlec
chmod +x ~/.local/bin/rattlec
```

## Use

```bash
rattlec build -o out myproject/src/main.rt            # no proofs, about a second: writes out/myproject
rattlec build --proved -o out myproject/src/main.rt   # with proofs, under a minute
rattlec run myproject/src/main.rt -- arg1 arg2        # compile and run it in the container
rattlec shell                                         # a shell in the container
```

`rattlec` mounts your source folder read-only and the `-o` folder writable. Nothing else is written to your machine, and the program belongs to you.

- **Without `--proved`** the build checks no proofs. Rattle makes no guarantees for these builds, and even safe code can corrupt memory.
- **With `--proved`** Bazel checks the program's proofs against Rattle's logic and standard library. The project's `proofs/`, `specs/` and `lemmas/` folders, next to `src/`, are used.
- A root file at `<project>/src/main.rt` names the program `<project>`; any other root file is named after the file.
- Programs are x86-64 Linux executables. On a Mac, run them with `rattlec run`, not directly.
- Set `RATTLE_IMAGE` to use another tag, such as `ghcr.io/burkestar/rattle:3237c14`.

A program to start from:

```rust
#![dialect(Rust)]

use std::io::{self, Write};
use std::process::ExitCode;

fn main() -> io::Result<ExitCode> {
    io::stdout().write_all(b"hello from rattle\n")?;
    Ok(ExitCode::SUCCESS)
}
```

Save it as `hello/src/main.rt` and run `rattlec run hello/src/main.rt`. Rattle's [guide](https://github.com/anthropics/rattle/blob/main/rattle/docs/GUIDE.md) and [examples](https://github.com/anthropics/rattle/tree/main/rattle/examples) cover the language. The image's shell also has them in `~/rattle/rattle`.

## What is in the image

- Ubuntu 24.04 (x86-64), gcc and [Bazelisk](https://github.com/bazelbuild/bazelisk).
- Rattle's source at commit `3237c14`, unmodified, in `/home/ubuntu/rattle`, with its license and notices.
- The compiler built from that commit with Rattle's `./bootstrap.sh`, in `/home/ubuntu/rattle/rattle/build/rattle`. Its SHA-256 is `f33002fbf311d44a0c1d4df229dbcbed5bdb06e401a992fb12f615fdc35747e0`.
- Rattle's library, built and proved once, so programs compile without redoing that work.

## Verify

Every release's compiler and image are signed by this repository's release workflow, with [Sigstore](https://www.sigstore.dev) through [GitHub artifact attestations](https://docs.github.com/en/actions/security-for-github-actions/using-artifact-attestations). There are no keys to trust: the signature names the repository, the workflow and the commit that produced the file, and sits in Sigstore's public transparency log. Checking needs the [GitHub CLI](https://cli.github.com).

```bash
# The image
rattlec verify
# or, for a specific tag
gh attestation verify oci://ghcr.io/burkestar/rattle:3237c14 --repo burkestar/rattle-docker \
  --signer-workflow burkestar/rattle-docker/.github/workflows/release.yml

# The compiler, from the release
gh release download rattle-3237c14 --repo burkestar/rattle-docker --pattern rattle --pattern rattle.sigstore.json
gh attestation verify rattle --repo burkestar/rattle-docker \
  --signer-workflow burkestar/rattle-docker/.github/workflows/release.yml
# offline, with the signature attached to the release
gh attestation verify rattle --repo burkestar/rattle-docker --bundle rattle.sigstore.json \
  --signer-workflow burkestar/rattle-docker/.github/workflows/release.yml
```

The first release, `rattle-3237c14`, was published as immutable and has no `rattle.sigstore.json`. Its signature is in GitHub's attestation store: `gh attestation download rattle --repo burkestar/rattle-docker` saves it as `sha256:<digest>.jsonl` for `--bundle`.

**What a signature proves.** For the image: this repository's release workflow built it from the `Dockerfile` at the signed commit, with the compiler whose SHA-256 that `Dockerfile` pins. For the compiler: the release workflow checked the release's file against that pinned SHA-256 and signed it. It does not prove the compiler was built honestly from Rattle's source, because it is built on EC2 (see below), not in the workflow: GitHub's runners have too little memory for Rattle's bootstrap. For that, rebuild it: Rattle's bootstrap compiles the compiler with itself until two builds match byte for byte, so bootstrapping the same commit should give the same SHA-256.

## Build the compiler yourself

[`ec2/`](ec2/README.md) has the scripts and the Packer template that build the compiler on an EC2 instance that shuts itself down, then download it for a release.

## Build the image yourself

```bash
docker build --platform linux/amd64 -t rattle .
```

This downloads the compiler from this repository's releases and checks its SHA-256. To use a compiler you bootstrapped yourself, put it in a folder as `rattle` and run:

```bash
docker build --platform linux/amd64 --build-context rattle-bin=path/to/folder -t rattle .
```

Building the image takes about 15 minutes, most of it proving Rattle's library.

## Update to a newer Rattle

Build the new compiler with [`ec2/`](ec2/README.md), or on any x86-64 Linux machine with 32 GiB of memory. Then follow "Publish a release" in [`ec2/README.md`](ec2/README.md#4-publish-a-release): update the pins in the `Dockerfile` and publish a release with the compiler attached. The release workflow signs the compiler, then builds, pushes and signs the image.

## License

The files in this repository are under the Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE).

Rattle is Copyright 2026 Anthropic PBC and is under the Apache License 2.0. The image and the release binaries are built from Rattle's unmodified source; Rattle's `LICENSE`, `NOTICE` and third-party notices are in the image at `/home/ubuntu/rattle`.

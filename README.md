# rattle-docker

A Docker image with a prebuilt [Rattle](https://github.com/anthropics/rattle) compiler, and `rattlec`, a command that compiles Rattle programs on your machine through it.

- **No four-to-six-hour compiler build.** The compiler comes prebuilt, and Rattle's library is already built and proved. A program compiles in about a second without proofs, and in under a minute with them, where a first proved build from scratch takes 5 to 15 minutes depending on the machine.
- **Works on smaller machines.** Compiling and proving programs needs 16 GiB of memory, not the 32 GiB the compiler build does, so it fits on a typical laptop.
- **Runs on Apple Silicon Macs, x86-64 Linux and Windows.** It is one x86-64 image: Linux and Windows (WSL 2) run it directly, and Docker Desktop on Apple Silicon runs it through Rosetta, including the AVX2 instructions Rattle needs.
- **One command, your files untouched.** `rattlec build` and `rattlec run` compile programs from your own folders; the container reads your sources and writes only the program you ask for.
- **Works in your editor.** Open a project as a [dev container](#use-it-as-a-dev-container) in VS Code or another editor, or start a GitHub Codespace, with no Docker on your machine.
- **Signed and verifiable.** Every release's compiler and image are signed with Sigstore by this repository's release workflow; `rattlec verify` checks the image.
- **Rebuildable.** The scripts and the Packer template that build the compiler on a self-stopping EC2 instance are in [`ec2/`](ec2/README.md), and the compiler is pinned to a Rattle commit and SHA-256.

> [!WARNING]
> **Unofficial.** This project is not made, endorsed or supported by Anthropic. Rattle is a research preview and is not security audited: do not compile untrusted code with it.

## Before you start

**On an Apple Silicon Mac:**

- Install [Docker Desktop](https://www.docker.com/products/docker-desktop/) and change two settings:
  - Settings → General → turn on **Use Rosetta for x86_64/amd64 emulation**. The image is x86-64; Rosetta runs it, including the AVX2 instructions Rattle needs.
  - Settings → Resources → **Memory: 16 GB**. Rattle needs 16 GiB to check proofs.
- About 15 GB of free disk: the image is a 3.3 GB download and unpacks to about 14 GB.

**On Linux, or Windows with WSL 2:**

- An x86-64 processor with AVX2. Check with `grep -qw avx2 /proc/cpuinfo && echo yes`.
- Docker, 16 GiB of memory and about 15 GB of free disk.

**Optional:** the [GitHub CLI](https://cli.github.com) (`gh`), to check the image's signature.

## 1. Install

```bash
docker pull --platform linux/amd64 ghcr.io/burkestar/rattle:latest
mkdir -p ~/.local/bin
curl -fsSL -o ~/.local/bin/rattlec https://raw.githubusercontent.com/burkestar/rattle-docker/main/rattlec
chmod +x ~/.local/bin/rattlec
rattlec help
```

If `rattlec` is not found, add `~/.local/bin` to your `PATH`, or run it as `~/.local/bin/rattlec`.

## 2. Compile a sample program

```bash
mkdir -p ~/rattle-play/greet/src && cd ~/rattle-play
cat > greet/src/main.rt <<'EOF'
#![dialect(Rust)]

use std::io::{self, Write};
use std::process::ExitCode;

fn main() -> io::Result<ExitCode> {
    io::stdout().write_all(b"hello from my own rattle program\n")?;
    Ok(ExitCode::SUCCESS)
}
EOF

rattlec run greet/src/main.rt              # no proofs, about a second
rattlec run --proved greet/src/main.rt     # with proofs, about 40 seconds
rattlec build -o out greet/src/main.rt     # writes the program to out/greet
```

Each `run` prints `hello from my own rattle program`.

- **Without `--proved`** nothing is proved. It is the fastest way to iterate, but Rattle makes no guarantees for these builds, and even safe code can corrupt memory.
- **With `--proved`** Bazel checks the program's proofs against Rattle's logic and standard library. The image holds the library's checked proofs already, so only your program is checked.
- `rattlec` mounts your source folder read-only and writes only the program in `-o`, owned by you.
- Programs are x86-64 Linux executables. On a Mac, run them with `rattlec run`, not directly.

## 3. Write your own

Lay a program out like this:

```text
myproject/
  src/main.rt    the root file; other modules sit next to it in src/
  proofs/        optional: proofs for --proved
  specs/         optional: specifications for --proved
```

A root file at `<project>/src/main.rt` names the program `<project>`; any other root file is named after the file, such as `tools/greet.rt` → `greet`.

| Command | What it does |
| --- | --- |
| `rattlec build [--proved] [-o DIR] FILE` | Compile into `DIR` (default: the current folder) |
| `rattlec run [--proved] FILE [-- ARGS]` | Compile, then run the program in the container with `ARGS` |
| `rattlec shell` | A shell in the container, with Rattle's source in `~/rattle/rattle` |
| `rattlec verify` | Check the image's signature (needs `gh`) |

Set `RATTLE_IMAGE` to use another image, such as `ghcr.io/burkestar/rattle:3237c14` to pin a version.

Rattle's [guide](https://github.com/anthropics/rattle/blob/main/rattle/docs/GUIDE.md) and [examples](https://github.com/anthropics/rattle/tree/main/rattle/examples) cover the language; `rattlec shell` has them in `~/rattle/rattle`.

## Use it as a dev container

The image also works as a [dev container](https://containers.dev): your editor runs inside it, with the compiler, Bazel and Rattle's source at hand. `rattlec` works the same inside, compiling directly instead of through Docker, and `.rt` files are highlighted as Rust.

**VS Code:** install the [Dev Containers](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-containers) extension, open this repository, and run **Dev Containers: Reopen in Container** from the command palette. In the terminal:

```bash
rattlec run sample/hello/src/main.rt
rattlec run --proved sample/hello/src/main.rt
```

**Your own project:** add this repository's dev container settings to it, then reopen it in the container the same way:

```bash
mkdir -p .devcontainer
curl -fsSL -o .devcontainer/devcontainer.json \
  https://raw.githubusercontent.com/burkestar/rattle-docker/main/.devcontainer/devcontainer.json
```

**GitHub Codespaces:** on GitHub, choose **Code → Codespaces → Create codespace**. The settings ask for a 4-core machine with 16 GB of memory. Codespaces run on x86-64, so you need neither Docker nor Rosetta, and the first start pulls the 3.3 GB image.

**Other editors and the command line:** with the [Dev Container CLI](https://github.com/devcontainers/cli):

```bash
devcontainer up --workspace-folder .
devcontainer exec --workspace-folder . rattlec run sample/hello/src/main.rt
```

The container runs as `ubuntu` (user ID 1000) and keeps that ID, because remapping it would copy the 10 GB Bazel cache. On a Linux host whose user ID is not 1000, the container cannot write to your project folder: use `rattlec` from the host instead. Docker Desktop on macOS and Windows is not affected.

## What is in the image

- Ubuntu 24.04 (x86-64), gcc and [Bazelisk](https://github.com/bazelbuild/bazelisk).
- Rattle's source at commit `3237c14`, unmodified, in `/home/ubuntu/rattle`, with its license and notices.
- The compiler built from that commit with Rattle's `./bootstrap.sh`, in `/home/ubuntu/rattle/rattle/build/rattle`. Its SHA-256 is `f33002fbf311d44a0c1d4df229dbcbed5bdb06e401a992fb12f615fdc35747e0`.
- Rattle's library, built and proved once, so programs compile without redoing that work.
- `rattlec`, which compiles directly when it runs inside the image.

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

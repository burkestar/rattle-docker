# check=skip=FromPlatformFlagConstDisallowed
# The Rattle compiler in an x86-64 image, for Linux with AVX2 and for Apple Silicon through Rosetta.
# Unofficial: not made or endorsed by Anthropic.

ARG RATTLE_COMMIT=3237c1496bb7566637d2bacf51c67d8c984d4e56

# The compiler from Rattle's ./bootstrap.sh at RATTLE_COMMIT. To use your own build instead:
#   docker build --build-context rattle-bin=DIR .    (DIR holds the binary as `rattle`)
FROM --platform=linux/amd64 alpine:3 AS rattle-bin
ARG RATTLE_BIN_URL=https://github.com/burkestar/rattle-docker/releases/download/rattle-3237c14/rattle
ARG RATTLE_BIN_SHA256=f33002fbf311d44a0c1d4df229dbcbed5bdb06e401a992fb12f615fdc35747e0
RUN wget -q -O /rattle "$RATTLE_BIN_URL" \
 && echo "$RATTLE_BIN_SHA256  /rattle" | sha256sum -c -

FROM --platform=linux/amd64 ubuntu:24.04
ARG RATTLE_COMMIT
ARG BAZELISK_VERSION=v1.31.0
ARG BAZELISK_SHA256=37c6c243a5a0d2cb6a16a74012c108c47ae9eb5c0455251881e66e7f393a4ce1

LABEL org.opencontainers.image.title="rattle" \
      org.opencontainers.image.description="Unofficial build of the Rattle compiler, with rattlec for compiling from the host" \
      org.opencontainers.image.source="https://github.com/burkestar/rattle-docker" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.revision="${RATTLE_COMMIT}"

RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      build-essential git curl ca-certificates python3 \
 && rm -rf /var/lib/apt/lists/* \
 && curl -fsSL -o /usr/local/bin/bazel \
      "https://github.com/bazelbuild/bazelisk/releases/download/${BAZELISK_VERSION}/bazelisk-linux-amd64" \
 && echo "${BAZELISK_SHA256}  /usr/local/bin/bazel" | sha256sum -c - \
 && chmod 0755 /usr/local/bin/bazel

USER ubuntu
WORKDIR /home/ubuntu
# Rattle's source, with its LICENSE and NOTICE files, at the commit the compiler was built from
RUN git clone --quiet --filter=blob:none https://github.com/anthropics/rattle.git rattle \
 && git -C rattle checkout --quiet "$RATTLE_COMMIT"

COPY --from=rattle-bin --chown=ubuntu:ubuntu --chmod=0755 /rattle /home/ubuntu/rattle/rattle/build/rattle
COPY --chown=ubuntu:ubuntu sample/ /home/ubuntu/rattle/rattle/mine/
WORKDIR /home/ubuntu/rattle/rattle

# For builds without proofs: the library crates that rattle-unproved links against
RUN bazel build --output_groups=code \
      //library/core //library/os //library/access //library/heap //library/global //library/alloc //library/std \
 && bazel shutdown

# For proved builds: checks the logic and the standard library once, so later builds reuse the cache
RUN out=$(echo hello | bazel run //tests/programs/cat) \
 && echo "cat printed: $out" && test "$out" = hello \
 && bazel shutdown

USER root
RUN ln -s /home/ubuntu/rattle/rattle/build/rattle /usr/local/bin/rattle \
 && install -d -o ubuntu -g ubuntu /out
COPY --chmod=0755 rattle-unproved rattle-build rattle-entry rattlec /usr/local/bin/
# rattlec compiles directly when it runs inside the image, as in a dev container
ENV RATTLE_IN_CONTAINER=1
USER ubuntu

CMD ["bash"]

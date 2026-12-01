# syntax=docker/dockerfile:1.7@sha256:a57df69d0ea827fb7266491f2813635de6f17269be881f696fbfdf2d83dda33e
#
# private-ai-launcher image — the public, auditable trust-root that boots the
# private-ai-gateway stack from source inside a dstack/TDX CVM.
#
# It ships only build toolchains (rust + uv) + git + the entrypoint.
# It contains NO application source — the gateway (and its vendored verifier
# package) are cloned at a pinned commit at runtime.
#
# The build is reproducible: base images and the Dockerfile frontend are pinned by
# @sha256 digest, apt installs from a fixed snapshot.debian.org date, and files
# that record build time are removed. Bump pins deliberately; re-resolve a digest
# with `docker buildx imagetools inspect <image:tag>`. See README.md to rebuild.

FROM ghcr.io/astral-sh/uv:latest@sha256:b46b03ddfcfbf8f547af7e9eaefdf8a39c8cebcba7c98858d3162bd28cf536f6 AS uv

FROM rust:1.94-bookworm@sha256:6ae102bdbf528294bc79ad6e1fae682f6f7c2a6e6621506ba959f9685b308a55 AS launcher

# Install from a fixed Debian snapshot so every build gets the same packages.
# Snapshot Release files are past their Valid-Until date, so that check is off.
ARG DEBIAN_SNAPSHOT=20261130T000000Z
RUN <<EOS
set -eu
cat > /etc/apt/sources.list.d/debian.sources <<SRC
Types: deb
URIs: https://snapshot.debian.org/archive/debian/${DEBIAN_SNAPSHOT}
Suites: bookworm bookworm-updates
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: https://snapshot.debian.org/archive/debian-security/${DEBIAN_SNAPSHOT}
Suites: bookworm-security
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SRC
echo 'Acquire::Check-Valid-Until "false";' > /etc/apt/apt.conf.d/99snapshot
apt-get update
apt-get install -y --no-install-recommends git ca-certificates supervisor
# Drop apt lists and the logs and caches whose contents record build time.
rm -rf /var/lib/apt/lists/* /var/cache/apt/*.bin \
  /var/log/dpkg.log /var/log/alternatives.log /var/log/apt/* \
  /var/cache/ldconfig/aux-cache
EOS

# uv (Python project/venv manager for the gateway's provider-verifier bridge).
# The astral uv image keeps the binary at /uv.
COPY --from=uv /uv /usr/local/bin/uv

# Explicit modes, so the checkout's umask does not change the image.
COPY --chmod=0755 entrypoint.sh /usr/local/bin/launcher
COPY --chmod=0755 source-sha256.sh /usr/local/bin/source-sha256
COPY --chmod=0644 supervisord.conf /etc/supervisord.conf

# The launcher commit this image is built from, reported by the entrypoint.
# CI sets it to github.sha; a rebuild must pass the same commit.
ARG LAUNCHER_COMMIT
RUN <<EOS
set -eu
printf '%s' "$LAUNCHER_COMMIT" | grep -Eqx '[0-9a-f]{40}' || { echo "LAUNCHER_COMMIT must be a full 40-hex commit" >&2; exit 1; }
mkdir -p /etc/private-ai-launcher
printf 'https://github.com/redpill-ai/private-ai-launcher@%s\n' "$LAUNCHER_COMMIT" > /etc/private-ai-launcher/source
EOS

# Verify the build toolchain is present. (No app source is baked in — the image
# only COPYs its scripts; everything else is cloned at runtime.)
RUN uv --version && cargo --version && supervisord --version

EXPOSE 8086
ENTRYPOINT ["/usr/local/bin/launcher"]

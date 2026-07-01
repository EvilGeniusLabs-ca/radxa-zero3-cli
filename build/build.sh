#!/usr/bin/env bash
# Build the Radxa Zero 3 Debian CLI image with rsdk (the eglrdsk fork) and stage a
# compressed .img.xz artifact under ./artifacts for CI to collect.
#
# rsdk builds run INSIDE its devcontainer (the host has no jsonnet/bdebstrap). This
# script drives that flow non-interactively; the invocation was validated on Beelink
# (2026-06-28). Full background + gotchas: Documentation/rsdk-build-notes.md.
#
# Prereqs on the host/runner: Docker (privileged — rsdk uses devcontainers), git, npm,
# and xz. The devcontainer pulls a Nix toolchain on first build (slow, one-time per
# container).
set -euo pipefail

PRODUCT="${PRODUCT:-radxa-zero3}"
SUITE="${SUITE:-bookworm}"        # bookworm only for now; trixie later
EDITION="${EDITION:-cli}"

# Image version: derived from git tags (SemVer vX.Y.Z), the single source of truth.
# On a tagged commit -> "v0.1.0"; between tags -> "v0.1.0-3-gabc1234"; no tags -> short
# sha. Captured here, before we cd into the eglrdsk clone, so it describes THIS repo.
# In CI the tag checkout makes `git describe` return exactly the tag.
VERSION="${VERSION:-$(git describe --tags --always --dirty 2>/dev/null || echo dev)}"

# Pinned GPLv3 fork of rsdk (public GitHub mirror — anonymous clone, also the GPLv3
# source for distributed images). Bump EGLRDSK_REF to move the build forward.
EGLRDSK_URL="${EGLRDSK_URL:-https://github.com/EvilGeniusLabs-ca/eglrdsk.git}"
EGLRDSK_REF="${EGLRDSK_REF:-95e4d43}"   # zero3-cli @ tzdata + boot fix (rsetup owns ssh)
EGLRDSK_DIR="${EGLRDSK_DIR:-$PWD/eglrdsk}"   # fresh checkout by default; point at an existing clone to reuse
ARTIFACTS="${ARTIFACTS:-$PWD/artifacts}"

# Build flags. --no-cache forces a full rootfs rebuild every run. This is the correct
# default for a release builder: rsdk otherwise reuses a cached out/.../rootfs.tar and
# silently SKIPS the package install + customize-hooks, so edition changes (packages,
# host-key/ssh/boot hooks) never reach the image. Correctness over the ~20 min saved.
# Override with BUILD_FLAGS="" only for a throwaway image-gen-only iteration.
BUILD_FLAGS="${BUILD_FLAGS:---no-cache}"

# 1. Fetch the SDK at the pinned commit.
if [ ! -d "$EGLRDSK_DIR/.git" ]; then
  git clone "$EGLRDSK_URL" "$EGLRDSK_DIR"
fi
git -C "$EGLRDSK_DIR" fetch --tags origin
git -C "$EGLRDSK_DIR" checkout --detach "$EGLRDSK_REF"
git -C "$EGLRDSK_DIR" submodule update --recursive --init

cd "$EGLRDSK_DIR"
export PATH="$PWD/src/bin:$PWD/node_modules/.bin:$PATH"
command -v devcontainer >/dev/null 2>&1 || npm install @devcontainers/cli

# Container-side workspace path (devcontainer mounts the parent at /workspaces).
WS="/workspaces/$(basename "$EGLRDSK_DIR")"

# The devcontainer runs as a non-root user (vscode, uid 1000) and writes into the
# bind-mounted workspace (package-lock.json, .devenv, build outputs). In CI this script
# runs as root and the checkout is root-owned, so that user can't write -> EACCES. (On
# the Beelink host it never bites: build.sh runs as the uid-1000 user that matches
# vscode.) Open the tree up so the container user can write.
chmod -R a+rwX "$EGLRDSK_DIR"

# 2. Bring up the devcontainer. We call @devcontainers/cli directly rather than
#    `rsdk devcon up`: rsdk's wrapper refuses to run from inside a container
#    ("Already inside of container."), and in CI this script runs inside the
#    docker:27-dind job container. `devcontainer up` talks to the in-container Docker
#    daemon, and because that daemon shares this container's filesystem the workspace
#    bind-mount resolves correctly. --remove-existing-container clears any stale
#    container for this workspace first. (rsdk's wrapper is just this command plus a
#    blocking keep-alive; the plain CLI returns once the container is up, so no
#    background-and-poll dance is needed.)
echo ">> Bringing up devcontainer..."
devcontainer up --workspace-folder "$PWD" --remove-existing-container

# Sanity-check we can exec into it before the long build.
devcontainer exec --workspace-folder "$PWD" true \
  || { echo "devcontainer did not come up" >&2; exit 1; }

# 3. Provision the build toolchain (bdebstrap/mmdebstrap/qemu + arm64 cross deps;
#    idempotent — skipped if already present) and build, inside the container.
#    ~/.nix-profile/bin puts direnv on PATH for a non-interactive shell; `direnv exec`
#    then loads the devenv (jsonnet etc.) for the build.
echo ">> Building ${PRODUCT} ${SUITE} ${EDITION} (~40 min)..."
devcontainer exec --workspace-folder "$PWD" bash -c '
  set -euo pipefail
  export PATH=$HOME/.nix-profile/bin:$PATH
  cd '"$WS"'
  direnv allow . >/dev/null 2>&1 || true
  # Provision AND build inside the same direnv context: rsdk/make/bdebstrap only exist
  # once the devenv is loaded. Running the bdebstrap check outside direnv fails with
  # "rsdk: command not found", so a fresh devcontainer never gets the toolchain and a
  # --no-cache rootfs build dies on "bdebstrap: command not found".
  direnv exec . bash -c "
    set -euo pipefail
    command -v bdebstrap >/dev/null 2>&1 || { rsdk setup && make devcontainer_setup; }
    rsdk build '"$BUILD_FLAGS $PRODUCT $SUITE $EDITION"'
  "
'

# 4. Compress the image into the CI artifact.
OUT="$PWD/out/${PRODUCT}_${SUITE}_${EDITION}/output.img"
[ -f "$OUT" ] || { echo "Build did not produce $OUT" >&2; exit 1; }
mkdir -p "$ARTIFACTS"
ART="$ARTIFACTS/radxa-zero3-${EDITION}-${SUITE}-${VERSION}.img.xz"
echo ">> Compressing -> $ART"
xz -T0 -c "$OUT" > "$ART"
ls -lh "$ART"
echo ">> Done. (devcontainer left running; 'docker rm -f' it or 'rsdk devcon' to reuse.)"

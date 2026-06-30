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

# 2. Bring up the devcontainer. `rsdk devcon up` is `devcontainer up
#    --remove-existing-container`, and that command ATTACHES to the container's keep-alive
#    loop, so it NEVER returns — it must run backgrounded while we poll for readiness.
#    Race hazard (broke reused runners): --remove-existing-container tears down a
#    pre-existing container, and a naive poll can pass against that old container in the
#    instant before it's removed; the build then execs into the now-gone container and
#    dies with "Dev container not found". Fix: remove any stale container for THIS
#    workspace ourselves first, so the only container the poll can ever see is the fresh
#    one rsdk creates. (A truly fresh CI runner has nothing to remove — harmless no-op.)
echo ">> Removing any stale devcontainer for this workspace..."
docker ps -aq --filter "label=devcontainer.local_folder=$PWD" | xargs -r docker rm -f >/dev/null 2>&1 || true

echo ">> Bringing up devcontainer..."
rsdk devcon up >/tmp/eglrdsk-devcon-up.log 2>&1 &
devcon_pid=$!
ready=0
for _ in $(seq 1 180); do
  if devcontainer exec --workspace-folder "$PWD" true >/dev/null 2>&1; then ready=1; break; fi
  # `rsdk devcon up` normally blocks forever; if its PID is gone it errored — fail fast
  # instead of polling for the full timeout.
  kill -0 "$devcon_pid" 2>/dev/null || break
  sleep 5
done
[ "$ready" = 1 ] || { echo "devcontainer did not become ready" >&2; tail -n 30 /tmp/eglrdsk-devcon-up.log >&2; exit 1; }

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

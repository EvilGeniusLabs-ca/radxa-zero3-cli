#!/usr/bin/env bash
# Local build wrapper for the Radxa Zero 3 Debian CLI image.
#
# Prereqs: a Linux host with Docker (rsdk uses devcontainers) + npm.
# Reference: https://docs.radxa.com/en/som/cm/cm3/low-level-dev/rsdk
#
# !! SKELETON: validate this flow with a real manual build, then lock it in here
#    and mirror the proven steps into .gitlab-ci.yml (build:image).
set -euo pipefail

PRODUCT="${PRODUCT:-radxa-zero3}"
SUITE="${SUITE:-bookworm}"   # bookworm | trixie
EDITION="${EDITION:-cli}"

echo "TODO: rsdk setup + build for ${PRODUCT} ${SUITE} ${EDITION}"
echo
echo "Intended flow (to validate):"
echo "  git clone --recurse-submodules https://github.com/RadxaOS-SDK/rsdk.git"
echo "  cd rsdk"
echo "  npm install @devcontainers/cli   # + add to PATH"
echo "  rsdk devcon up && rsdk shell"
echo "  rsdk build ${PRODUCT} ${SUITE} ${EDITION}"
echo
echo "Then: move the produced .img.xz into ./artifacts/ for the CI to pick up."
exit 1

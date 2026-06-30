#!/usr/bin/env bash
# install-to-emmc.sh — write a fresh Radxa Zero 3 CLI image to the onboard eMMC.
#
# Runs ON the board, booted from the SD card. Clears the eMMC and writes a pristine
# image (.img or .img.xz) to it, bootloader included. Because the image carries the
# Rockchip idbloader + U-Boot at the correct sector offsets (ahead of partition 1), a
# whole-device write reproduces a bootable layout with no offset guesswork — the same
# bytes that make the SD boot. After this, power off, remove the SD, and the board
# boots from eMMC; first boot regenerates SSH host keys + machine-id (unique per unit).
#
#   sudo ./install-to-emmc.sh [options] [image.img[.xz]]
#
# With an image argument, that file is used. With NO argument, the script checks for
# connectivity to GitHub and downloads the latest released image for the chosen suite
# from the public repo, then installs that.
#
# Options:
#   -y, --yes        Skip the interactive wipe confirmation (for provisioning automation).
#       --erase-boot Also zero the eMMC boot0/boot1 hardware partitions. Off by default.
#                    Use if a stale bootloader in boot0 wins the boot-priority race and
#                    the board won't boot from the freshly written user area.
#       --no-grow    Don't grow the rootfs here; let first-boot growroot expand it.
#   -h, --help       This help.
#
# Environment:
#   GH_REPO        GitHub repo for the latest-image download
#                  (default EvilGeniusLabs-ca/radxa-zero3-cli).
#   SUITE          Debian suite to match in the release assets (default bookworm).
#   DOWNLOAD_DIR   Where a downloaded image is staged (default /var/tmp).
#
# Generic, public-safe helper. GlyphDeck-specific provisioning (payloads, app install)
# does NOT belong here — that stays in the private device layer.
set -euo pipefail

ASSUME_YES=0
ERASE_BOOT=0
GROW=1
IMAGE=""

GH_REPO="${GH_REPO:-EvilGeniusLabs-ca/radxa-zero3-cli}"
SUITE="${SUITE:-bookworm}"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-/var/tmp}"
DOWNLOADED_FILE=""        # set when we download, so we can clean it up on success

die() { echo "ERROR: $*" >&2; exit 1; }
usage() { sed -n '2,/^set -euo/p' "$0" | sed 's/^# \{0,1\}//; /^set -euo/d'; exit "${1:-0}"; }

# --- HTTP helpers (curl preferred, wget fallback) ---
http_get() {  # $1=url -> stdout
    if command -v curl >/dev/null 2>&1; then curl -fsSL --connect-timeout 10 --retry 2 "$1"
    elif command -v wget >/dev/null 2>&1; then wget -qO- --timeout=10 "$1"
    else die "neither curl nor wget is available to reach GitHub."; fi
}
http_download() {  # $1=url $2=dest
    if command -v curl >/dev/null 2>&1; then curl -fL --connect-timeout 10 --retry 2 -o "$2" "$1"
    elif command -v wget >/dev/null 2>&1; then wget --timeout=10 -O "$2" "$1"
    else die "neither curl nor wget is available to download the image."; fi
}

# --- Resolve the latest released image from GitHub into $IMAGE ---
fetch_latest_image() {
    local api="https://api.github.com/repos/${GH_REPO}/releases/latest"
    echo ">> No image given — looking up the latest ${SUITE} image from ${GH_REPO}..." >&2

    # Connectivity: the GitHub API must be reachable before we promise a download.
    if ! http_get "https://api.github.com" >/dev/null 2>&1; then
        die "no connectivity to GitHub (api.github.com unreachable). Connect to a network, or pass an image file."
    fi

    local json url name dest
    json="$(http_get "$api")" || die "could not query the latest release ($api)."
    # Pick the .img.xz asset whose name carries the chosen suite.
    url="$(printf '%s\n' "$json" \
        | grep -oE '"browser_download_url":[[:space:]]*"[^"]+\.img\.xz"' \
        | sed -E 's/.*"(https[^"]+)".*/\1/' \
        | grep -- "-${SUITE}-" \
        | head -n1 || true)"
    [ -n "$url" ] || die "no ${SUITE} .img.xz asset in the latest release of ${GH_REPO}. (Has a release been published?)"

    name="$(basename "$url")"
    dest="${DOWNLOAD_DIR%/}/$name"
    mkdir -p "$DOWNLOAD_DIR"
    echo ">> Latest ${SUITE} image: $name" >&2
    echo ">> Downloading -> $dest" >&2
    http_download "$url" "$dest" || die "download failed: $url"
    [ -s "$dest" ] || die "downloaded file is empty: $dest"
    DOWNLOADED_FILE="$dest"
    IMAGE="$dest"
}

while [ $# -gt 0 ]; do
    case "$1" in
        -y|--yes)     ASSUME_YES=1 ;;
        --erase-boot) ERASE_BOOT=1 ;;
        --no-grow)    GROW=0 ;;
        -h|--help)    usage 0 ;;
        -*)           die "unknown option: $1 (see --help)" ;;
        *)            [ -z "$IMAGE" ] || die "only one image may be given"; IMAGE="$1" ;;
    esac
    shift
done

[ "$(id -u)" -eq 0 ] || die "must run as root (sudo)."

# --- Identify the device we booted from (must NOT be the target) ---
root_src="$(findmnt -no SOURCE / || true)"
[ -n "$root_src" ] || die "cannot determine the root device."
root_disk="$(lsblk -no pkname "$root_src" 2>/dev/null || true)"
[ -n "$root_disk" ] || die "cannot resolve the root disk from $root_src."
root_disk="/dev/$root_disk"

# --- Identify the eMMC: the mmcblk disk that exposes a boot0 hardware partition ---
# (SD cards have no boot0/boot1; the onboard eMMC does. This is independent of whether
#  the eMMC enumerates as mmcblk0 or mmcblk1.) Done before any download so a board with
#  no eMMC fails fast instead of pulling ~700 MB first.
EMMC=""
for boot in /dev/mmcblk*boot0; do
    [ -e "$boot" ] || continue
    EMMC="${boot%boot0}"
    break
done
[ -n "$EMMC" ]            || die "no eMMC found (no /dev/mmcblk*boot0). Is this a Zero 3 with eMMC?"
[ "$EMMC" != "$root_disk" ] || die "eMMC ($EMMC) is the device we booted from — refusing. Boot from the SD card."
[ -b "$EMMC" ]           || die "$EMMC is not a block device."

# --- Resolve the image: use the one passed, else download the latest release ---
if [ -n "$IMAGE" ]; then
    [ -r "$IMAGE" ] || die "image not readable: $IMAGE"
else
    fetch_latest_image    # sets IMAGE (+ DOWNLOADED_FILE for cleanup on success)
fi

emmc_size="$(lsblk -dno SIZE "$EMMC" 2>/dev/null | tr -d ' ')"
emmc_model="$(lsblk -dno MODEL "$EMMC" 2>/dev/null | sed 's/ *$//')"

cat <<EOF

  Source image : $IMAGE
  Target eMMC  : $EMMC  (${emmc_size:-?}, ${emmc_model:-unknown})
  Booted from  : $root_disk
  Erase boot0/1: $([ "$ERASE_BOOT" = 1 ] && echo yes || echo no)

  ALL DATA ON $EMMC WILL BE WIPED.
EOF

if [ "$ASSUME_YES" != 1 ]; then
    printf '  This will WIPE the eMMC. Type the target device path to confirm (%s): ' "$EMMC"
    read -r reply
    [ "$reply" = "$EMMC" ] || die "confirmation did not match — aborted."
fi

# --- Unmount anything currently mounted off the eMMC ---
for part in $(lsblk -lno NAME "$EMMC" | tail -n +2); do
    umount -f "/dev/$part" 2>/dev/null || true
done

# --- Clear the eMMC user area ---
echo ">> Clearing $EMMC ..."
wipefs -a "$EMMC" >/dev/null 2>&1 || true
# Fast full discard if supported (clears any stale backup GPT past the image tail too);
# fall back to zapping the GPT headers at both ends.
if ! blkdiscard -f "$EMMC" 2>/dev/null; then
    dd if=/dev/zero of="$EMMC" bs=1M count=32 conv=fsync status=none 2>/dev/null || true
    end="$(( $(blockdev --getsz "$EMMC") / 2048 - 8 ))"   # last ~8 MiB, in MiB units
    dd if=/dev/zero of="$EMMC" bs=1M seek="$end" conv=fsync status=none 2>/dev/null || true
fi

# --- Optionally erase the eMMC boot hardware partitions ---
if [ "$ERASE_BOOT" = 1 ]; then
    for hb in "${EMMC}boot0" "${EMMC}boot1"; do
        [ -b "$hb" ] || continue
        ro="/sys/block/$(basename "$hb")/force_ro"
        echo ">> Erasing $hb ..."
        [ -e "$ro" ] && echo 0 > "$ro" || true
        dd if=/dev/zero of="$hb" bs=1M conv=fsync status=none 2>/dev/null || true
        [ -e "$ro" ] && echo 1 > "$ro" || true
    done
fi

# --- Write the image (bootloader + all partitions) to the eMMC ---
echo ">> Writing image to $EMMC ..."
case "$IMAGE" in
    *.xz) xzcat "$IMAGE" | dd of="$EMMC" bs=4M conv=fsync status=progress ;;
    *)    dd if="$IMAGE" of="$EMMC" bs=4M conv=fsync status=progress ;;
esac
sync
partprobe "$EMMC" 2>/dev/null || true

# --- Grow the rootfs (last partition) to fill the eMMC ---
# The image ships cloud-initramfs-growroot, so first boot would expand it anyway; doing
# it here too is belt-and-suspenders and harmless if the tools are present.
if [ "$GROW" = 1 ]; then
    rootpart="$(lsblk -lno NAME,TYPE "$EMMC" | awk '$2=="part"{n=$1} END{print n}')"
    if [ -n "$rootpart" ] && command -v growpart >/dev/null 2>&1; then
        partnum="$(echo "$rootpart" | grep -oE '[0-9]+$')"
        echo ">> Growing /dev/$rootpart to fill $EMMC ..."
        growpart "$EMMC" "$partnum" 2>/dev/null || echo "   (growpart: nothing to do)"
        partprobe "$EMMC" 2>/dev/null || true
        command -v resize2fs >/dev/null 2>&1 && e2fsck -fp "/dev/$rootpart" >/dev/null 2>&1 \
            && resize2fs "/dev/$rootpart" || true
    else
        echo ">> Skipping grow (growpart unavailable); first-boot growroot will expand it."
    fi
fi

sync

# --- Clean up a downloaded image (only reached on success; kept on failure for retry) ---
if [ -n "$DOWNLOADED_FILE" ]; then
    echo ">> Removing downloaded image $DOWNLOADED_FILE"
    rm -f "$DOWNLOADED_FILE"
fi

echo ">> Done. Power off, remove the SD card, and boot from eMMC."

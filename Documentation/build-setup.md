# Build Setup and the `eglrdsk` Fork

How the Radxa Zero 3 CLI image gets built, why it depends on a second repository,
and what has been done so far. Read this alongside `rsdk-build-notes.md`, which holds
the deeper research and the rsdk source-code recon.

## Two repositories, two jobs

The build is split across two repos on purpose:

| Repo | Role | Remote |
| --- | --- | --- |
| **radxa-zero3-cli** (this one) | The image-builder: `build/build.sh`, the CI pipeline, release notes, generic `customize-hooks/`, and docs. Public, MIT. | `gitlab.evilgeniuslabs.ca/eg-projects/radxa-zero3-cli` |
| **eglrdsk** | Our fork of Radxa's `rsdk` SDK, carrying the `cli` edition we authored for the Zero 3. GPLv3. | `github.com/EvilGeniusLabs-ca/eglrdsk` (public; dev mirror on GitLab `eg-projects/eglrdsk`) |

This repo never vendors a copy of the SDK. It *points at* `eglrdsk`: `build.sh` and the
CI `build:image` job clone `eglrdsk` at a pinned commit (the public GitHub URL) and run the
build from there.

## Why `eglrdsk` is required

The fork is not a convenience; the build cannot work without it. Three reasons:

1. **`cli` is not a stock edition for `radxa-zero3`.** Upstream rsdk lists only
   `["kde"]` for this board in `products.json`, so `rsdk build radxa-zero3 bookworm cli`
   is rejected outright. Radxa discontinued the CLI image, and that decision is baked into
   the upstream SDK config. To build a CLI image at all we have to add the edition
   ourselves, which means editing rsdk — i.e. a fork.

2. **The boot fix has to live inside the edition.** The discontinued CLI image hung at
   boot because U-Boot forced an interactive serial-menu selection over UART2 on a headless
   board. The fix (set `U_BOOT_PROMPT`/`U_BOOT_TIMEOUT` to `0` and let `u-boot-update`
   regenerate `extlinux.conf`) is a rootfs customize-hook that has to run during the rsdk
   build. It belongs in the edition definition, which only exists in the fork.

3. **Reproducibility.** Stock rsdk `main` drifts with every upstream push, so an unpinned
   build is not repeatable. Pinning `eglrdsk` to a known commit means a tag built today and
   the same tag rebuilt in six months produce the same image.

In short: the CLI edition and its boot fix are *our* additions to the SDK, and CI needs a
stable, pinned source for them. `eglrdsk` is that source.

## What lives in `eglrdsk`

Forked from upstream rsdk at commit `6e6a42b`, on branch `zero3-cli`. Two files changed
from stock:

- `src/share/rsdk/configs/products.json` — adds `"cli"` to `radxa-zero3`'s
  `supported_edition` (now `["kde", "cli"]`).
- `src/share/rsdk/build/mod/packages/cli.libjsonnet` — keeps the stock lean `base_packages`
  set and adds an rk3566-guarded block. The guard (`product_soc_array(product)`) keeps the
  change scoped to this SoC so it never leaks into other products or the `kde` edition. The
  block carries the U-Boot serial-menu boot fix as a `customize-hook`.

`origin` in the fork still points at upstream rsdk so we can pull future fixes and rebase;
`eglrdsk` is the push remote for our branch.

## Hardware that must work out of the box

These are hard requirements for the image, not nice-to-haves. The `cli` edition pins
them so the kde-to-cli edition delta can never silently drop them:

- **Wi-Fi and Bluetooth (Zero 3W, AIC8800D80).** Wi-Fi is SDIO; Bluetooth is UART on
  `ttyS1`. The driver is the out-of-tree DKMS pair `aic8800_bsp` + `aic8800_fdrv`, and BT
  only comes up because `rsetup` ships systemd units that reset the radio and run
  `hciattach` on `ttyS1`. The edition pins `aic8800-firmware`, `aic8800-sdio-dkms`,
  `rsetup-config-aic8800-ttys1`, and `bluez`. The full vendor-stack analysis is in
  `bluetooth-provisioning.md`.
- **eMMC install + central config tool.** `rsetup` is Radxa's equivalent of
  `armbian-config` and is also the in-image eMMC installer. It plus `radxa-bootutils` come
  from `core`, inherited by `cli`.
- **Ethernet (Zero 3E).** The `radxa-zero3` product covers the 3E, whose networking is
  wired Ethernet from the BSP kernel; nothing edition-specific needed.

## How a build resolves the fork

`build/build.sh` now implements this (and the CI `build:image` job runs it). In outline:

```bash
git clone https://github.com/EvilGeniusLabs-ca/eglrdsk.git eglrdsk
cd eglrdsk
git checkout 07c43c1                   # pinned commit (EGLRDSK_REF), not a moving branch
npm install @devcontainers/cli
rsdk devcon up                         # builds + holds the container (backgrounded in build.sh)
# inside the container, non-interactively:
#   rsdk setup && make devcontainer_setup   (one-time: bdebstrap/mmdebstrap/qemu)
#   direnv exec . rsdk build radxa-zero3 bookworm cli  -> out/.../output.img
# then: xz output.img -> artifacts/radxa-zero3-cli-bookworm.img.xz
```

The full devcontainer flow and its gotchas are in `rsdk-build-notes.md` ("First build:
SUCCESS"); `build.sh` is the executable version.

`build.sh` today is a deliberate failing stub that still references stock upstream; pointing
it at `eglrdsk` and locking the exact commands is part of the remaining work below.

## Progress so far (2026-06-22, Beelink)

Hands-on work happens on the Beelink Linux box. Done:

- Toolchain installed: Docker, npm/node, `qemu-user-static` + `binfmt-support`,
  `@devcontainers/cli` 0.72.0.
- rsdk cloned to `~/Projects/eglrdsk`, fork remote added, branch `zero3-cli` created off
  upstream `6e6a42b`.
- Recon of the rsdk edition machinery (how `cli`/`kde` resolve, the kde-vs-cli package
  delta, where the boot fix has to go). Full detail in `rsdk-build-notes.md`.
- Authored the `cli` edition: the two `eglrdsk` file changes above, committed (`b9a48b2`)
  and pushed to `eglrdsk` `zero3-cli`.
- Documented the recon and plan here and in `rsdk-build-notes.md`, committed (`7aef5d2`)
  and pushed to `radxa-zero3-cli` `main`.

## Remaining work

- `rsdk devcon up`, then `rsdk build --dry-run radxa-zero3 bookworm cli` to confirm the
  edition resolves before a full multi-hour build.
- First full build, then flash and validate on hardware:
  - Boots unattended over serial (the boot fix worked, no U-Boot menu hang).
  - eMMC present: `lsblk` shows `mmcblk0` with `boot0`/`boot1`; `rsetup` can install to it.
  - Wi-Fi: `iw dev` shows `wlan0`; the `aic8800` modules are loaded.
  - Bluetooth: `hciconfig -a` shows `hci0` Bus: UART, UP RUNNING; `bluetoothctl show` lists
    a powered controller; `rsetup-hciattach@ttyS1.service` is active.
  - If wireless is missing, the precise fix is already pinned in the edition — confirm those
    packages actually installed (DKMS built against the BSP kernel; see issue notes).
- **Verify-on-first-build:** the boot-fix hook logs `radxa.conf` before/after so the first
  real build confirms the actual variable names in that file. Adjust if they differ, then
  drop the logging.
- Pin `eglrdsk` to a specific commit and point `build/build.sh` and the CI `build:image` job
  at the fork instead of stock upstream.

## Flashing the built image to an SD card (build box)

The build writes a compressed image to
`~/Projects/eglrdsk/out/radxa-zero3_bookworm_cli/output.img.xz`. To write it straight to an
SD card without unpacking it to disk first, pipe `xzcat` into `dd`:

```bash
xzcat ~/Projects/eglrdsk/out/radxa-zero3_bookworm_cli/output.img.xz \
  | sudo dd of=/dev/sda bs=4M conv=fsync status=progress
```

- **Check the target device first.** `/dev/sda` is an example — run `lsblk` and confirm the
  card's device node before running `dd`. Writing to the wrong device destroys it.
- `conv=fsync` flushes the write before `dd` exits; `status=progress` shows throughput.
- `sync` after it returns is cheap insurance before pulling the card.

## Fork visibility — resolved: public on GitHub

rsdk is **GPLv3**, so our `eglrdsk` fork is GPLv3 too. Distributing images built from it
(public donationware) requires the corresponding modified source to be publicly available.
The GitLab instance (`gitlab.evilgeniuslabs.ca`) is **not internet-reachable**, so it cannot
serve that purpose — public visibility there would not help the community and was blocked by
instance/group policy anyway. So the public source lives on GitHub:
**`github.com/EvilGeniusLabs-ca/eglrdsk`** (public). `build.sh`/CI clone it anonymously, and
it doubles as the GPLv3 corresponding source for the distributed image. Because the build
pins by commit SHA, the published source provably matches what built the image.

The GitLab `eg-projects/eglrdsk` stays as a private dev mirror; push `eglrdsk` updates to the
GitHub public repo whenever `EGLRDSK_REF` is bumped. The fork retains the verbatim GPLv3
`LICENSE`; our changes are additions to existing GPL files. (This `radxa-zero3-cli` repo stays
MIT — it invokes rsdk rather than including its code.)

## Scope: Bookworm for now

Debian **Bookworm** CLI is the active and only target for the time being; **Trixie is
deferred**. Keep the edition and docs focused on bookworm until that changes.

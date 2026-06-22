# rsdk Build Notes — research findings (2026-06-22)

Pre-build research done from the Windows session before the first hands-on `rsdk`
run on Beelink. Everything below was gathered from docs/repos via web research —
**validated facts** are confirmed against authoritative sources; **to confirm on
Beelink** items still need eyes on the real SDK source. Sources listed at the end.

## Validated rsdk flow

- **Setup (confirmed by the rsdk docs + a real-world Zero 3W build):**
  ```bash
  sudo apt-get install -y git qemu-user-static binfmt-support npm docker.io
  sudo usermod -aG docker "$USER"          # re-login after this
  git clone --recurse-submodules https://github.com/RadxaOS-SDK/rsdk.git
  cd rsdk
  npm install @devcontainers/cli
  export PATH="$PWD/src/bin:$PWD/node_modules/.bin:$PATH"   # <-- required, was missing from build.sh
  rsdk devcon up
  rsdk shell            # (docs also show `rsdk devcon` to enter the container)
  ```
- **Build syntax:** `rsdk build [options] <product> [suite] [edition]` — suite/edition optional (default to the first element of the product's arrays in `products.json`).
- **Output path is deterministic:** `out/${product}_${suite}_${edition}/output.img` (default image name `output.img`; override with `-i|--image-name`).
- **No built-in compression.** There is no `--compress`/xz flag. The official `.img.xz` release artifacts are produced by a separate `xz` step *after* the build. `build.sh` must compress `output.img` → `.img.xz` itself before CI picks it up (`artifacts/*.img.xz`).
- Useful flags: `--dry-run` (generate build metadata and exit — cheap first-run sanity check), `--no-cache`, `-d|--debug`.

## The blocker: `cli` is not a stock edition for `radxa-zero3`

Confirmed verbatim (twice) against upstream `src/share/rsdk/configs/products.json`:

```json
{
  "product": "radxa-zero3",
  "soc": ["rk3566"],
  "supported_suite":  ["bookworm"],
  "supported_edition": ["kde"]
}
```

So `rsdk build radxa-zero3 bookworm cli` **will be rejected** — `cli` isn't a valid
edition for this product. This is the discontinuation reaching into the SDK config.

- Editions are **package-dependency-driven**, not a single manifest — spread across package-category jsonnet (e.g. `src/share/rsdk/build/mod/packages/categories/core.libjsonnet`). The maintainers state this is intentional.
- A generic `cli` edition **does still exist and is actively maintained for other boards** (e.g. Dec 2025 "add CLI variant to Allwinner products"; Rock 5B has a community CLI-only build). So the machinery is alive — `radxa-zero3` just isn't wired to it.

### Decision: define a proper `cli` edition (option 2, hybrid)

Chosen approach — start from the existing maintained `cli` edition as the base, then
define/tune the package categories for what the Zero 3 (rk3566) specifically needs.
Inherit the working edition logic; author only the board-specific delta. **Do not**
build from a blank sheet (reinvents the generic CLI meta-packages) and **do not**
build KDE-then-strip (fat intermediate, fights "lean from the start").

Implication: `build.sh` and CI clone **our fork/pin of rsdk**, not stock upstream —
a fork also makes CI reproducible (stock `main` drifts).

### Recon on Beelink (2026-06-22): how editions resolve (mechanism for option 2)

Read the actual SDK source (rsdk HEAD `6e6a42b`) to map the edition machinery we'll
author against. This is the recon step — NOT a green light to ship stock `cli`.

- `src/share/rsdk/build/mod/packages.libjsonnet` dispatches `edition` → package set
  **by name** (`cli`/`kde`/`xfce`/`sway`/`i3`/`core`/`gnome`), each called with `product`
  as an argument. Editions are global functions, not per-product manifests.
- `mod/packages/cli.libjsonnet` is literally just `base_packages(...)` — the lean base,
  parametrized by `product` + `vendor_packages`. `kde.libjsonnet` = base + the desktop
  category layer. So the kde-vs-cli delta lives in the package **categories**
  (`mod/packages/categories/{base,core,desktop}.libjsonnet`), which is where our tuning goes.
- Board hardware (BSP) enters via `vendor_packages`, keyed by **product**, independent of
  edition. `kde` already builds for radxa-zero3, so the BSP is available to our cli edition.
- Precedent for the *shape*: `rock-3c` is our exact twin (rk3566, kde-only); `radxa-rk3528`,
  `radxa-cm5-io`, `rock-5c`, `rock-5d` ship `["kde","cli"]`. 13 products list `cli`.

**Decision stands = option 2.** Flipping `supported_edition` to build the stock `cli`
as-is is option 1 and is explicitly rejected (`guidance.txt`): that stock/discontinued
image is what we're REPLACING, so "build it and see if it boots" is not a milestone.

**Deliverable:** OUR tuned `cli` edition for rk3566 — authored package-category jsonnet
(tune `base`/`core` categories for the Zero 3 headless target), built against a
**forked/pinned rsdk**, with the U-Boot serial-menu fix (prompt/timeout=`0` + `u-boot-update`)
baked in. Use `rsdk build --dry-run` to confirm OUR edition resolves before any full build.

### Category map + authoring surface (the kde-vs-cli delta)

The edition layering, confirmed from source:

```text
core.libjsonnet   = boot foundation: init/sudo/login, kernel-install essential-hook
                    (task-<product>, linux-image, systemd-boot), radxa-firmware/udev,
                    ssh, bluetooth, NetworkManager, wpasupplicant, rsetup-config-first-boot
base.libjsonnet   = core + headless userland: curl/htop/vim/tmux/samba, firmware-iwlwifi/
                    firmware-linux, pipewire-audio, gpiod/i2c-tools/spi-tools,
                    radxa-otgutils, libmraa, *-terminfo            <- stock `cli` stops here
desktop.libjsonnet= base + GUI: mesa/vulkan/gstreamer/plymouth/firefox/cups/xdg/maliit
kde.libjsonnet    = desktop + KDE app list + gdm                  <- only edition wired for zero3
```

- **kde − cli = the whole desktop + KDE + gdm layer.** Our cli target is `core`+`base`.
- **AIC8800 Wi-Fi/BT is edition-independent** — pulled by the BSP via core's kernel-install
  hook (`task-radxa-zero3` + `radxa-firmware`). cli gets it for free.
- **Keep our tuning board-scoped.** Editing `base`/`core` raw hits every product+edition
  (kde inherits `base`). Guard rk3566-specific deltas with `product_soc_array(product)` —
  the same pattern `kde.libjsonnet` uses to special-case a733.
- **Boot fix is a hook, not a package.** The U-Boot serial-menu fix edits
  `/usr/share/u-boot-menu/conf.d/radxa.conf` (prompt/timeout=`0`) + `u-boot-update`; bake it
  as a customize-hook in our edition (and ensure it survives `apt upgrade`).

### Decisions made / open

1. **Fork location — DECIDED (2026-06-22):** GitLab `eg-projects/rsdk` (same host as origin),
   pinned to a commit. `build.sh`/CI clone *that*, not stock upstream. Stock pin to base off:
   rsdk HEAD `6e6a42b`. The empty GitLab project must be created (web UI / token) before the
   first push — no `glab` on Beelink yet.
2. **Author in-place vs. dedicated edition name? — DECIDED.** Keep edition name `cli`; the
   rk3566 tuning lives as a `product_soc_array(product)`-guarded delta in
   `mod/packages/cli.libjsonnet` (cli-only AND board-scoped — won't touch `kde`, which also
   pulls `base`). A `--dry-run` here inspects the *resolved manifest* — legitimate recon,
   NOT the rejected "build the old cli and boot it" milestone.

### Local changes authored (2026-06-22, branch `zero3-cli` in `~/Projects/eglrdsk`)

Fork remote `eglrdsk` → `https://gitlab.evilgeniuslabs.ca/eg-projects/eglrdsk.git` (project
created). `origin` still = stock upstream (for rebasing). Branch `zero3-cli` off `6e6a42b`.
Two files changed (`node_modules` gitignored; incidental `package-lock.json` churn reverted):

- `src/share/rsdk/configs/products.json` — radxa-zero3 `supported_edition` → `["kde","cli"]`.
- `src/share/rsdk/build/mod/packages/cli.libjsonnet` — keeps stock `base_packages`, adds an
  rk3566-guarded block: a `customize-hooks` boot fix that sets `U_BOOT_PROMPT`/`U_BOOT_TIMEOUT`
  to `0` in `/usr/share/u-boot-menu/conf.d/radxa.conf` (rootfs.jsonnet's later `u-boot-update`
  regenerates `extlinux.conf`). No package trims yet — lean stock base first, trim after a
  verified boot.

**VERIFY-ON-FIRST-BUILD:** the hook `cat`s radxa.conf before/after so the first real build
confirms the actual variable names (research said "prompt/timeout"; exact var names in the
Radxa conf are unconfirmed). If they differ, adjust the `sed`/`grep` vars and drop the logging.

**Not yet:** committed/pushed; `rsdk devcon up` (container pull); `rsdk build --dry-run
radxa-zero3 bookworm cli`.

### Toolchain ready on Beelink (2026-06-22)

`~/Projects/eglrdsk` cloned (HEAD `6e6a42b`, submodules in). `qemu-user-static`+`binfmt-support` installed.
`npm install @devcontainers/cli` done (devcontainer 0.72.0). `rsdk` runs from
`~/Projects/eglrdsk/src/bin/rsdk` after `export PATH="$PWD/src/bin:$PWD/node_modules/.bin:$PATH"` (re-export
per shell).

## First build: SUCCESS (2026-06-22)

Full `radxa-zero3 bookworm cli` image built clean in **39m16s** →
`out/radxa-zero3_bookworm_cli/output.img` (4.3 GB; `out/` is gitignored).

### The proven build flow (the skeleton `build.sh` is wrong — it implies a host build)

rsdk builds run **inside its devcontainer**, not on the host (the host has no `jsonnet`/
`bdebstrap`). The real, working sequence on Beelink:

```bash
cd ~/Projects/eglrdsk
export PATH="$PWD/src/bin:$PWD/node_modules/.bin:$PATH"   # host rsdk + devcontainer cli
rsdk devcon up            # builds + STARTS the container; stays attached in this shell to
                          #   hold it alive (keep-alive sleep loop) — do NOT Ctrl-C it
# in a SECOND shell/tmux window:
rsdk devcon exec          # = devcontainer exec ... bash  -> shell inside the container
devenv shell              # activate the Nix toolchain (first run builds it, ~minutes)
rsdk setup && make devcontainer_setup   # ONE-TIME per container: installs bdebstrap/
                          #   mmdebstrap/qemu-user-static + arm64 cross deps.
                          #   `rsdk devcon up` does NOT do this; postCreateCommand didn't run.
rsdk build --dry-run radxa-zero3 bookworm cli   # cheap: renders jsonnet only
rsdk build radxa-zero3 bookworm cli             # full build (~40 min)
```

Gotchas burned in: `rsdk shell` ≠ entering the container (it's host-side `devenv shell`);
the devenv prompt is `❯` not `$`; the build uses `sudo bdebstrap` then a guestfs `build-image`.

### Boot fix CONFIRMED (closes the VERIFY-ON-FIRST-BUILD item)

The hook's `radxa.conf` dump proved the variable names were exactly as predicted:
`U_BOOT_PROMPT=1` / `U_BOOT_TIMEOUT=10` → rewritten to `"0"` / `"0"`. The fix works; the
`cat` logging in `cli.libjsonnet` can be dropped in a later cleanup.

### Wireless PROVEN at build time (Zero 3W, AIC8800D80)

All from `radxa-repo.github.io/bookworm`: `aic8800-firmware` + `aic8800-sdio-dkms`
(5.0+git20260123) installed and the **DKMS modules built** against the BSP kernel —
`aic8800_bsp_sdio.ko`, `aic8800_fdrv_sdio.ko`, **`aic8800_btlpm_sdio.ko`** (BT). Plus
`rsetup-config-aic8800-ttys1` (BT `hciattach@ttyS1` units) and `radxa-system-config-aic8800-sdio-dkms`.

### VALIDATED ON HARDWARE (2026-06-22)

Image flashed and booted on a real Radxa Zero 3W: **Bluetooth, Wi-Fi, and eMMC all work,
no issues.** Boots unattended (boot fix holds). The keystone is proven end-to-end — the
discontinued CLI image is rebuilt and working.

### Remaining (path to public release)

Compress `output.img` → `.img.xz`; pin `eglrdsk` to a commit; wire `build/build.sh` + the CI
`build:image` job to the proven devcontainer flow; write release notes; decide `eglrdsk`
visibility (private fork blocks community reproducibility). Optional cleanup: drop the `cat`
logging in the `cli.libjsonnet` boot hook now that the variable names are confirmed.

## Why Radxa dropped the CLI image — now a known quantity

- **Policy:** Radxa now officially supports only the Desktop image for most boards; other variants were "AS-IS" and are no longer provided ("build it yourself").
- **The bug:** same release, *Desktop boots, CLI doesn't.* CLI stalls during boot ("stuck," last line `Starting kernel...`). Same kernel both editions → a rootfs/boot-config difference, not a kernel build problem. Tracked in Zero 3 issues #2/#4/#5/#6 (two "completed", two "not planned") and sibling Rock 3C #5.
- **Most likely root cause (good news — trivially fixable):** the AqualinkD Zero 3 project diagnosed it — the image **forces an interactive U-Boot menu selection over UART2 serial**, so boot hangs waiting on the serial console. Desktop boots to HDMI and proceeds; CLI defaults console to serial and sits at the menu.
  - **Fix:** in `/usr/share/u-boot-menu/conf.d/radxa.conf` set prompt/timeout to `0` (defaults `1`/`10`), run `u-boot-update`, verify `/boot/extlinux/extlinux.conf`. Must be **baked into our cli edition** (and survive `apt upgrade`, which can reset it).
- **Verdict:** "didn't have resources to maintain CLI" holds; "couldn't solve easily" does not — AqualinkD fixed it in a config file and shipped a booting Zero 3. Low project risk. **Residual unknown:** two issues closed "not planned" and their comment threads weren't machine-readable, so a second cause isn't ruled out. If first flash hangs, the serial/menu config is the first thing to check.

## First tasks on Beelink (hands-on, to confirm before authoring)

1. `git clone --recurse-submodules https://github.com/RadxaOS-SDK/rsdk.git`; read how `kde` is defined for `radxa-zero3` and how `cli` is defined for a board that has it (Allwinner / Rock 5B). Map the real edition delta.
2. Confirm whether adding `"cli"` to `radxa-zero3`'s `supported_edition` + the right package categories is sufficient, or more wiring is needed.
3. `rsdk build --dry-run` the candidate combo before a full multi-hour build.
4. On first successful image: flash → `lsblk` (eMMC `mmcblk0` + `boot0`/`boot1`) + `hciconfig hci0` (UP RUNNING). If boot hangs, apply the u-boot-menu serial fix above.
5. Once proven: lock exact commands + output path into `build/build.sh` and the CI `build:image` job; switch the rsdk clone to our pinned fork.

## Sources

- rsdk-build reference: https://radxaos-sdk.github.io/rsdk/cmd/rsdk-build.html
- Build customization: https://radxaos-sdk.github.io/rsdk/tutorials/customize.html
- Radxa rsdk docs: https://docs.radxa.com/en/som/cm/cm3/low-level-dev/rsdk
- products.json: https://github.com/RadxaOS-SDK/rsdk/blob/main/src/share/rsdk/configs/products.json
- CLI-only forum thread (Rock 5B): https://forum.radxa.com/t/creating-custom-rsdk-image-cli-only/24973
- Real-world Zero 3W build: https://github.com/JohnDGodwin/zero3w-gs
- Boot-fix project (AqualinkD): https://github.com/aqualinkd/AqualinkD-Radxa-zero3
- Boot issues: radxa-build/radxa-zero3 #2/#4/#5/#6; radxa-build/rock-3c #5

# rsdk Build Notes — research findings (2026-06-22)

Pre-build research done from the Windows session before the first hands-on `rsdk`
run on EvilGenius. Everything below was gathered from docs/repos via web research —
**validated facts** are confirmed against authoritative sources; **to confirm on
EvilGenius** items still need eyes on the real SDK source. Sources listed at the end.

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

## Why Radxa dropped the CLI image — now a known quantity

- **Policy:** Radxa now officially supports only the Desktop image for most boards; other variants were "AS-IS" and are no longer provided ("build it yourself").
- **The bug:** same release, *Desktop boots, CLI doesn't.* CLI stalls during boot ("stuck," last line `Starting kernel...`). Same kernel both editions → a rootfs/boot-config difference, not a kernel build problem. Tracked in Zero 3 issues #2/#4/#5/#6 (two "completed", two "not planned") and sibling Rock 3C #5.
- **Most likely root cause (good news — trivially fixable):** the AqualinkD Zero 3 project diagnosed it — the image **forces an interactive U-Boot menu selection over UART2 serial**, so boot hangs waiting on the serial console. Desktop boots to HDMI and proceeds; CLI defaults console to serial and sits at the menu.
  - **Fix:** in `/usr/share/u-boot-menu/conf.d/radxa.conf` set prompt/timeout to `0` (defaults `1`/`10`), run `u-boot-update`, verify `/boot/extlinux/extlinux.conf`. Must be **baked into our cli edition** (and survive `apt upgrade`, which can reset it).
- **Verdict:** "didn't have resources to maintain CLI" holds; "couldn't solve easily" does not — AqualinkD fixed it in a config file and shipped a booting Zero 3. Low project risk. **Residual unknown:** two issues closed "not planned" and their comment threads weren't machine-readable, so a second cause isn't ruled out. If first flash hangs, the serial/menu config is the first thing to check.

## First tasks on EvilGenius (hands-on, to confirm before authoring)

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

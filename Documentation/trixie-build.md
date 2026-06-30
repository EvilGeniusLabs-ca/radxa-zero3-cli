# Trixie Build Plan (2026-06-30)

Plan and spec for adding a Debian **Trixie** CLI image alongside the existing Bookworm
build. This is a design document — **nothing here is implemented yet**, and the work is
deliberately gated behind the Bookworm `v0.1.0` hardware validation (see
[build-setup.md](build-setup.md) and the standing rule below).

The channel recon in this doc was done on 2026-06-30 against the live Radxa apt repos.
Package facts are confirmed at the **repo-index level** (names + versions present in
`pkgs.json`); none of the Trixie packages have been *built* yet, so treat the BSP
availability as "promising, with specific things still to prove," not "working."

## Decision: one repo, build both suites on CI

Trixie is built **in this repo**, not a new one. A CI matrix produces both images from the
same pipeline; both publish to GitHub in one release per tag.

Rationale — the shared surface dwarfs the suite delta:

- **Shared (the bulk):** all three customize-hooks (ssh-enable, SSH host-key first-boot
  regen, U-Boot boot fix), `build/build.sh`, the entire CI pipeline + GitHub publish flow,
  `README.md`, `LICENSE`, and the `git describe` version scheme.
- **Suite-specific (small, conditional):** the Radxa apt repo URL, the `task-radxa-zero3`
  substitution, and a couple of suite-pinned package names.

Two repos would duplicate every shared piece and invite **drift** — and the most dangerous
thing to drift is the security-relevant hooks (host-key regen, boot fix). A fix landing in
one repo and silently missing from the other is the failure mode to avoid. The repo is
named suite-neutrally, and the artifact naming already encodes the suite:

```
radxa-zero3-cli-bookworm-v0.1.0.img.xz
radxa-zero3-cli-trixie-v0.1.0.img.xz
```

so "make both available" falls out of one pipeline for free. The two-repo case only wins if
the suites diverge heavily — same hardware, same hooks, same fork; they will not.

## Channel recon: what Radxa actually publishes for Trixie

The Bookworm build sources the BSP from two Radxa apt repos (seen in the build's
`mmdebstrap` setup-hooks):

- `radxa-repo.github.io/bookworm` — generic (apt list `70-radxa`)
- `radxa-repo.github.io/rk3566-bookworm` — SoC-specific (apt list `80-radxa-rk3566`)

For Trixie:

| Channel | Status |
|---|---|
| `radxa-repo.github.io/trixie` (generic) | **exists** — Release dated 2026-02-25, arch `all arm64 armhf riscv64`, component `main` |
| `radxa-repo.github.io/rk3566-trixie` (SoC) | **404 — does not exist** (both `pkgs.json` and `dists/.../Release`) |

Radxa did **not** abandon Trixie wholesale. The generic `trixie` repo carries the core
rk3566 BSP. Confirmed present in `trixie/pkgs.json`, with the Bookworm SoC-channel versions
for comparison:

| Package | trixie (generic) | rk3566-bookworm |
|---|---|---|
| `linux-rk2410` (vendor kernel) | 6.1.84-8 | 6.1.84-8 (identical) |
| `u-boot-rk2410` | 2017.09-62 | 2017.09-62 (identical) |
| `aic8800` (Wi-Fi/BT driver) | **4.0**+git20250410 | **5.0**+git20260123 |
| `rsetup` | 0.4.26 | 0.4.27 |
| `radxa-firmware` | 0.2.29 | 0.2.31 |
| `task-radxa-zero3` | **absent** | present |

Kernel and U-Boot are byte-for-byte the same version. The deltas are the driver/userland
packages — and two of them are the gating risks.

## The two gaps (and they are the whole job)

1. **`task-radxa-zero3` is absent from Trixie.** This is the board metapackage — the curated
   "everything the Zero 3 needs" bundle, installed by an rsdk essential-hook via
   `--install-recommends`. Without it we lose the dependency curation. Mitigation: replicate
   what it pulls in by listing the board packages **explicitly** in our edition. We already do
   part of this (the rk3566 block pins `aic8800-firmware`, `aic8800-sdio-dkms`,
   `rsetup-config-aic8800-ttys1`, `bluez`). The remaining task is to enumerate the rest of
   `task-radxa-zero3`'s closure and pin it for the Trixie path.

2. **Older aic8800 (4.0 vs 5.0).** Trixie would get the older Wi-Fi/BT driver. Our hard
   requirement is specifically the **AIC8800D80**. Two unknowns: does 4.0 support D80, and
   does the DKMS source build against the 6.1.84 kernel under Trixie's newer gcc? This is the
   one risk that could genuinely block Trixie regardless of how much config we write.

## Required changes (by location)

None of these are done. Listed so the spec is actionable when the gate opens.

### eglrdsk fork — `src/share/rsdk/build/mod/packages/cli.libjsonnet`

- The rk3566 block already keys on `std.contains(product_soc_array(product), "rk3566")`,
  which is **suite-independent** — it works for Trixie automatically. The customize-hooks
  (ssh-enable, host-key regen, boot fix) are suite-agnostic and carry over untouched.
- The edition function already receives `suite` as a parameter, so add **suite-conditional**
  package handling: branch on `suite == "trixie"` to (a) pin the `task-radxa-zero3`
  substitute package set, and (b) handle any suite-pinned package-name differences.

### eglrdsk fork / rsdk repo generation

- rsdk templates the Radxa repo URLs by suite, so a Trixie build will auto-generate a
  reference to the **non-existent `rk3566-trixie`** channel — `apt update` will then fail on
  the missing repo. **Locate where rsdk emits the `*-radxa-rk3566` apt list / `pkgs.json`
  fetch** (the `80-radxa-rk3566` setup-hooks) and override it for Trixie so it sources the
  BSP from the generic `trixie` repo instead. Exact file not yet traced — this is the first
  investigation task.
- Audit suite-pinned package atoms. Known example from the Bookworm `--include` list:
  `adbd/bookworm-backports`. Trixie needs the `trixie-backports` equivalent or a plain pin.

### `build/build.sh`

- Already `SUITE`-parameterized (`SUITE=trixie bash build/build.sh`). No structural change;
  just document the Trixie invocation. The `git describe` version + the
  `radxa-zero3-cli-${EDITION}-${SUITE}-${VERSION}.img.xz` naming already separate the two
  suites' artifacts.

### `.gitlab-ci.yml`

- Convert `build:image` to a `parallel:matrix` over `SUITE: [bookworm, trixie]`.
- **`allow_failure: true` on the Trixie matrix entry** from day one, so a Trixie breakage can
  never block a Bookworm release.
- `release:github` consumes all matrix artifacts (`artifacts/*.img.xz`) and uploads both to
  the single release for the tag. The dual-publish (GitLab CI artifact + GitHub release push)
  is unchanged — it just carries two `.img.xz` files instead of one.

## Validation order for Trixie (risk-retiring sequence)

Cheapest, most-likely-to-fail checks first:

1. Trixie BSP repo resolves and the board packages install (the repo-URL override works).
2. `rsdk build --dry-run radxa-zero3 trixie cli` — our edition resolves for the new suite.
3. **aic8800 4.0 DKMS builds against the 6.1.84 kernel AND brings up D80 wireless** — the
   make-or-break risk.
4. The `task-radxa-zero3` substitute set produces a booting, fully-provisioned rootfs.
5. Boot-fix variable names unchanged on Trixie's `u-boot-menu` (probably identical).
6. Hardware test — same checklist as Bookworm (unattended boot, sshd + unique host key,
   timezone, `wlan0` + `hci0`, eMMC).

## Fallback / the one true external dependency

If aic8800 4.0 cannot deliver D80 wireless (step 3), Trixie is genuinely blocked until Radxa
publishes either an `rk3566-trixie` SoC channel or a newer aic8800 in the generic `trixie`
repo. That is the single dependency we do not control. Everything else on this list is our
own authoring work.

## Guardrails

- **Gate all Trixie work behind the Bookworm `v0.1.0` hardware pass.** Trixie reuses this
  exact edition + hooks; prove the foundation on one suite before doubling it, so a Trixie
  problem is debugged against a known-good baseline rather than two moving variables.
- **Keep Trixie `allow_failure` in CI** until it has its own validated hardware boot.

## Related

- [build-setup.md](build-setup.md) — the proven Bookworm build flow and remaining work.
- [rsdk-build-notes.md](rsdk-build-notes.md) — edition machinery, the `cli`-edition blocker,
  and how `kde`/`cli` resolve.

# radxa-zero3-cli

A minimal Debian CLI (headless) image for the Radxa Zero 3W.

Radxa stopped publishing a CLI image for the Zero 3 — the only official download now is the full KDE desktop build. This repo rebuilds the lean headless image that used to exist: Debian with Radxa's board-support baked in, so the hardware works out of the box without dragging in a desktop you don't want.

## Status

Work in progress. The build pipeline and first published image are still being set up. Flashing instructions and the verified hardware list land here with the first release.

## What it targets

- Radxa Zero 3W (RK3566). The `radxa-zero3` build also covers the 3E, which uses Ethernet instead of the onboard radio.
- Debian **Bookworm** CLI first; **Trixie** CLI to follow.
- Board-support from Radxa's BSP: onboard Wi-Fi + Bluetooth (AIC8800), eMMC, USB OTG.
- No desktop — run it headless, or add your own.

## Why

The Zero 3 is a capable little board, but the only image Radxa ships today is a heavy KDE desktop build — a lot of dead weight for headless and embedded use. This is the CLI image that should still exist, rebuilt and kept current.

## Flashing

Coming with the first release.

## Default login

Coming with the first release.

## Building it yourself

Built with Radxa's `rsdk`. Build steps go here once the pipeline is validated. See [build/build.sh](build/build.sh).

## Donations

This image is free, and it stays free. If it saved you some hassle, you can throw a few dollars at <https://evilgeniuslabs.ca/donate> — it keeps the builds current. No obligation; the image is yours either way.

## License

MIT — see [LICENSE](LICENSE). The image is assembled from Debian and Radxa packages, which carry their own licenses.

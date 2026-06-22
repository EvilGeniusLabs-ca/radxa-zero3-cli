# customize-hooks

rsdk customize-hooks for the base CLI image — scripts that run during the image
build to layer generic, public-safe configuration on top of the stock rsdk rootfs.

Keep this **generic only**. No GlyphDeck-specific provisioning or payloads — those
live in a separate private repo and are applied on top of this published base image.

The Radxa BSP already supplies the hardware enablement (Wi-Fi/Bluetooth via AIC8800,
eMMC, OTG), so the base image may need few or no hooks beyond sane CLI defaults.

TODO: populate once the manual rsdk build is proven and we know which hooks (if any)
the base image actually needs.

# Bluetooth Provisioning on the Radxa Zero 3 (AIC8800)

How the Radxa vendor stack brings Bluetooth up on the Zero 3W, captured from the
stock Radxa Bookworm image (kernel 6.1.x, bluez 5.66). The radio is part of the
board-support packages, so the CLI image inherits a working `hci0` as long as
these packages and units survive into the `cli` edition.

## Radio

- Chip: **AIC8800D80** (Radxa wireless module). Wi-Fi is SDIO; **Bluetooth is on UART**, not USB.
- Driver: out-of-tree **DKMS** modules `aic8800_bsp` + `aic8800_fdrv`. The AIC8800 BT
  driver is not mainlined — it comes from the vendor DKMS package, built against the
  running kernel. This is why a stock Armbian image has no BT: the module is never built there.
- Attachment: `hci0` -> `/sys/devices/platform/fe650000.serial/tty/ttyS1/hci0`. The BT UART is **`ttyS1`**.

## Bring-up

Two Radxa `rsetup` systemd units attach the radio at boot:

- `rsetup-aic8800-reset@ttyS1.service` — oneshot, ordered **before** hciattach. Runs
  `rsetup __aic8800_reset ttyS1` (a GPIO reset of the AIC8800 BT side; logic lives in
  the radxa-pkg/rsetup source, not a shell script).
- `rsetup-hciattach@ttyS1.service` — forking, `BindsTo`/`After` the `ttyS1` device. Runs:

  ```
  /usr/bin/hciattach -s 1500000 /dev/ttyS1 any 1500000 flow nosleep
  ```

Enabled on boot via `/usr/lib/rsetup/conf.d/on_boot/00-aic8800-reset-ttys1.conf`
(`enable_service rsetup-aic8800-reset@ttyS1`).

## Firmware

In `/lib/firmware/aic8800_fw/SDIO/aic8800D80/`:

- BT: `fmacfwbt_8800d80_u02.bin`, `fw_patch_8800d80_u02.bin`,
  `fw_patch_8800d80_u02_ext0.bin`, `fw_adid_8800d80_u02.bin`,
  `fw_patch_table_8800d80_u02.bin`
- Wi-Fi + config: `fmacfw_*`, `lmacfw_rf_*`, `aic_userconfig_8800d80.txt`,
  `aic_powerlimit_8800d80.txt`

## Packages the CLI edition must keep

For `hci0` to come up on the built CLI image, the edition must pull the same
vendor/BSP packages the desktop edition does:

- `aic8800-sdio-dkms` — the BT (and Wi-Fi) driver, built via DKMS
- `aic8800-firmware` — the firmware blobs above
- `bluez` — userspace (`bluetoothd`, `bluetoothctl`, `rfcomm`, `sdptool`, `btmgmt`)
- `rsetup` + `rsetup-config-aic8800-ttys1` — the reset/hciattach units and their boot enablement

rsdk installs vendor packages by default (there is a `--no-vendor-packages` opt-out),
so the BT stack should carry over. Verify the set survives the `kde` -> `cli` edition delta.

## Verification (on the built image)

```
ls -l /sys/class/bluetooth/        # expect hci0
hciconfig -a                       # hci0, Bus: UART, UP RUNNING
bluetoothctl show                  # controller present, Powered: yes
systemctl status rsetup-hciattach@ttyS1.service
```

## Related: USB gadget (radxa-otgutils)

The stock image ships `radxa-otgutils`, a narrow OTG tool (modes adbd/ecm/ncm only,
**disabled by default**). It provides no HID or ACM serial and does not bind a gadget
unless enabled, so it does not conflict with a libcomposite/configfs gadget configured
separately. The UDC `fcc00000.usb` comes up in peripheral mode out of the box.

## Source

Captured by inspecting the running stock Radxa Bookworm image over SSH on 2026-06-22.

# pixel8-linux

Minimal Linux environment for the Google Pixel 8 (shiba), using the
GrapheneOS prebuilt kernel. The goal is to boot into a shell accessible
via USB serial (CDC ACM gadget).

## Status

**Work in progress.** Currently boots an initramfs with busybox and sets up
a USB serial gadget (`/dev/ttyGS0`) for shell access from a host machine.

## Architecture

- **kernel.nix** — GrapheneOS prebuilt kernel for Pixel 8 (shusky, 6.1)
- **initramfs.nix** — Minimal initramfs: busybox + USB module loading + gadget serial shell
- **mkbootimg.nix** — AOSP `mkbootimg` tool for creating Android boot images
- **boot-img.nix** — Assembles `boot.img` and `init_boot.img` ready to flash

## Build

```bash
nix build .#boot-img
```

Outputs:
- `result/boot.img` — full boot image (kernel + initramfs)
- `result/init_boot.img` — init ramdisk only (keeps stock kernel from vendor_boot)

## Flash

```bash
# Boot temporarily (doesn't persist)
fastboot boot result/boot.img

# Or flash init_boot for persistent boot with stock kernel
fastboot flash init_boot result/init_boot.img
```

## Connect via serial

Once booted, connect USB and:

```bash
# Find the serial device
ls /dev/ttyACM*

# Connect
picocom /dev/ttyACM0 -b 115200
# or
screen /dev/ttyACM0 115200
```

## Roadmap

- [x] GrapheneOS prebuilt kernel
- [x] Minimal initramfs with busybox
- [x] USB gadget serial console
- [ ] Proper `/dev` population (mdev/ueventd)
- [ ] Display output (DRM/framebuffer)
- [ ] Touch input
- [ ] WiFi
- [ ] Full NixOS userspace

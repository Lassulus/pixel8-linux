# Build a flashable init_boot.img for Pixel 8 (shiba)
#
# Boot image layout (Android 13+ with header_version 4):
#   init_boot.img = mkbootimg header + ramdisk (no kernel)
#   The kernel lives in boot.img / vendor_boot.img (not modified here)
#
# Ramdisk is: stock GOS init_boot ramdisk + our overlay CPIO (concatenated)
# Then LZ4 compressed, wrapped with mkbootimg, and signed with AVB hash footer.
#
# Usage:
#   1. Extract stock ramdisk: unpack_bootimg --boot_img init_boot.img
#   2. nix build .#boot-img
#   3. fastboot flash init_boot result/init_boot.img
#
# The stock init_boot ramdisk must be provided externally as it contains
# GrapheneOS-specific files that can't be redistributed.
{
  lib,
  stdenvNoCC,
  callPackage,
  avbtool,
  lz4,
}:

let
  initramfs = callPackage ./initramfs.nix { };
  mkbootimg = callPackage ./mkbootimg.nix { };
in
stdenvNoCC.mkDerivation {
  pname = "pixel8-boot-img";
  version = "0.1.0";

  dontUnpack = true;

  nativeBuildInputs = [ mkbootimg lz4 ];

  # Stock ramdisk path — set via --arg or override
  # Default: empty, must concatenate manually
  # To build a complete image, concatenate:
  #   cat stock_raw.cpio ${initramfs}/overlay.cpio > combined.cpio

  buildPhase = ''
    runHook preBuild

    # For now, just package the overlay. Full image assembly requires
    # the stock GOS ramdisk which must be provided at flash time.
    #
    # Manual assembly:
    #   cat /path/to/stock_raw.cpio overlay.cpio > combined.cpio
    #   lz4 -l -9 combined.cpio combined.lz4
    #   mkbootimg --header_version 4 --ramdisk combined.lz4 \
    #     --os_version 16.0.0 --os_patch_level 2026-02 --output init_boot.img
    #   avbtool add_hash_footer --image init_boot.img \
    #     --partition_name init_boot --partition_size 8388608

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out
    cp ${initramfs}/overlay.cpio $out/
    cp ${initramfs}/overlay.cpio.lz4 $out/
    cp ${initramfs}/init $out/

    # Provide a flash script
    cat > $out/flash.sh << 'FLASH'
#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
STOCK_RAMDISK="''${1:?Usage: $0 <stock_raw.cpio>}"

echo "=== Building init_boot.img ==="
TMPDIR=$(mktemp -d)
trap "rm -rf $TMPDIR" EXIT

cat "$STOCK_RAMDISK" "$SCRIPT_DIR/overlay.cpio" > "$TMPDIR/combined.cpio"
lz4 -l -9 "$TMPDIR/combined.cpio" "$TMPDIR/ramdisk.lz4"
mkbootimg --header_version 4 --ramdisk "$TMPDIR/ramdisk.lz4" \
  --os_version 16.0.0 --os_patch_level 2026-02 --output "$TMPDIR/init_boot.img"
avbtool add_hash_footer --image "$TMPDIR/init_boot.img" \
  --partition_name init_boot --partition_size 8388608

echo "=== Flashing init_boot ==="
fastboot flash init_boot "$TMPDIR/init_boot.img"
echo "=== Done. Run: fastboot reboot ==="
FLASH
    chmod +x $out/flash.sh

    runHook postInstall
  '';

  meta = with lib; {
    description = "Minimal Linux init_boot.img for Google Pixel 8 with USB serial console";
    license = licenses.gpl2Only;
    platforms = platforms.all;
  };
}

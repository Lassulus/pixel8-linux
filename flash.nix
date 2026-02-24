# Flash script for Pixel 8 (shiba)
#
# Flashes all required partitions while the phone is in fastboot mode:
#   - Bootloader (GrapheneOS)
#   - vbmeta (with verification disabled)
#   - boot, dtbo, vendor_boot, vendor_kernel_boot (stock GrapheneOS)
#   - init_boot (our custom image with USB serial console)
#
# Usage: nix run .#flash
{
  writeShellScriptBin,
  android-tools,
  callPackage,
}:

let
  boot-img = callPackage ./boot-img.nix { };
  grapheneos = callPackage ./grapheneos.nix { };
in
writeShellScriptBin "pixel8-flash" ''
  set -euo pipefail

  FASTBOOT="${android-tools}/bin/fastboot"

  echo "=== Pixel 8 Linux Flash ==="
  echo ""

  # Check fastboot connection
  if ! $FASTBOOT devices 2>/dev/null | grep -q fastboot; then
    echo "ERROR: No device in fastboot mode."
    echo "Put the phone in fastboot mode:"
    echo "  - Power off, then hold Volume Down + Power"
    echo "  - Or: adb reboot bootloader"
    exit 1
  fi

  SERIAL=$($FASTBOOT devices | awk '{print $1}')
  echo "Device: $SERIAL"
  echo ""

  echo "This will flash the following partitions:"
  echo "  - bootloader (GrapheneOS ripcurrent-16.4)"
  echo "  - vbmeta (verification disabled)"
  echo "  - boot, dtbo, vendor_boot, vendor_kernel_boot"
  echo "  - init_boot (custom Linux with USB serial)"
  echo ""
  read -p "Continue? [y/N] " confirm
  if [[ "''${confirm,,}" != "y" ]]; then
    echo "Aborted."
    exit 0
  fi

  echo ""
  echo "--- Flashing bootloader ---"
  $FASTBOOT flash bootloader ${grapheneos}/bootloader.img
  $FASTBOOT reboot bootloader
  echo "Waiting for fastboot after bootloader flash..."
  sleep 10
  for i in $(seq 1 30); do
    $FASTBOOT devices 2>/dev/null | grep -q fastboot && break
    sleep 1
  done

  echo ""
  echo "--- Flashing vbmeta (verification disabled) ---"
  $FASTBOOT flash vbmeta --disable-verity --disable-verification ${grapheneos}/vbmeta.img

  echo ""
  echo "--- Flashing boot (kernel) ---"
  $FASTBOOT flash boot ${grapheneos}/boot.img

  echo ""
  echo "--- Flashing dtbo ---"
  $FASTBOOT flash dtbo ${grapheneos}/dtbo.img

  echo ""
  echo "--- Flashing vendor_boot ---"
  $FASTBOOT flash vendor_boot ${grapheneos}/vendor_boot.img

  echo ""
  echo "--- Flashing vendor_kernel_boot (kernel modules) ---"
  $FASTBOOT flash vendor_kernel_boot ${grapheneos}/vendor_kernel_boot.img

  echo ""
  echo "--- Flashing init_boot (custom Linux) ---"
  $FASTBOOT flash init_boot ${boot-img}/init_boot.img

  echo ""
  echo "=== All partitions flashed. Rebooting... ==="
  $FASTBOOT reboot
  echo ""
  echo "USB serial will be available in ~55 seconds."
  echo "Connect with: picocom /dev/ttyACM0"
''

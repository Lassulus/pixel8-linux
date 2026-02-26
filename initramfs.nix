# Build the init_boot ramdisk overlay for Pixel 8
#
# This produces a CPIO archive that gets concatenated AFTER the stock
# GrapheneOS init_boot ramdisk. CPIO concatenation means later entries
# override earlier ones, so our /init replaces the stock one.
#
# Kernel modules come from vendor_kernel_boot (separate partition),
# not bundled here. The stock init_boot ramdisk provides the base
# filesystem layout.
{
  pkgsCross,
  stdenvNoCC,
  cpio,
  lz4,
}:

let
  aarch64 = pkgsCross.aarch64-multiplatform;
  busybox = aarch64.pkgsStatic.busybox;
  dropbear = aarch64.pkgsStatic.dropbear;
  cc = aarch64.pkgsStatic.stdenv.cc;
in
stdenvNoCC.mkDerivation {
  name = "pixel8-initramfs";

  dontUnpack = true;

  nativeBuildInputs = [ cpio lz4 cc ];

  buildPhase = ''
    # Cross-compile our static init binary
    aarch64-unknown-linux-musl-gcc -static -Os -o init ${./init.c}

    # Cross-compile showlogo, reboot-to-bootloader, and watchdog wrapper
    aarch64-unknown-linux-musl-gcc -static -Os -lm -o showlogo ${./showlogo.c}
    aarch64-unknown-linux-musl-gcc -static -Os -o reboot-bootloader ${./reboot_bl.c}
    aarch64-unknown-linux-musl-gcc -static -Os -o watchdog-wrapper ${./watchdog-wrapper.c}

    # Create overlay directory structure
    mkdir -p overlay/bin

    # Our custom init replaces stock Android first_stage_init
    cp init overlay/init
    chmod 755 overlay/init

    # Static busybox provides /bin/sh and standard utilities
    cp ${busybox}/bin/busybox overlay/bin/busybox
    chmod 755 overlay/bin/busybox

    # Display logo binary
    cp showlogo overlay/bin/showlogo
    chmod 755 overlay/bin/showlogo

    # Watchdog wrapper — forks feeder child then exec's real init
    cp watchdog-wrapper overlay/watchdog-wrapper
    chmod 755 overlay/watchdog-wrapper

    # Reboot to bootloader/fastboot
    cp reboot-bootloader overlay/bin/reboot-bootloader
    chmod 755 overlay/bin/reboot-bootloader

    # Dropbear SSH server
    cp ${dropbear}/bin/dropbear overlay/bin/dropbear
    cp ${dropbear}/bin/dropbearkey overlay/bin/dropbearkey
    chmod 755 overlay/bin/dropbear overlay/bin/dropbearkey

    # Create symlinks for common commands
    for cmd in sh ls cat cp mv rm mkdir mount umount dmesg ps id \
               uname echo grep find lsmod mknod vi free df top kill \
               head tail wc tr sed awk sort uniq tee sleep date \
               ifconfig ip ping wget chmod chown ln dd stty; do
      ln -s busybox overlay/bin/$cmd
    done

    # System files needed for SSH login
    mkdir -p overlay/etc overlay/root/.ssh overlay/var/run
    echo 'root::0:0:root:/root:/bin/sh' > overlay/etc/passwd
    echo 'root:x:0:' > overlay/etc/group
    echo '/bin/sh' > overlay/etc/shells
    touch overlay/root/.ssh/authorized_keys
    chmod 700 overlay/root overlay/root/.ssh
    chmod 600 overlay/root/.ssh/authorized_keys

    # Touch screen modules (from vendor_dlkm, same signing key as kernel)
    mkdir -p overlay/lib/modules
    cp ${./firmware/modules/heatmap.ko} overlay/lib/modules/heatmap.ko
    cp ${./firmware/modules/goog_touch_interface.ko} overlay/lib/modules/goog_touch_interface.ko
    cp ${./firmware/modules/goodix_brl_touch.ko} overlay/lib/modules/goodix_brl_touch.ko

    # Touch screen firmware
    mkdir -p overlay/lib/firmware
    cp ${./firmware/touch/goodix_firmware_bigsurf.bin} overlay/lib/firmware/goodix_firmware_bigsurf.bin
    cp ${./firmware/touch/goodix_test_limits_bigsurf.csv} overlay/lib/firmware/goodix_test_limits_bigsurf.csv

    # WiFi firmware — only essential d0/ROW files (~2.1MB vs ~13MB for all)
    cp ${./firmware/wifi/fw_bcmdhd.bin_4398_d0} overlay/lib/firmware/fw_bcmdhd.bin_4398_d0
    cp ${./firmware/wifi/bcmdhd.cal_ROW} overlay/lib/firmware/bcmdhd.cal_ROW
    cp ${./firmware/wifi/bcmdhd_clm.blob_4398_d0} overlay/lib/firmware/bcmdhd_clm.blob_4398_d0
    cp ${./firmware/wifi/bcmdhd_txcap.blob_4398_d0} overlay/lib/firmware/bcmdhd_txcap.blob_4398_d0
    ln -sf fw_bcmdhd.bin_4398_d0 overlay/lib/firmware/fw_bcmdhd.bin
    ln -sf bcmdhd.cal_ROW overlay/lib/firmware/bcmdhd.cal
    ln -sf bcmdhd_clm.blob_4398_d0 overlay/lib/firmware/bcmdhd_clm.blob
    ln -sf bcmdhd_txcap.blob_4398_d0 overlay/lib/firmware/bcmdhd_txcap.blob

    # Create CPIO archive (overlay only, concatenated with stock ramdisk later)
    (cd overlay && find . | sort | cpio -o -H newc --quiet) > overlay.cpio
    lz4 -l -9 overlay.cpio overlay.cpio.lz4
  '';

  installPhase = ''
    mkdir -p $out
    cp overlay.cpio $out/
    cp overlay.cpio.lz4 $out/
    cp init $out/init
  '';
}

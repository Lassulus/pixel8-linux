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
  cc = aarch64.pkgsStatic.stdenv.cc;
in
stdenvNoCC.mkDerivation {
  name = "pixel8-initramfs";

  dontUnpack = true;

  nativeBuildInputs = [ cpio lz4 cc ];

  buildPhase = ''
    # Cross-compile our static init binary
    aarch64-unknown-linux-musl-gcc -static -Os -o init ${./init.c}

    # Cross-compile showlogo and reboot-to-bootloader helper
    aarch64-unknown-linux-musl-gcc -static -Os -lm -o showlogo ${./showlogo.c}
    aarch64-unknown-linux-musl-gcc -static -Os -o reboot-bootloader ${./reboot_bl.c}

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

    # Reboot to bootloader/fastboot
    cp reboot-bootloader overlay/bin/reboot-bootloader
    chmod 755 overlay/bin/reboot-bootloader

    # Create symlinks for common commands
    for cmd in sh ls cat cp mv rm mkdir mount umount dmesg ps id \
               uname echo grep find lsmod mknod vi free df top kill \
               head tail wc tr sed awk sort uniq tee sleep date \
               ifconfig ip ping wget chmod chown ln dd stty; do
      ln -s busybox overlay/bin/$cmd
    done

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

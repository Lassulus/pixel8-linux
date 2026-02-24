# Build a flashable init_boot.img for Pixel 8 (shiba)
#
# Produces a complete init_boot.img ready for fastboot:
#   stock GOS ramdisk + our overlay → LZ4 → mkbootimg v4 → AVB hash footer
{
  lib,
  stdenvNoCC,
  callPackage,
  lz4,
  android-tools,
}:

let
  grapheneos = callPackage ./grapheneos.nix { };
  initramfs = callPackage ./initramfs.nix { };
  mkbootimg = callPackage ./mkbootimg.nix { };
in
stdenvNoCC.mkDerivation {
  pname = "pixel8-boot-img";
  version = "0.1.0";

  dontUnpack = true;

  nativeBuildInputs = [ mkbootimg lz4 android-tools ];

  buildPhase = ''
    # Concatenate stock ramdisk + our overlay (later CPIO entries win)
    cat ${grapheneos}/stock_ramdisk.cpio ${initramfs}/overlay.cpio > combined.cpio

    # Compress with LZ4 (legacy frame format, matching Android convention)
    lz4 -l -9 combined.cpio ramdisk.lz4

    # Create init_boot.img (header_version 4, no kernel — kernel is in boot.img)
    mkbootimg \
      --header_version 4 \
      --ramdisk ramdisk.lz4 \
      --os_version 16.0.0 \
      --os_patch_level 2026-02 \
      --output init_boot.img

    # Add AVB hash footer (required by bootloader, partition size = 8 MiB)
    avbtool add_hash_footer \
      --image init_boot.img \
      --partition_name init_boot \
      --partition_size 8388608
  '';

  installPhase = ''
    mkdir -p $out
    cp init_boot.img $out/
  '';

  passthru = { inherit grapheneos initramfs; };

  meta = with lib; {
    description = "Custom init_boot.img for Pixel 8 with USB serial console";
    license = licenses.gpl2Only;
    platforms = platforms.all;
  };
}

# Fetch and extract GrapheneOS factory image for Pixel 8 (shiba)
{
  stdenvNoCC,
  fetchurl,
  callPackage,
  lz4,
  unzip,
}:

let
  mkbootimg = callPackage ./mkbootimg.nix { };
in
stdenvNoCC.mkDerivation {
  pname = "grapheneos-shiba";
  version = "2026021200";

  src = fetchurl {
    url = "https://releases.grapheneos.org/shiba-install-2026021200.zip";
    hash = "sha256-nnvszBfkSMLFIysX/ku+bqD3o62vsL8rHR7BLKHPc5M=";
  };

  nativeBuildInputs = [ unzip lz4 mkbootimg ];

  sourceRoot = "shiba-install-2026021200";

  unpackPhase = ''
    unzip $src
  '';

  buildPhase = ''
    # Extract stock init_boot ramdisk for overlay concatenation
    mkdir -p unpack
    unpack_bootimg --boot_img init_boot.img --out unpack
    lz4 -d unpack/ramdisk stock_ramdisk.cpio
  '';

  installPhase = ''
    mkdir -p $out

    cp bootloader-shiba-*.img $out/bootloader.img
    cp boot.img $out/
    cp dtbo.img $out/
    cp vendor_boot.img $out/
    cp vendor_kernel_boot.img $out/
    cp vbmeta.img $out/
    cp init_boot.img $out/stock_init_boot.img
    cp stock_ramdisk.cpio $out/
  '';
}

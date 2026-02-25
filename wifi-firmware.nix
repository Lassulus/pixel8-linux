# Package WiFi modules and firmware extracted from GrapheneOS vendor partition
{ stdenvNoCC }:

stdenvNoCC.mkDerivation {
  pname = "pixel8-wifi-firmware";
  version = "2026021200";

  src = ./firmware;

  dontBuild = true;

  installPhase = ''
    mkdir -p $out/lib/modules $out/lib/firmware
    cp $src/modules/*.ko $out/lib/modules/
    cp $src/wifi/* $out/lib/firmware/
  '';
}

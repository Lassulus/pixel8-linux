{
  description = "Linux on Pixel 8 — minimal shell using GrapheneOS/LineageOS kernel";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { nixpkgs, ... }:
    let
      forAllSystems = nixpkgs.lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
      ];
    in
    {
      packages = forAllSystems (system: let
        pkgs = nixpkgs.legacyPackages.${system};
      in {
        kernel = pkgs.callPackage ./kernel.nix { };
        mkbootimg = pkgs.callPackage ./mkbootimg.nix { };
        initramfs = pkgs.callPackage ./initramfs.nix { };
        boot-img = pkgs.callPackage ./boot-img.nix { };
        default = pkgs.callPackage ./boot-img.nix { };
      });
    };
}

{
  description = "NixOS on Pixel 8 — boot via USB-C serial/network";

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
        grapheneos = pkgs.callPackage ./grapheneos.nix { };
        mkbootimg = pkgs.callPackage ./mkbootimg.nix { };
        initramfs = pkgs.callPackage ./initramfs.nix { };
        boot-img = pkgs.callPackage ./boot-img.nix { };
        flash = pkgs.callPackage ./flash.nix { };
        rootfs = pkgs.callPackage ./rootfs.nix {
          nixos = nixpkgs.lib.nixosSystem {
            modules = [ ./nixos.nix ];
          };
        };
        default = pkgs.callPackage ./boot-img.nix { };
      });

      nixosConfigurations.pixel8 = nixpkgs.lib.nixosSystem {
        modules = [ ./nixos.nix ];
      };

      apps = forAllSystems (system: {
        flash = {
          type = "app";
          program = "${nixpkgs.legacyPackages.${system}.callPackage ./flash.nix { }}/bin/pixel8-flash";
        };
        default = {
          type = "app";
          program = "${nixpkgs.legacyPackages.${system}.callPackage ./flash.nix { }}/bin/pixel8-flash";
        };
      });
    };
}

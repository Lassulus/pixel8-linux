# Minimal NixOS configuration for Pixel 8
{ pkgs, lib, modulesPath, ... }:

{
  imports = [
    (modulesPath + "/profiles/minimal.nix")
  ];

  nixpkgs.hostPlatform = "aarch64-linux";

  boot.loader.grub.enable = false;
  boot.isContainer = true;
  boot.kernel.enable = false;

  fileSystems."/" = {
    device = "/dev/sda34";
    fsType = "ext2";
  };

  fileSystems."/config" = {
    device = "configfs";
    fsType = "configfs";
    options = [ "nofail" ];
  };

  networking.hostName = "pixel8";
  networking.useDHCP = false;

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "yes";
      PermitEmptyPasswords = "yes";
      UsePAM = false;
    };
  };

  users.users.root.hashedPassword = "";
  users.users.root.openssh.authorizedKeys.keys = [
    "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBHq3+wnFxatI5KH8IJ4Y6/JiRdHPb7SnLUuI5YfOdzLJDIjqZ5abyd7eDDrurVtHsTex7ya1E12yy8L7VPVmtV4= lass@xerxes"
  ];
  users.mutableUsers = false;
  security.pam.services.sshd.allowNullPassword = true;

  environment.systemPackages = with pkgs; [
    vim
    htop
    tmux
  ];

  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  boot.kernelModules = [];
  boot.initrd.kernelModules = [];

  systemd.services."serial-getty@ttyGS0" = {
    enable = true;
    wantedBy = [ "getty.target" ];
  };

  # Prevent systemd from rebooting on failure during bring-up
  systemd.enableEmergencyMode = true;

  # Don't let systemd reboot on crash
  boot.kernelParams = [
    "systemd.crash_reboot=false"
  ];

  # Prevent systemd from rebooting on service failures
  systemd.settings.Manager = {
    DefaultTimeoutStartSec = "infinity";
    DefaultTimeoutStopSec = "30s";
    RuntimeWatchdogSec = "30";
  };

  # Disable services that might fail and cause reboot
  systemd.services."systemd-remount-fs".enable = false;

  # Don't start services that need hardware we might not have
  networking.firewall.enable = false;

  # USB gadget setup as a systemd service (our init sets it up,
  # but systemd might tear it down and we need it back)
  systemd.services.usb-gadget = {
    description = "USB Gadget (ACM serial + NCM network)";
    wantedBy = [ "multi-user.target" ];
    before = [ "network.target" "sshd.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "usb-gadget-setup" ''
        # Bring up the NCM network interface if it exists
        if [ -d /sys/class/net/usb0 ]; then
          ${pkgs.iproute2}/bin/ip addr add 172.16.42.1/24 dev usb0 2>/dev/null || true
          ${pkgs.iproute2}/bin/ip link set usb0 up
        fi
      '';
    };
  };

  # Persistent journal for debugging
  services.journald.storage = "persistent";

  system.stateVersion = "25.05";
}

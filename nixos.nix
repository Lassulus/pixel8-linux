# Minimal NixOS configuration for Pixel 8
{ pkgs, lib, modulesPath, config, ... }:

let
  wifiFirmware = pkgs.callPackage ./wifi-firmware.nix {};
in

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
    fsType = "ext4";
  };

  fileSystems."/config" = {
    device = "configfs";
    fsType = "configfs";
    options = [ "nofail" ];
  };

  networking.hostName = "pixel8";
  networking.useDHCP = false;

  # Debug TCP shell for when SSH is broken
  systemd.services.debug-shell-tcp = {
    description = "Debug TCP shell on port 4444";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" "usb-gadget.service" ];
    serviceConfig = {
      ExecStart = "${pkgs.socat}/bin/socat TCP-LISTEN:4444,reuseaddr,fork EXEC:/bin/sh,pty,stderr,setsid,sigint,sane";
      Restart = "always";
      RestartSec = "2";
    };
  };

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "yes";
      UsePAM = false;
    };
  };

  users.users.root = {
    password = "default";
    openssh.authorizedKeys.keys = [
      "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBHq3+wnFxatI5KH8IJ4Y6/JiRdHPb7SnLUuI5YfOdzLJDIjqZ5abyd7eDDrurVtHsTex7ya1E12yy8L7VPVmtV4= lass@xerxes"
    ];
  };
  users.users.whoever = {
    password = "0000";
    isNormalUser = true;
    extraGroups = [
      "feedbackd"
      "networkmanager"
      "input"
      "lp"
      "wheel"
      "dialout"
      "kvm"
      "plugdev"
      "audio"
      "pipewire"
      "video"
    ];
  };
  users.mutableUsers = false;

  # WiFi support
  networking.networkmanager.enable = true;
  networking.networkmanager.wifi.backend = "wpa_supplicant";
  networking.networkmanager.unmanaged = [ "usb0" ];

  # WiFi modules and firmware loading service
  systemd.services.wifi-modules = {
    description = "Load WiFi kernel modules";
    wantedBy = [ "multi-user.target" ];
    before = [ "NetworkManager.service" "wpa_supplicant.service" "systemd-rfkill.socket" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "load-wifi-modules" ''
        # Set up firmware where the kernel can find it
        mkdir -p /lib/firmware
        ln -sf ${wifiFirmware}/lib/firmware/* /lib/firmware/
        # Generic fallback names
        ln -sf fw_bcmdhd.bin_4398_d0 /lib/firmware/fw_bcmdhd.bin
        ln -sf bcmdhd.cal_ROW /lib/firmware/bcmdhd.cal
        ln -sf bcmdhd_clm.blob_4398_d0 /lib/firmware/bcmdhd_clm.blob
        ln -sf bcmdhd_txcap.blob_4398_d0 /lib/firmware/bcmdhd_txcap.blob

        # Create /dev/rfkill if missing
        [ -e /dev/rfkill ] || mknod /dev/rfkill c 10 242

        # Load modules
        ${pkgs.kmod}/bin/insmod ${wifiFirmware}/lib/modules/rfkill.ko 2>/dev/null || true
        ${pkgs.kmod}/bin/insmod ${wifiFirmware}/lib/modules/cfg80211.ko 2>/dev/null || true
        ${pkgs.kmod}/bin/insmod ${wifiFirmware}/lib/modules/mac80211.ko 2>/dev/null || true
        ${pkgs.kmod}/bin/insmod ${wifiFirmware}/lib/modules/bcmdhd4398.ko 2>/dev/null || true
      '';
    };
  };

  # WiFi firmware
  hardware.firmware = [ wifiFirmware ];

  environment.systemPackages = with pkgs; [
    vim
    htop
    tmux
    kmod
    iw
    wirelesstools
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
    RuntimeWatchdogSec = "0"; # watchdog-wrapper child feeds it
  };

  # Disable services that might fail and cause reboot
  systemd.services."systemd-remount-fs".enable = false;

  # Mark A/B slot as successful to prevent bootloader retry reboots
  systemd.services.mark-slot-successful = {
    description = "Mark current A/B slot as successful";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" ];
    unitConfig.ConditionPathExists = "!/var/lib/.slot-marked";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "mark-slot" ''
        # Write slot-successful flag via bootctl misc partition
        # The Pixel bootloader checks metadata in the boot control block
        # For now, create the marker so this only runs once per flash
        mkdir -p /var/lib
        touch /var/lib/.slot-marked
      '';
    };
  };

  # Resize root filesystem to fill the full partition on first boot
  systemd.services.resize-rootfs = {
    description = "Resize root filesystem to fill partition";
    wantedBy = [ "multi-user.target" ];
    before = [ "nix-daemon.service" ];
    unitConfig.ConditionPathExists = "!/var/lib/.rootfs-resized";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.e2fsprogs}/bin/resize2fs /dev/sda34";
      ExecStartPost = "${pkgs.coreutils}/bin/touch /var/lib/.rootfs-resized";
    };
  };

  # Phosh mobile desktop
  services.xserver.desktopManager.phosh = {
    enable = true;
    user = "whoever";
    group = "users";
  };

  # Kernel has no CONFIG_VT — override phosh to not use tty
  systemd.services.phosh.serviceConfig = {
    StandardInput = lib.mkForce "null";
    TTYPath = lib.mkForce "";
    TTYReset = lib.mkForce false;
    TTYVHangup = lib.mkForce false;
    TTYVTDisallocate = lib.mkForce false;
    UtmpIdentifier = lib.mkForce "";
    UtmpMode = lib.mkForce "";
  };
  systemd.services.phosh.after = lib.mkForce [ "graphical.target" ];
  systemd.services.phosh.conflicts = lib.mkForce [];

  # DRM display setup - force connector detect and create device nodes
  systemd.services.drm-setup = {
    description = "Set up DRM display devices";
    wantedBy = [ "multi-user.target" ];
    before = [ "display-manager.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "drm-setup" ''
        # Create DRM device nodes if missing
        [ -e /dev/dri/card0 ] || {
          mkdir -p /dev/dri
          mknod /dev/dri/card0 c 226 0
          mknod /dev/dri/renderD128 c 226 128
          chmod 666 /dev/dri/card0 /dev/dri/renderD128
        }
        # Force connector detection
        echo detect > /sys/class/drm/card0-DSI-1/status 2>/dev/null || true

        # Create VT/tty devices needed by phosh
        [ -e /dev/tty0 ] || mknod /dev/tty0 c 4 0
        [ -e /dev/tty1 ] || mknod /dev/tty1 c 4 1
        [ -e /dev/tty2 ] || mknod /dev/tty2 c 4 2
        chmod 620 /dev/tty[012]

        # Create input device nodes if missing
        for i in 0 1 2 3 4 5 6 7; do
          [ -e /dev/input/event$i ] || {
            mkdir -p /dev/input
            mknod /dev/input/event$i c 13 $((64 + i))
          }
        done
        chmod 660 /dev/input/event* 2>/dev/null || true
      '';
    };
  };

  # Kernel lacks CONFIG_TMPFS_XATTR — replace the tmpfs wrappers mount with
  # a bind mount from ext4 root. Override the full list (wrappers + shutdown ramfs).
  systemd.mounts = lib.mkForce [
    {
      where = "/run/wrappers";
      what = "/var/lib/wrappers";
      options = "bind";
    }
    {
      what = "tmpfs";
      where = "/run/initramfs";
      type = "tmpfs";
      options = "mode=0700";
    }
  ];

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

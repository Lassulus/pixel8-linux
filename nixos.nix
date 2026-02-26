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
  # NOT boot.isContainer — that exports container=systemd-nspawn which
  # makes systemd skip the hardware watchdog!
  boot.kernel.enable = false;
  boot.initrd.enable = false;

  # Our init.c mounts /dev (tmpfs), /proc, /sys, /run, /dev/pts, /dev/shm.
  # Override specialFileSystems to avoid the activation script remounting
  # them (especially devtmpfs which isn't available on this kernel).
  boot.specialFileSystems."/dev".fsType = lib.mkForce "tmpfs";
  boot.specialFileSystems."/dev".options = lib.mkForce [
    "nosuid" "strictatime" "mode=755" "size=4m"
  ];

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
    password = "1234";
    extraGroups = [ "inet" "inet_raw" ];
    openssh.authorizedKeys.keys = [
      "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBHq3+wnFxatI5KH8IJ4Y6/JiRdHPb7SnLUuI5YfOdzLJDIjqZ5abyd7eDDrurVtHsTex7ya1E12yy8L7VPVmtV4= lass@xerxes"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAtCjsgp0N2z/kDbpaXMOnqE0JF3wWiUSFwyVqbrHCTW pixel8-local"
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
      "inet"
      "inet_raw"
    ];
  };
  users.mutableUsers = false;

  # WiFi support
  networking.networkmanager.enable = true;
  networking.networkmanager.wifi.backend = "wpa_supplicant";
  networking.networkmanager.unmanaged = [ "usb0" "wlan0" "wlan1" "aware_nmi0" ];

  # WiFi modules and firmware loading service
  systemd.services.wifi-modules = {
    description = "Load WiFi kernel modules";
    wantedBy = [ "multi-user.target" ];
    before = [ "NetworkManager.service" "wpa_supplicant.service" "systemd-rfkill.socket" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = 30;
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

  # WiFi connection (wpa_supplicant + dhcpcd, NM unmanaged)
  systemd.services.wifi-connect = {
    description = "Connect WiFi via wpa_supplicant";
    wantedBy = [ "multi-user.target" ];
    after = [ "wifi-modules.service" ];
    requires = [ "wifi-modules.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "wifi-connect" ''
        sleep 2
        cat > /tmp/wpa.conf << 'WPA'
        ctrl_interface=/run/wpa_supplicant
        network={
            ssid="Genki_5GHz"
            psk="gamansaman42"
            key_mgmt=WPA-PSK
        }
        WPA
        ${pkgs.wpa_supplicant}/bin/wpa_supplicant -B -i wlan0 -c /tmp/wpa.conf
        sleep 5
        # Get IP
        ip addr add 192.168.1.151/24 dev wlan0 2>/dev/null || true
        ip route add default via 192.168.1.1 dev wlan0 2>/dev/null || true
      '';
    };
  };

  # WiFi firmware
  hardware.firmware = [
    wifiFirmware
    (pkgs.stdenvNoCC.mkDerivation {
      name = "goodix-firmware";
      dontUnpack = true;
      compressFirmware = false;
      installPhase = ''
        mkdir -p $out/lib/firmware
        cp ${./firmware/touch/goodix_firmware_bigsurf.bin} $out/lib/firmware/
        cp ${./firmware/touch/goodix_test_limits_bigsurf.csv} $out/lib/firmware/
      '';
    })
  ];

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
    RuntimeWatchdogSec = "30";
    WatchdogDevice = "/dev/watchdog";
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

  # Android kernel CONFIG_ANDROID_PARANOID_NETWORK requires specific groups
  # for network access: 3003=AID_INET, 3004=AID_NET_RAW
  users.groups.inet = { gid = 3003; };
  users.groups.inet_raw = { gid = 3004; };

  # Make ping setgid inet_raw so it can create raw sockets
  security.wrappers.ping = {
    owner = "root";
    group = "inet_raw";
    setuid = true;
    setgid = true;
    source = "${pkgs.iputils}/bin/ping";
  };

  # Kernel lacks CONFIG_TMPFS_XATTR — setcap/getxattr fails on tmpfs.
  # Override wrappers mount to bind-mount from ext4 which supports xattr.
  systemd.units."run-wrappers.mount".text = lib.mkForce ''
    [Unit]
    Description=Wrappers Directory (bind mount from ext4 for xattr support)
    DefaultDependencies=no
    Before=local-fs.target
    ConditionPathIsDirectory=/var/lib/wrappers

    [Mount]
    What=/var/lib/wrappers
    Where=/run/wrappers
    Options=bind
  '';

  # Phosh mobile desktop (not auto-started — start with: systemctl start phosh)
  services.xserver.desktopManager.phosh = {
    enable = true;
    user = "whoever";
    group = "users";
  };

  # Patch wlroots to use ABGR8888 instead of ARGB8888 — the Pixel 8's
  # exynos DRM/DSI panel has swapped R/B channels
  nixpkgs.overlays = [
    (final: prev: {
      wlroots_0_19 = prev.wlroots_0_19.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          substituteInPlace backend/drm/renderer.c \
            --replace-fail 'uint32_t format = DRM_FORMAT_ARGB8888;' \
                           'uint32_t format = DRM_FORMAT_ABGR8888;'
          substituteInPlace types/output/output.c \
            --replace-fail '.render_format = DRM_FORMAT_XRGB8888,' \
                           '.render_format = DRM_FORMAT_XBGR8888,'
        '';
      });
    })
  ];
  # No CONFIG_VT — /dev/tty1 doesn't exist
  systemd.services.phosh.serviceConfig = {
    StandardInput = lib.mkForce "null";
    TTYPath = lib.mkForce "";
    TTYReset = lib.mkForce false;
    TTYVHangup = lib.mkForce false;
    TTYVTDisallocate = lib.mkForce false;
  };
  # udev: tag input event devices with "seat" so libinput can find them
  services.udev.extraRules = ''
    SUBSYSTEM=="input", KERNEL=="event*", TAG+="seat"
    TAG=="seat", ENV{ID_SEAT}=="", ENV{ID_SEAT}="seat0"
  '';

  # No Mali GPU driver — use pixman software rendering
  # SEATD_VTBOUND=0 makes libseat builtin backend work without CONFIG_VT
  # Must run as root for builtin seatd to open /dev/input/* and /dev/dri/*
  systemd.services.phosh.environment = {
    WLR_BACKENDS = "drm,libinput";
    WLR_RENDERER = "pixman";
    LIBSEAT_BACKEND = "builtin";
    SEATD_VTBOUND = "0";
  };
  systemd.services.phosh.serviceConfig.User = lib.mkForce "root";

  # Disable screen blanking (no input means no way to wake up)
  services.xserver.desktopManager.phosh.phocConfig = {
    xwayland = "false";
    outputs."DSI-1" = {
      scale = 2;
    };
  };
  # Prevent GNOME idle/blanking
  programs.dconf.enable = true;
  programs.dconf.profiles.user.databases = [{
    settings."org/gnome/desktop/session".idle-delay = lib.gvariant.mkUint32 0;
    settings."org/gnome/desktop/screensaver".lock-enabled = false;
    settings."org/gnome/settings-daemon/plugins/power".sleep-inactive-ac-type = "nothing";
    settings."org/gnome/settings-daemon/plugins/power".sleep-inactive-battery-type = "nothing";
  }];
  systemd.services.phosh.unitConfig = {
    StartLimitBurst = 3;
    StartLimitIntervalSec = 60;
  };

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

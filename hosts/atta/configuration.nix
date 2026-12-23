{ config, pkgs, lib, inputs, ... }:

{
  # Host-specific system overrides for atta go here.
  # networking.hostName is set automatically from this directory's name.
  # Anything in ../../common/configuration.nix marked with lib.mkDefault can
  # be overridden with a plain assignment.

  # Framework Laptop 13, Intel Core Ultra Series 1 mainboard (replaced the
  # 12th-gen Intel board): ambient light sensor, framework-tool, audio
  # tuning, Ethernet expansion card power fix, laptop/SSD defaults.
  imports = [ inputs.nixos-hardware.nixosModules.framework-intel-core-ultra-series1 ];

  # Install GRUB to the removable fallback path (\EFI\BOOT\BOOTX64.EFI)
  # instead of registering a boot entry in the mainboard's NVRAM. NVRAM
  # lives on the board, not the disk, so after the mainboard swap the old
  # "NixOS-boot" entry was gone and the disk wasn't bootable until it was
  # fixed by hand. This way every rebuild keeps the fallback copy current,
  # and a future board swap or BIOS reset still boots.
  boot.loader.efi.canTouchEfiVariables = false;
  boot.loader.grub.efiInstallAsRemovable = true;

  # No physical swap is configured on this host (see hardware-configuration.nix),
  # which leaves systemd-oomd's memory-pressure handling degraded and lets the
  # system stall hard under memory pressure before the kernel OOM killer finally
  # steps in. zram gives it fast compressed swap to work with.
  zramSwap.enable = true;

  # Crash forensics, added after an unexplained hard power-off on 2026-11-30
  # whose journal just stopped (no panic, no pstore record, no shutdown).
  # The kernel already writes panic/oops logs to EFI pstore and
  # systemd-pstore archives them to /var/lib/systemd/pstore on the next
  # boot, but by default a CPU lockup never panics (so nothing is recorded)
  # and a panic hangs forever. These make lockups panic, so the cause lands
  # in pstore, then auto-reboot. Chosen over boot.crashDump, which reserves
  # 128M and boots into a rescue shell after every crash.
  # After a crash, check: ls /var/lib/systemd/pstore; journalctl -b -1 -k
  boot.kernel.sysctl = {
    "kernel.panic" = 10; # reboot 10s after a panic instead of hanging
    "kernel.softlockup_panic" = 1;
    "kernel.hardlockup_panic" = 1;
  };
  # Flush journal to disk every 15s (default 5m for non-critical messages),
  # so less of the lead-up to a hard power-off is lost.
  services.journald.settings.Journal.SyncIntervalSec = "15s";

  # GlobalProtect VPN client (gpclient/gpgui), needed to connect to work VPN.
  services.ayatana-indicators.enable = true;
  environment.systemPackages = [
    pkgs.qemu
    pkgs.virt-viewer
    # nixpkgs pins osinfo-db to a snapshot date, so new distro releases (e.g.
    # Ubuntu 26.04) are missing from virt-manager's OS dropdown until it's
    # refreshed: `osinfo-db-import --user --latest`.
    pkgs.osinfo-db-tools
    inputs.globalprotect-openconnect.packages.${pkgs.stdenv.hostPlatform.system}.default
  ];

  # KVM/QEMU virtualisation via libvirtd, managed through virt-manager (GUI)
  # or virsh/virt-install (CLI).
  virtualisation.libvirtd.enable = true;
  programs.virt-manager.enable = true;

  # "dialout" grants access to serial/USB TTY devices (/dev/ttyUSB*,
  # /dev/ttyACM*) - needed for ROS2 robotics hardware (microcontrollers,
  # LIDAR, etc). On Ubuntu this is normally `sudo usermod -aG dialout $USER`;
  # on NixOS it has to go through extraGroups + a rebuild instead.
  # "input" lets the FIRST Driver Station (`wpilib tool driverstation`) read the
  # keyboard through /dev/input; it won't start otherwise. It also lets every
  # other program this user runs read all keyboard and mouse input.
  users.users.elliotscher.extraGroups = [ "libvirtd" "dialout" "input" ];

  # Intel RealSense D405 (RBE 4540 final project camera) udev rules - grants
  # non-root USB access (MODE 0666 + TAG+="uaccess", picked up per-session by
  # systemd-logind, so no extraGroups entry is needed here, unlike dialout
  # above). Without this the camera only opens as root.
  # Nordic nRF udev rules (Micnote's Thingy:53 / nRF5340-DK and J-Link
  # probes) - same uaccess mechanism, so nrfutil/west flash work as a normal
  # user.
  # hidraw access for the FIRST Driver Station's controllers. A package rather
  # than services.udev.extraRules: those land in 99-local.rules, after
  # 73-seat-late.rules has already handled the uaccess tags.
  services.udev.packages = [
    pkgs.librealsense
    pkgs.nrf-udev
    (pkgs.writeTextDir "lib/udev/rules.d/72-first-driverstation-hidraw.rules" ''
      KERNEL=="hidraw*", SUBSYSTEM=="hidraw", MODE="0660", TAG+="uaccess"
    '')
  ];

  # GompeiVision builds inside its own Dockerfile.X86/ARM images (it needs
  # allwpilib C++ and openpnp-capture, neither of which is in nixpkgs).
  # Rootless, so using it never needs the root-equivalent `docker` group;
  # setSocketVariable points DOCKER_HOST at the per-user daemon.
  virtualisation.docker.rootless = {
    enable = true;
    setSocketVariable = true;
  };

  # Wired Ethernet that also reaches an FRC team 190 roboRIO plugged straight
  # in (static 10.1.90.2, no radio, so nothing hands out an address). The
  # profile matches any Ethernet adapter (no interface-name: USB adapters get
  # a different name per port). It still does DHCP, so a normal wired network
  # works as before; 10.1.90.5/24 is an extra address on top, with no gateway,
  # so it never takes internet traffic. The DHCP timeout is effectively
  # infinite and may-fail is set, so a roboRIO link with no DHCP server stays
  # up instead of NetworkManager giving up and dropping the static address.
  # Then `./gradlew deploy` (team 190) just works whenever the cable's in.
  networking.networkmanager.ensureProfiles.profiles.wired-frc-190 = {
    connection = {
      id = "Wired (FRC 190)";
      type = "ethernet";
      autoconnect = "true";
      # Win over any other wired profile, e.g. one made by hand with nmcli.
      autoconnect-priority = "10";
    };
    ipv4 = {
      method = "auto";
      address1 = "10.1.90.5/24";
      dhcp-timeout = "2147483647";
      may-fail = "true";
    };
    ipv6 = {
      method = "auto";
      may-fail = "true";
    };
  };
}

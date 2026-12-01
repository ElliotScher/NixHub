{ config, lib, pkgs, inputs, ... }:

# FRC robot tools from FRC-NI-Nix, behind one switch so `rebuild` can ask
# whether to include them (they're large: the Windows and NI Game Tools ISOs
# plus an 80 GB VM disk). See scripts/rebuild.sh and the
# <host>-with-frc / <host>-without-frc outputs in flake.nix; a host sets the
# default used by a plain `nixos-rebuild` with `nixhub.frc.enable`.
#
# Not included: the WPILib tools from frc-nix (users/elliotscher/account.nix
# and home.nix), which are always installed.
let
  cfg = config.nixhub.frc;
in
{
  imports = [
    inputs.frc-ni-nix.nixosModules.frc-ni
    inputs.frc-ni-nix.nixosModules.frc-windows-vm
  ];

  options.nixhub.frc.enable = lib.mkEnableOption ''
    the FRC robot tools: the self-installing "frc-windows" VM (official NI
    Driver Station, Phoenix Tuner X) and the roboRIO 2 SD card flasher
  '';

  config = lib.mkIf cfg.enable {
    # The official NI Driver Station and Phoenix Tuner X run in the frc-windows
    # VM below, so FRC-NI-Nix's Wine Driver Station / Dashboard / Log Viewer
    # (and the hidraw rules only Wine used for controllers) are left out; the
    # VM gets controllers through USB redirection. Kept from this module:
    #   - frc-flash-roborio2: writes the roboRIO 2 SD image (native, no Wine)
    #   - the DS's inbound ports (UDP 1150/1160, TCP 1750), which the VM's
    #     Driver Station forwarding receives on the host
    #   - nss-mdns for roborio-190-frc.local (deploys, AdvantageScope)
    #   - a "roboRIO USB" NM profile (DHCP + static 172.22.11.5 fallback)
    programs.frc-ni = {
      enable = true;
      tools = [ "flashRoborio2" ];
      joystickAccess = false;
    };

    # What `rebuild` compares to decide whether the FRC tools are up to date:
    # the store paths of the slow-to-build parts (tool packages, VM
    # discs). `source` is the FRC-NI-Nix source they came from, so declining
    # an update can rebuild this exact version (--override-input); having it
    # here also keeps that source from being garbage-collected.
    environment.etc."nixhub/frc-fingerprint".text = lib.concatStringsSep "\n" (
      [ "source ${inputs.frc-ni-nix}" ]
      ++ lib.mapAttrsToList (n: p: "pkg-${n} ${p}") config.programs.frc-ni.packages
      ++ lib.mapAttrsToList (n: p: "vm-${n} ${p}") config.virtualisation.frc-windows-vm.media
    ) + "\n";

    # "frc-windows" libvirt VM for the official NI Driver Station and CTRE
    # Phoenix Tuner X (no Linux build; the Android one is ARM64-only and the
    # Windows one is a Store app Wine can't run). With windowsIso set
    # it installs itself: wipes its own disk, Windows 11 Pro (generic key,
    # unactivated), auto-logon local account frc/frc, then on first logon
    # installs Tuner X (winget/msstore) and the 2026 NI Game Tools from the
    # attached ISO. Run `frc-windows` to start it and open its screen; the
    # first run is a 30-60 min unattended install, which `rebuild` also redoes
    # whenever the install settings change. Networking is passt with the DS's
    # inbound ports forwarded from the host, so both the DS and Tuner X reach
    # the robot (tested on the team 190 robot over Ethernet).
    virtualisation.frc-windows-vm = {
      enable = true;
      users = lib.attrNames (lib.filterAttrs (_: u: u.isNormalUser) config.users.users);
      # Not redistributable, so not fetched: added to the store once with
      #   nix-store --add-fixed sha256 ~/Documents/ISOs/Win11_25H2_English_x64_v2.iso
      windowsIso = pkgs.requireFile {
        name = "Win11_25H2_English_x64_v2.iso";
        hash = "sha256-domEcGuQlHlBeyNoQ4kJRA8pZ/8FxqkZXtJmclTkZeM=";
        message = ''
          Add the Windows 11 ISO to the Nix store:
            nix-store --add-fixed sha256 ~/Documents/ISOs/Win11_25H2_English_x64_v2.iso
        '';
      };
    };
  };
}

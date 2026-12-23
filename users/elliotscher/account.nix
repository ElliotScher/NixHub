{ config, pkgs, lib, inputs, ... }:

let
  system = pkgs.stdenv.hostPlatform.system;
  frcPkgs = inputs.frc-nix.packages.${system};
in
{
  # Lets this user's flakes supply extra-substituters /
  # extra-trusted-public-keys through `nixConfig` (e.g. project flakes pulling
  # from ros.cachix.org) without a per-shell prompt or Nix silently ignoring
  # them. Concatenates with the "root" NixOS itself trusts.
  nix.settings.trusted-users = [ "elliotscher" ];

  users.users.elliotscher = {
    isNormalUser = lib.mkDefault true;
    description = lib.mkDefault "Elliot Scher";

    # NOTE: extraGroups and packages are not wrapped in mkDefault - both are
    # lists, so hosts can add to them with their own
    # `users.users.elliotscher.extraGroups = [ ... ];` /
    # `users.users.elliotscher.packages = with pkgs; [ ... ];`, which
    # concatenates rather than conflicts.
    extraGroups = [ "networkmanager" "wheel" ];

    packages = with pkgs; [
      git
      git-lfs
      gh
      libreoffice-qt
      hunspell
      hunspellDicts.en_US
      inputs.antigravity-cli-nix.packages.${system}.default
      inputs.claude-code-nix.packages.${system}.default
      inputs.claude-desktop.packages.${system}.default
      mpv
      tmux
      proton-vpn

      # Brave was removed from nixpkgs; it comes from Flathub instead (below).
      google-chrome

      slack
      karere
      discord

      # Zotero comes from Flathub (below).

      spotify

      jetbrains-toolbox
      # clion is wrapped below: its bundled C/C++ tooling (ninja,
      # clangd, gdb, lldb, clang-tidy) ships prelinked against gcc's libgcc
      # RPATH only, missing libstdc++.so.6, so those subprocesses fail to
      # launch ("full functionality will be available after restart").
      (symlinkJoin {
        name = "clion";
        paths = [ clion ];
        buildInputs = [ makeWrapper ];
        postBuild = ''
          wrapProgram $out/bin/clion \
            --prefix LD_LIBRARY_PATH : "${stdenv.cc.cc.lib}/lib"
        '';
      })
      intellij-idea
      pycharm
      webstorm

      # dash-to-dock's isolate-workspaces doesn't actually refresh a
      # favorited (always-shown) icon's running-indicator on a plain
      # workspace switch - only on a window actually moving between
      # workspaces or the app's own state changing (see the note by
      # org/gnome/shell/extensions/dash-to-panel in home.nix for the full
      # explanation, including the upstream issue). dash-to-panel's
      # equivalent TaskbarAppIcon listens to 'switch-workspace' directly
      # per-icon and unconditionally, so it doesn't have that gap.
      gnomeExtensions.dash-to-panel
      gnomeExtensions.appindicator
      gnomeExtensions.gsconnect
      gnomeExtensions.unlock-dialog-background

      # FRC tools from the frc-nix flake input. WPILib's own (Glass, SysId,
      # AdvantageScope, Elastic...) have app entries from programs.wpilib in
      # home.nix, which ask which WPILib version to start.
      frcPkgs.pathplanner
      frcPkgs.choreo
      frcPkgs.wpilib-utility

      kicad
      (callPackage ./cad-assistant.nix { })
    ];
  };

  # Apps installed and updated from Flathub by nix-flatpak on rebuild:
  # Brave (removed from nixpkgs), Bambu Studio (Bambu Lab's official build;
  # nixpkgs' bambu-studio has no binary cache hit and builds from source) and
  # Zotero (nixpkgs' build runs on Firefox ESR 140, end-of-life since
  # 2026-10-13 and marked insecure; the official build tracks upstream's
  # engine updates).
  services.flatpak = {
    enable = true;
    packages = [
      "com.brave.Browser"
      "com.bambulab.BambuStudio"
      "org.zotero.Zotero"
    ];
    update.onActivation = true;
  };
}

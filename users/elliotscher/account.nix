{ config, pkgs, lib, inputs, ... }:

{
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
      inputs.antigravity-cli-nix.packages.${pkgs.stdenv.hostPlatform.system}.default
      inputs.claude-code-nix.packages.${pkgs.stdenv.hostPlatform.system}.default
      inputs.claude-desktop.packages.${pkgs.stdenv.hostPlatform.system}.default
      mpv
      tmux
      proton-vpn

      # Brave was removed from nixpkgs; it comes from Flathub instead (below).
      google-chrome

      slack
      karere
      discord

      zotero

      spotify

      jetbrains-toolbox
      # jetbrains.clion is wrapped below: its bundled C/C++ tooling (ninja,
      # clangd, gdb, lldb, clang-tidy) ships prelinked against gcc's libgcc
      # RPATH only, missing libstdc++.so.6, so those subprocesses fail to
      # launch ("full functionality will be available after restart").
      (symlinkJoin {
        name = "clion";
        paths = [ jetbrains.clion ];
        buildInputs = [ makeWrapper ];
        postBuild = ''
          wrapProgram $out/bin/clion \
            --prefix LD_LIBRARY_PATH : "${stdenv.cc.cc.lib}/lib"
        '';
      })
      jetbrains.idea
      jetbrains.pycharm
      jetbrains.webstorm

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

      # FRC packages (from local frc-nix flake)
      inputs.frc-nix.packages.${pkgs.stdenv.hostPlatform.system}.advantagescope
      inputs.frc-nix.packages.${pkgs.stdenv.hostPlatform.system}.pathplanner
      inputs.frc-nix.packages.${pkgs.stdenv.hostPlatform.system}.sysid
      inputs.frc-nix.packages.${pkgs.stdenv.hostPlatform.system}.glass
      inputs.frc-nix.packages.${pkgs.stdenv.hostPlatform.system}.elastic-dashboard
      inputs.frc-nix.packages.${pkgs.stdenv.hostPlatform.system}.choreo
      inputs.frc-nix.packages.${pkgs.stdenv.hostPlatform.system}.wpilib-utility

      kicad
      (callPackage ./cad-assistant.nix { })
    ];
  };

  # Apps installed and updated from Flathub by nix-flatpak on rebuild:
  # Brave (removed from nixpkgs) and Bambu Studio (Bambu Lab's official
  # build; nixpkgs' bambu-studio has no binary cache hit and builds from source).
  services.flatpak = {
    enable = true;
    packages = [
      "com.brave.Browser"
      "com.bambulab.BambuStudio"
    ];
    update.onActivation = true;
  };
}

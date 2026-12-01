{
  description = "FRC-NI-Nix (NI FRC Game Tools on NixOS) Development Flake";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      # The NI tools FRC-NI-Nix packages are x86-only LabVIEW builds.
      supportedSystems = [ "x86_64-linux" ];

      # Helper function to generate attributes for each system
      forEachSystem = f: nixpkgs.lib.genAttrs supportedSystems (system: f rec {
        pkgs = import nixpkgs {
          inherit system;
          config.allowUnfree = true; # Allow unfree packages if needed
        };
      });

      shellBanner = import ../../lib/shell-banner.nix;
    in
    {
      # FRC-NI-Nix is itself a flake (packages, NixOS modules, checks), but
      # its development environment lives here like every other project's.
      # nipkg-tools and frc-ni-update are the project's own tools, so rather
      # than building a pinned copy of them, the shell provides their runtime
      # dependencies plus thin wrappers that run the working tree's current
      # sources - edits take effect immediately, no rebuild needed.
      devShells = forEachSystem ({ pkgs, ... }:
        let
          # msitools' own test suite currently fails in nixpkgs-unstable; the
          # tools work (same override as the project's frc-ni-update package).
          msitools = pkgs.msitools.overrideAttrs { doCheck = false; };

          projectRoot = ''
            root=$(git rev-parse --show-toplevel 2>/dev/null) || {
              echo "$(basename "$0"): run this inside the FRC-NI-Nix checkout" >&2
              exit 1
            }
          '';

          nipkg-tools = pkgs.writeShellScriptBin "nipkg-tools" ''
            ${projectRoot}
            exec ${pkgs.lib.getExe pkgs.python3} -I "$root/pkgs/nipkg-tools/nipkg_tools.py" "$@"
          '';

          # writeShellApplication (what the project packages it with) runs the
          # script under these options, so match them here.
          frc-ni-update = pkgs.writeShellScriptBin "frc-ni-update" ''
            ${projectRoot}
            exec ${pkgs.lib.getExe pkgs.bash} -o errexit -o nounset -o pipefail \
              "$root/pkgs/frc-ni-update/frc-ni-update.sh" "$@"
          '';
        in
        rec {
          frc-ni-nix = pkgs.mkShell {
            name = "FRC-NI-Nix";

            packages = [
              nipkg-tools
              frc-ni-update

              # Runtime dependencies of the two tools above.
              pkgs.python3
              pkgs.gnutar
              pkgs.zstd
              pkgs.p7zip
              pkgs.binutils
              pkgs.jq
              pkgs.curl
              msitools

              # Poking at NI installers / ISOs by hand.
              pkgs.cabextract

              pkgs.nixfmt-tree # what the project's `nix fmt` uses
            ];

            shellHook = ''
              ${shellBanner {
                title = "Welcome to the FRC-NI-Nix Development Environment";
                subtitle = "Using $(python3 --version) and $(nix --version).";
              }}
              echo ""
              center "You can work on the project using:"
              center "frc-ni-update SEASON ISO_YEAR VERSION"
              center "nipkg-tools --help"
              center "nix build .#frc-driver-station"
              center "nix flake check"
              center "nix fmt"
              echo "$BAR"
            '';
          };
          default = frc-ni-nix;
        });
    };
}

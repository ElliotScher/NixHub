{
  description = "WPILib-NixOS Development Flake";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      # The project itself is x86_64-linux only.
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      shellBanner = import ../../lib/shell-banner.nix;
    in
    {
      devShells.${system} = rec {
        wpilib-nixos = pkgs.mkShell {
          name = "wpilib-nixos";

          packages = [
            pkgs.gh # scripts/update-versions.sh
            pkgs.jq
            pkgs.librsvg # rsvg-convert, to preview the icons
            pkgs.shellcheck
          ];

          shellHook = ''
            ${shellBanner { title = "Welcome to the WPILib-NixOS Development Environment"; }}
            echo ""
            center "nix run . -- ARGS"
            center "nix flake check"
            center "scripts/test-wpilib.sh"
            center "scripts/update-versions.sh"
            center "Use this checkout in NixHub:"
            center "rebuild --override-input nixhub/wpilib-nixos path:$PWD"
            echo "$BAR"
          '';
        };

        default = wpilib-nixos;
      };
    };
}

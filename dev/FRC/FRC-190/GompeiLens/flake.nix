{
  description = "GompeiLens Development Flake";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      supportedSystems = [ "x86_64-linux" "aarch64-linux" ];

      forEachSystem = f: nixpkgs.lib.genAttrs supportedSystems (system: f rec {
        pkgs = import nixpkgs {
          inherit system;
          config.allowUnfree = true;
        };
      });

      shellBanner = import ../../../lib/shell-banner.nix;
    in
    {
      devShells = forEachSystem ({ pkgs, ... }: rec {
        # Development shell for GompeiLens. The repo itself has no flake: it
        # runs on Windows and Ubuntu, and its versions.json is the source of
        # truth for toolchain/dependency versions. C++ libraries (Eigen,
        # OpenCV, GoogleTest) come from CMake FetchContent, so this shell only
        # needs the toolchain and the lint tools CI also uses.
        gompeilens = pkgs.mkShell {
          name = "gompeilens";

          packages = [
            pkgs.cmake
            pkgs.ninja
            pkgs.gcc
            pkgs.clang-tools # clangd, clang-format, clang-tidy
            pkgs.gersemi # CMake formatter (.gersemirc)
            pkgs.gdb
            pkgs.git
            pkgs.actionlint
          ];

          env.CMAKE_EXPORT_COMPILE_COMMANDS = "1";

          # Nix's compiler wrapper makes signed overflow wrap, which turns off
          # UBSan's check for it. CI's compilers don't, so linux-asan would
          # miss overflows here that fail there.
          hardeningDisable = [ "strictoverflow" ];

          shellHook = ''
            # WPILib's prebuilt OpenCV needs libstdc++ at run time. Replaces
            # any inherited value rather than adding to it: e.g. CLion's
            # wrapper (users/elliotscher/account.nix) sets its own libstdc++,
            # which may be older than the g++ here.
            export LD_LIBRARY_PATH="${pkgs.stdenv.cc.cc.lib}/lib"
            ${shellBanner {
              title = "Welcome to the GompeiLens Development Environment";
              subtitle = "cmake --preset linux-debug && ctest --preset linux-debug";
            }}
            echo "$BAR"
          '';
        };
        default = gompeilens;
      });
    };
}

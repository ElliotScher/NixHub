{
  description = "GompeiDetect Development Flake";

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
        # Development shell for GompeiDetect. The repo itself has no flake: it
        # runs on Windows and Ubuntu, and its versions.json is the source of
        # truth for toolchain/dependency versions. C++ libraries (GoogleTest,
        # and later the detection engines) come from CMake FetchContent, so this
        # shell only needs the toolchain and the lint tools CI also uses.
        gompeidetect = pkgs.mkShell {
          name = "gompeidetect";

          packages = [
            pkgs.cmake
            pkgs.ninja
            pkgs.gcc
            pkgs.clang-tools # clangd, clang-format, clang-tidy
            pkgs.gersemi # CMake formatter (.gersemirc)
            pkgs.gdb
            pkgs.git
            pkgs.actionlint
            pkgs.python3
            # C++ coverage (scripts/coverage.sh). Links, because the clang package
            # itself would replace gcc as the shell's default compiler.
            (pkgs.runCommand "clang-coverage-tools" { } ''
              mkdir -p $out/bin
              ln -s ${pkgs.clang}/bin/clang ${pkgs.clang}/bin/clang++ $out/bin/
              ln -s ${pkgs.llvm}/bin/llvm-cov ${pkgs.llvm}/bin/llvm-profdata $out/bin/
            '')
          ];

          env.CMAKE_EXPORT_COMPILE_COMMANDS = "1";

          # Nix's compiler wrapper makes signed overflow wrap, which turns off
          # UBSan's check for it. CI's compilers don't, so linux-asan would
          # miss overflows here that fail there.
          hardeningDisable = [ "strictoverflow" ];

          shellHook = ''
            # Prebuilt libraries (WPILib's OpenCV, for its tag engine) need
            # libstdc++ at run time. Replaces
            # any inherited value rather than adding to it: e.g. CLion's
            # wrapper (users/elliotscher/account.nix) sets its own libstdc++,
            # which may be older than the g++ here.
            export LD_LIBRARY_PATH="${pkgs.stdenv.cc.cc.lib}/lib"
            ${shellBanner {
              title = "Welcome to the GompeiDetect Development Environment";
              subtitle = "cmake --preset linux-debug && ctest --preset linux-debug";
            }}
            echo "$BAR"
          '';
        };
        default = gompeidetect;
      });
    };
}

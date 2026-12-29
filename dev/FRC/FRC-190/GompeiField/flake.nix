{
  description = "GompeiField Development Flake";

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
        # Development shell for GompeiField. The repo itself has no flake: it
        # runs on Windows and Ubuntu, and its versions.json is the source of
        # truth for toolchain/dependency versions. C++ libraries (GoogleTest,
        # toml++, jsoncons) come from CMake FetchContent, so this shell only
        # needs the toolchain and the lint/validation tools CI also uses.
        gompeifield = pkgs.mkShell {
          name = "gompeifield";

          packages = [
            pkgs.cmake
            pkgs.ninja
            pkgs.gcc
            pkgs.clang-tools # clangd, clang-format, clang-tidy
            pkgs.gersemi # CMake formatter (.gersemirc)
            pkgs.gdb
            pkgs.git
            pkgs.pkg-config
            pkgs.openssl # HTTPS for the control API (system library on Ubuntu and Windows too)

            # Dashboard (decision D4): a Flutter desktop app. The wrapper brings
            # the GTK/pkg-config setup for `flutter build linux`; xvfb-run runs
            # its integration tests headless, as CI does.
            pkgs.flutter
            pkgs.xvfb-run
            (pkgs.python3.withPackages (ps: [
              ps.openapi-spec-validator
              ps.pyyaml
            ]))
            pkgs.check-jsonschema
            pkgs.actionlint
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
            # pyntcore's prebuilt wheel (.venv, scripts/setup-python.sh) finds
            # libstdc++ only through LD_LIBRARY_PATH. Replaces any inherited
            # value rather than adding to it: e.g. CLion's wrapper
            # (users/elliotscher/account.nix) sets its own libstdc++, which
            # may be older than the g++ here.
            export LD_LIBRARY_PATH="${pkgs.stdenv.cc.cc.lib}/lib"
            ${shellBanner {
              title = "Welcome to the GompeiField Development Environment";
              subtitle = "cmake --preset linux-debug && ctest --preset linux-debug";
            }}
            echo "$BAR"
          '';
        };
        default = gompeifield;
      });
    };
}

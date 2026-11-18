{
  description = "Micnote Development Flake";

  # Implements Micnote's own spec for this file: docs/PLAN.md §6.3 and
  # docs/stages/00a-dev-environment.md §4.5 in the Micnote repo. The repo
  # itself deliberately contains no Nix files - this flake is personal.

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    # Pinned Zephyr SDK (arm-zephyr-eabi). Nordic's toolchain-manager
    # binaries don't run on NixOS, so this replaces them.
    zephyr-nix = {
      url = "github:nix-community/zephyr-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The Android SDK only, from a newer nixpkgs than the rest of the shell:
    # the main input predates NDK r30 stable (versions.env's
    # ANDROID_NDK_VERSION), and moving it forward broke segger-jlink's
    # download. Fold back into nixpkgs once that input has the NDK.
    nixpkgs-android.url = "github:nixos/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs, zephyr-nix, nixpkgs-android }:
    let
      # Supported systems for development
      supportedSystems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];

      # Helper function to generate attributes for each system
      forEachSystem = f: nixpkgs.lib.genAttrs supportedSystems (system: f rec {
        inherit system;
        pkgs = import nixpkgs {
          inherit system;
          config = {
            allowUnfree = true; # nrfutil, segger-jlink, nrfconnect, Android SDK
            android_sdk.accept_license = true;
            segger-jlink.acceptLicense = true;
          };
        };
        zephyr = zephyr-nix.packages.${system};
        androidenv = (import nixpkgs-android {
          inherit system;
          config = {
            allowUnfree = true;
            android_sdk.accept_license = true;
          };
        }).androidenv;
      });

      shellBanner = import ../../lib/shell-banner.nix;
    in
    {
      devShells = forEachSystem ({ pkgs, zephyr, androidenv, ... }:
        let
          # NCS 3.x targets Zephyr SDK 0.17.x. Only the Arm toolchain is
          # fetched - the plain `sdk` attribute ships with no toolchains,
          # and sdkFull pulls every architecture.
          zephyrSdk = zephyr.sdk-1_0.override { targets = [ "arm-zephyr-eabi" ]; };
          llvm = pkgs.llvmPackages_latest;

          # Native libraries the Flutter Linux desktop build links against.
          flutterLinuxLibs = [
            pkgs.gtk3
            pkgs.libsecret
            pkgs.libepoxy
            pkgs.xz
          ];

          # flutter with those libraries on LD_LIBRARY_PATH for it and the
          # apps `flutter run` starts. Built bundles find them through their
          # RUNPATH anyway; this is a fallback. Scoped to flutter on purpose:
          # exporting it shell-wide made every other program pick up this
          # nixpkgs' libraries, e.g. the system kicad-cli then loaded an
          # older glibc's libm and crashed.
          # nixpkgs' flutter SDK with $ORIGIN put back on the Linux engine
          # libraries' RUNPATH. nixpkgs' patchelf replaces the upstream
          # RUNPATH ([$ORIGIN]) with store paths, so the engine can no longer
          # dlopen() a build hook's code asset (bundle/lib/libmicnote.so) by
          # name, and `flutter run` / built bundles fail with "Failed to load
          # dynamic library 'libmicnote.so'".
          flutterSdk = pkgs.runCommand "flutter-sdk-origin-rpath-${pkgs.flutter.version}" {
            nativeBuildInputs = [ pkgs.patchelf pkgs.lndir ];
          } ''
            mkdir -p $out
            lndir -silent ${pkgs.flutter.sdk} $out
            for f in $out/bin/cache/artifacts/engine/linux-*/libflutter_linux_gtk.so; do
              src=$(readlink -f "$f")
              rm "$f"
              cp "$src" "$f"
              chmod u+w "$f"
              patchelf --add-rpath '$ORIGIN' "$f"
            done
          '';

          flutter = pkgs.symlinkJoin {
            name = "flutter-micnote-${pkgs.flutter.version}";
            inherit (pkgs.flutter) version;
            paths = [ pkgs.flutter ];
            nativeBuildInputs = [ pkgs.makeWrapper ];
            postBuild = ''
              wrapProgram $out/bin/flutter \
                --set FLUTTER_ROOT ${flutterSdk} \
                --prefix LD_LIBRARY_PATH : ${pkgs.lib.makeLibraryPath (flutterLinuxLibs ++ [ pkgs.vulkan-loader ])}
            '';
          };

          commonPackages = [
            # Firmware (Zephyr / nRF Connect SDK)
            zephyrSdk
            zephyr.hosttools-nix
            pkgs.cmake
            pkgs.ninja
            pkgs.dtc
            pkgs.gperf
            pkgs.ccache
            pkgs.python3
            pkgs.uv
            # Lints/formats the repo's Python tooling (proto/regen.py). CI pins
            # RUFF_VERSION in tools/versions.env to this nixpkgs' version.
            pkgs.ruff
            pkgs.nrfutil
            # Headless = just libjlinkarm + udev rules: enough for nrfutil
            # (and pyocd) to flash over J-Link. The full segger-jlink pack
            # (JLinkExe, JLinkGDBServer for `west debug --runner jlink`)
            # pulls in segger-jlink-qt4, which nixpkgs flags insecure; swap
            # it in here, with that package in permittedInsecurePackages,
            # if J-Link GDB debugging is ever needed.
            pkgs.segger-jlink-headless
            pkgs.python3Packages.pyocd
            pkgs.nrfconnect

            # Core (libmicnote, C++23)
            llvm.clang
            llvm.clang-tools # clangd, clang-tidy, clang-format
            llvm.lld
            llvm.compiler-rt # libFuzzer
            # GCC comes from mkShell's stdenv (the newest nixpkgs ships,
            # above the spec's gcc >= 14 floor) - an explicit gccNN here
            # would only be shadowed by it on PATH.
            pkgs.pkg-config
            # protoc for proto/regen.py. Its pinned grpcio-tools wheel bundles
            # one, but that can't load libstdc++ on NixOS, so nanopb falls back
            # to this; the generated code is identical either way.
            pkgs.protobuf
            pkgs.dbus
            pkgs.bluez
            pkgs.vulkan-headers
            pkgs.vulkan-loader
            pkgs.shaderc
            pkgs.whisper-cpp
            pkgs.llama-cpp

            # App (Flutter)
            flutter
          ] ++ flutterLinuxLibs;

          # nixpkgs' cc-wrapper adds -D_FORTIFY_SOURCE to every host compile,
          # even unoptimized ones. Zephyr's native_sim runner is built at -O0
          # with -Werror, so glibc's "_FORTIFY_SOURCE requires compiling with
          # optimization" warning fails every `west twister -p native_sim` run.
          # Ubuntu/macOS compilers only fortify optimized builds, so this also
          # brings local host builds in line with CI.
          hardeningDisable = [ "fortify" "fortify3" ];

          commonShellHook = ''
            export ZEPHYR_TOOLCHAIN_VARIANT=zephyr
            export ZEPHYR_SDK_INSTALL_DIR="${zephyrSdk}"
            # Zephyr's CMake finds the toolchain through the variable above;
            # this just makes arm-zephyr-eabi-gcc/-gdb callable directly too.
            export PATH="${zephyrSdk}/gnu/arm-zephyr-eabi/bin:$PATH"
            export CMAKE_EXPORT_COMPILE_COMMANDS=1
            # Drop any inherited LD_LIBRARY_PATH: it outranks RUNPATH, so e.g.
            # CLion's wrapper (gcc 15 libstdc++, users/elliotscher/account.nix)
            # made binaries built here with the newer g++ fail to start with
            # "GLIBCXX_3.4.36 not found". Nothing here needs it; the flutter
            # wrapper above sets its own.
            unset LD_LIBRARY_PATH
            # nixpkgs' flutter wrapper sets up its own SDK root; a stale
            # FLUTTER_ROOT from elsewhere would override it.
            unset FLUTTER_ROOT
            # Stops `flutter doctor` complaining about a missing Chrome -
            # web isn't a Micnote target.
            export CHROME_EXECUTABLE=""

            # 1. Python venv for west and the NCS requirements (uv-managed,
            #    not zephyr-nix's pythonEnv: that one follows upstream
            #    Zephyr's requirements, NCS has its own).
            if [ ! -d ".venv" ]; then
              center "Creating virtual environment with west..."
              uv venv --python "${pkgs.python3}/bin/python3"
              VIRTUAL_ENV=.venv uv pip install west
            fi
            source .venv/bin/activate

            # 2. Once `west update` has fetched Zephyr and NCS, install their
            #    requirements - re-run only when those files change.
            _reqs=""
            for _f in external/zephyr/scripts/requirements.txt external/nrf/scripts/requirements.txt; do
              [ -f "$_f" ] && _reqs="$_reqs $_f"
            done
            if [ -n "$_reqs" ]; then
              _hash=$(cat $_reqs | sha256sum | cut -d' ' -f1)
              if [ "$(cat .venv/.micnote-reqs-hash 2>/dev/null)" != "$_hash" ]; then
                center "Zephyr/NCS requirements changed. Installing..."
                uv pip install $(printf -- '-r %s ' $_reqs) && echo "$_hash" > .venv/.micnote-reqs-hash
              fi
            fi
            unset _f _reqs _hash

            echo ""
            if [ -d firmware ] && [ ! -d .west ]; then
              center "Fetch the firmware dependencies with:"
              center "west init -l firmware && west update"
            elif [ ! -d firmware ]; then
              center "Repo not scaffolded yet (Phase 0b) - firmware/, core/ and app/"
              center "will pick up this toolchain once they exist."
            fi
            if [ -x scripts/doctor.sh ]; then
              scripts/doctor.sh --quiet || center "scripts/doctor.sh reported problems (see above)."
            fi
          '';

          # Matches Micnote's tools/versions.env (ANDROID_PLATFORM,
          # ANDROID_BUILD_TOOLS, ANDROID_NDK_VERSION, ANDROID_CMAKE); update
          # both together. The SDK is read-only in the store, so Gradle can't
          # download anything missing: app/android pins the same NDK.
          androidSdk = (androidenv.composeAndroidPackages {
            includeNDK = true;
            ndkVersions = [ "30.0.16248370" ];
            platformVersions = [ "36" ];
            buildToolsVersions = [ "36.0.0" ];
            cmakeVersions = [ "3.22.1" ];
          }).androidsdk;
        in
        rec {
          # Firmware + core + desktop app.
          micnote = pkgs.mkShell {
            name = "micnote";
            packages = commonPackages;
            inherit hardeningDisable;
            shellHook = ''
              ${shellBanner {
                title = "Welcome to the Micnote Development Environment";
                subtitle = "Zephyr SDK ${zephyrSdk.version}, LLVM ${llvm.clang.version}, Flutter ${flutter.version}.";
              }}
              ${commonShellHook}
              echo "$BAR"
            '';
          };

          # micnote plus the Android SDK/NDK for the mobile app.
          android = pkgs.mkShell {
            name = "micnote-android";
            packages = commonPackages ++ [ androidSdk pkgs.jdk17 ];
            inherit hardeningDisable;
            env = {
              ANDROID_HOME = "${androidSdk}/libexec/android-sdk";
              ANDROID_SDK_ROOT = "${androidSdk}/libexec/android-sdk";
              JAVA_HOME = "${pkgs.jdk17.home}";
            };
            shellHook = ''
              ${shellBanner {
                title = "Welcome to the Micnote Android Development Environment";
                subtitle = "Everything in the default shell, plus the Android SDK/NDK.";
              }}
              for _ndk in "$ANDROID_HOME"/ndk/*; do export ANDROID_NDK_ROOT="$_ndk"; done
              unset _ndk
              ${commonShellHook}
              echo "$BAR"
            '';
          };

          # PCB and enclosure work - kept separate since it's large and
          # unrelated to the code.
          hardware = pkgs.mkShell {
            name = "micnote-hardware";
            packages = [
              pkgs.kicad
              pkgs.freecad
              pkgs.openscad
            ];
            shellHook = ''
              ${shellBanner {
                title = "Welcome to the Micnote Hardware Environment";
                subtitle = "KiCad, FreeCAD and OpenSCAD.";
              }}
              echo "$BAR"
            '';
          };

          default = micnote;
        });
    };
}

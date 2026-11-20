{
  description = "GompeiVision (FPGA) Development Flake";

  # Personal NixOS shell for the FPGA GompeiVision repo at
  # ~/Documents/Development/FRC/GompeiVision-FPGA (remote ElliotScher/GompeiVision).
  # Not the CPU pipeline at FRC/FRC_190/GompeiVision (Team-190/GompeiVision),
  # which has its own flake. The repo itself deliberately contains no Nix
  # files: students use its scripts/bootstrap.sh (Ubuntu 24.04 / WSL2), and
  # this shell provides the same tools so its scripts/doctor.sh passes here
  # unchanged. Versions are pinned in the repo's tools/versions.env; doctor
  # accepts those or newer, and the Python tools are installed at exactly
  # those pins.

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      # Supported systems for development
      supportedSystems = [ "x86_64-linux" "aarch64-linux" ];

      # Helper function to generate attributes for each system
      forEachSystem = f: nixpkgs.lib.genAttrs supportedSystems (system: f rec {
        inherit system;
        pkgs = import nixpkgs {
          inherit system;
          config.allowUnfree = true; # gcc-arm-embedded
        };
      });

      shellBanner = import ../../lib/shell-banner.nix;
    in
    {
      devShells = forEachSystem ({ pkgs, ... }:
        let
          # Cross toolchain for the K26's Cortex-A53 cores (APU track).
          aarch64Cc = pkgs.pkgsCross.aarch64-multiplatform.buildPackages.gcc;
          aarch64Binutils = pkgs.pkgsCross.aarch64-multiplatform.buildPackages.binutils;

          # nixpkgs names the cross tools aarch64-unknown-linux-gnu-*; the
          # repo's scripts (and Ubuntu's g++-aarch64-linux-gnu) use
          # aarch64-linux-gnu-*. Link the Ubuntu names to the Nix ones.
          aarch64Aliases = pkgs.runCommand "aarch64-linux-gnu-aliases" { } ''
            mkdir -p $out/bin
            for dir in ${aarch64Cc}/bin ${aarch64Binutils}/bin; do
              for f in $dir/aarch64-unknown-linux-gnu-*; do
                name=$(basename "$f")
                ln -sf "$f" "$out/bin/aarch64-linux-gnu-''${name#aarch64-unknown-linux-gnu-}"
              done
            done
          '';

          commonPackages = [
            pkgs.git
            pkgs.gnumake
            # GCC comes from mkShell's stdenv; an explicit gccNN here would
            # only be shadowed by it on PATH.
            pkgs.clang-tools # clangd + clang-format
            pkgs.python3
            pkgs.uv

            # Hardware track: RTL lint and simulation. cocotb and pytest go
            # in .venv (shellHook below), at the repo's pins.
            pkgs.verilator
            pkgs.verible
            pkgs.gtkwave

            # RPU track: Cortex-R5F bare metal / FreeRTOS.
            pkgs.gcc-arm-embedded

            # APU track: Cortex-A53 Linux apps.
            aarch64Cc
            aarch64Aliases
            pkgs.cmake
            pkgs.ninja

            # Robot track: WPILib 2027 / SystemCore needs JDK 25. Gradle comes
            # from the robot library's wrapper.
            pkgs.jdk25

            # ML track (Vitis AI image) and the legacy CPU pipeline's
            # Dockerfile.X86/Dockerfile.ARM builds. Rootless Docker itself is
            # enabled in hosts/atta/configuration.nix.
            pkgs.docker-client
            pkgs.docker-buildx
          ];

          # Not provided: the AMD tools (Vivado/Vitis/PetaLinux, pinned in
          # versions.env). They're unfree, huge and FHS-bound; doctor reports
          # them as optional, and bitstreams build on the shared build machine.

          commonShellHook = ''
            export JAVA_HOME="${pkgs.jdk25.home}"
            export CMAKE_EXPORT_COMPILE_COMMANDS=1
            # Drop any inherited LD_LIBRARY_PATH: it outranks RUNPATH, so e.g.
            # CLion's wrapper (users/elliotscher/account.nix) can make
            # binaries built here with a newer g++ fail to start. Nothing here
            # needs it.
            unset LD_LIBRARY_PATH

            # Python venv for cocotb and pytest, at the pins in the repo's
            # tools/versions.env (the same .venv bootstrap.sh makes on
            # Ubuntu). Reinstalled only when versions.env changes.
            if [ -f tools/versions.env ]; then
              if [ ! -d .venv ]; then
                center "Creating virtual environment..."
                uv venv --quiet --python "${pkgs.python3}/bin/python3"
              fi
              _hash=$(sha256sum tools/versions.env | cut -d' ' -f1)
              if [ "$(cat .venv/.gompeivision-pins-hash 2>/dev/null)" != "$_hash" ]; then
                center "tools/versions.env changed. Installing pinned Python tools..."
                _cocotb=$(sed -n 's/^COCOTB_VERSION=//p' tools/versions.env)
                _pytest=$(sed -n 's/^PYTEST_VERSION=//p' tools/versions.env)
                VIRTUAL_ENV=.venv uv pip install --quiet "cocotb==$_cocotb" "pytest==$_pytest" &&
                  echo "$_hash" > .venv/.gompeivision-pins-hash
              fi
              source .venv/bin/activate
              unset _hash _cocotb _pytest
            fi

            echo ""
            if [ -x scripts/doctor.sh ]; then
              scripts/doctor.sh --quiet || center "scripts/doctor.sh reported problems (see above)."
            else
              center "No project checked out here yet. Clone it first:"
              center "git clone https://github.com/ElliotScher/GompeiVision.git ."
            fi
          '';
        in
        rec {
          # Every track: RTL/simulation, RPU, APU, robot library, ML.
          gompeivision = pkgs.mkShell {
            name = "gompeivision";
            packages = commonPackages;
            shellHook = ''
              ${shellBanner {
                title = "Welcome to the GompeiVision (FPGA) Development Environment";
                subtitle = "Verilator ${pkgs.verilator.version}, ARM GCC, AArch64 GCC ${aarch64Cc.version}, JDK 25.";
              }}
              ${commonShellHook}
              echo "$BAR"
            '';
          };

          # Carrier/camera boards and the machined enclosure (Stage 9). Kept
          # separate since it's large and unrelated to the code.
          cad = pkgs.mkShell {
            name = "gompeivision-cad";
            packages = [
              pkgs.kicad
              pkgs.freecad
            ];
            shellHook = ''
              ${shellBanner {
                title = "Welcome to the GompeiVision CAD Environment";
                subtitle = "KiCad and FreeCAD (CAM for the 3-axis mill).";
              }}
              echo "$BAR"
            '';
          };

          default = gompeivision;
        });
    };
}

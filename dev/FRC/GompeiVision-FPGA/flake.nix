{
  description = "GompeiVision-FPGA Development Flake";

  # Personal NixOS shell for the FPGA GompeiVision repo at
  # ~/Documents/Development/FRC/GompeiVision-FPGA (remote ElliotScher/GompeiVision-FPGA).
  # Not the CPU pipeline at FRC/FRC-190/GompeiVision (Team-190/GompeiVision),
  # which has its own flake. The repo itself deliberately contains no Nix
  # files: students use its scripts/bootstrap.sh (Ubuntu 24.04 / WSL2), and
  # this shell provides the same tools so its scripts/doctor.sh passes here
  # unchanged. Versions are pinned in the repo's tools/versions.env; doctor
  # accepts those or newer, and the Python tools are installed at exactly
  # those pins.

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    # Vivado only, pinned by commit so `nix flake update` can't move it: any
    # change to this nixpkgs re-runs the hour-long install. Bump it on purpose.
    nixpkgs-vivado.url = "github:nixos/nixpkgs/0bb8272318b4ca41bf0edc6224df3e3e3046b70d";
  };

  outputs = { self, nixpkgs, nixpkgs-vivado }:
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

      # Vivado ML Standard 2023.1 (AMD_TOOLS_VERSION in the repo's
      # versions.env), x86-64 only. Reproducible from this flake plus the
      # installer, which AMD doesn't let anyone redistribute: requireFile pins
      # it by hash, and you add it to the store once (see the message below).
      # The install runs the AMD installer in batch mode inside the build, with
      # only the K26's devices; the tools then run in an FHS env.
      vivado =
        let
          vp = import nixpkgs-vivado {
            system = "x86_64-linux";
            config.allowUnfree = true;
          };
          version = "2023.1";

          src = vp.requireFile {
            name = "Xilinx_Unified_2023.1_0507_1903.tar.gz";
            sha256 = "2aaec6c250ef7533fe5f7faed5b8d0524732efeec53459db3a22095c5f3b9c39";
            message = ''
              The Vivado 2023.1 installer isn't in the Nix store. Download
              "AMD Unified Installer for FPGAs & Adaptive SoCs 2023.1: SFD"
              (Xilinx_Unified_2023.1_0507_1903.tar.gz, 119 GB,
              MD5 f2011ceba52b109e3551c1d3189a8c9c) from
                https://www.amd.com/en/support/downloads/adaptive-socs-and-fpgas/development-tools/2023-1.html
              and add it:
                nix-store --add-fixed sha256 ~/Downloads/Xilinx_Unified_2023.1_0507_1903.tar.gz
            '';
          };

          # From `xsetup -b ConfigGen` (Vivado, Vivado ML Standard), with only
          # Zynq UltraScale+ MPSoC and the Kria SOM devices. Destination is
          # filled in at build time.
          installConfig = vp.writeText "vivado-install-config.txt" ''
            Edition=Vivado ML Standard
            Product=Vivado
            Destination=@out@
            Modules=Virtex UltraScale+ HBM:0,DocNav:0,Kintex UltraScale:0,Artix UltraScale+:0,Spartan-7:0,Artix-7:0,Virtex UltraScale+:0,Vitis Model Composer(Toolbox for MATLAB and Simulink. Includes the functionality of System Generator for DSP):0,Zynq UltraScale+ MPSoC:1,Zynq-7000:0,Virtex UltraScale+ 58G:0,Kintex-7:0,Install Devices for Kria SOMs and Starter Kits:1,Kintex UltraScale+:0
            InstallOptions=
            CreateProgramGroupShortcuts=0
            ProgramGroupFolder=Xilinx Design Tools
            CreateShortcutsForAllUsers=0
            CreateDesktopShortcuts=0
            CreateFileAssociation=0
            EnableDiskUsageOptimization=1
          '';

          install = vp.stdenvNoCC.mkDerivation {
            pname = "vivado-install";
            inherit version src;
            # The installer is Java plus a few native libs. Run it on nixpkgs'
            # JDK 17 (its own JRE needs an FHS loader) with libstdc++ on the
            # library path; nothing it installs is patched.
            nativeBuildInputs = [ vp.getconf ];
            preferLocalBuild = true;
            allowSubstitutes = false;
            dontConfigure = true;
            dontBuild = true;
            dontFixup = true; # tens of GB of prebuilt binaries: no strip/patchelf
            installPhase = ''
              runHook preInstall
              patchShebangs xsetup bin
              sed -i 's|/bin/rm|rm|' xsetup
              sed -i "s|/tmp/TMP_LD_LIB_PATH|$TMPDIR/TMP_LD_LIB_PATH|" bin/setup-boot-loader.sh
              export HOME=$TMPDIR/home
              mkdir -p $HOME $out
              # The installer reads Java's user.home, not $HOME.
              export JAVA_TOOL_OPTIONS="-Duser.home=$HOME"
              export XIC_JRE_LOCATION=${vp.jdk17_headless}/lib/openjdk
              export LD_LIBRARY_PATH=${vp.stdenv.cc.cc.lib}/lib
              substitute ${installConfig} install_config.txt --subst-var out
              ./xsetup --agree XilinxEULA,3rdPartyEULA --batch Install --config install_config.txt
              test -x $out/Vivado/${version}/bin/vivado
              runHook postInstall
            '';
          };

          # What Vivado expects of a RHEL/Ubuntu system.
          fhs = vp.buildFHSEnv {
            name = "xilinx-fhs";
            targetPkgs = p: with p; [
              bash coreutils gnugrep gnused gawk findutils which procps nettools
              lsb-release unzip gnumake graphviz
              stdenv.cc.cc.lib zlib ncurses5 libxcrypt-legacy libuuid
              glib gtk3 freetype fontconfig dejavu_fonts
              libx11 libxext libxrender libxtst libxi libxft libxcb
            ];
            profile = ''
              export LANG=en_US.UTF-8
              export LOCALE_ARCHIVE=${vp.glibcLocales}/lib/locale/locale-archive
            '';
            # Vivado's Tcl libs need libtinfo.so.5. In ncurses5 that's a
            # symlink to libncursesw.so.5, so ldconfig caches it only under
            # that soname, and nixpkgs' glibc doesn't search /usr/lib64 by
            # itself. Without this, `vivado -version` works but every batch
            # or GUI run fails to load librdi_commontasks.so.
            runScript = vp.writeShellScript "xilinx-fhs-run" ''
              export LD_LIBRARY_PATH=${vp.ncurses5}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
              exec "$@"
            '';
          };
        in
        # One wrapper per tool in Vivado's bin (vivado, xvlog, xelab, xsim,
        # hw_server, ...). It also records the installer's store path, so the
        # 119 GB source stays alive while this is (a rebuild needs it again).
        vp.runCommand "vivado-${version}" { } ''
          mkdir -p $out/bin $out/share/vivado
          echo ${src} > $out/share/vivado/installer
          for tool in ${install}/Vivado/${version}/bin/*; do
            [ -f "$tool" ] && [ -x "$tool" ] || continue
            cat > $out/bin/$(basename "$tool") <<EOF
          #!${vp.runtimeShell}
          exec ${fhs}/bin/xilinx-fhs "$tool" "\$@"
          EOF
            chmod +x $out/bin/$(basename "$tool")
          done
        '';
    in
    {
      packages.x86_64-linux.vivado = vivado;

      devShells = forEachSystem ({ pkgs, system, ... }:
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

          # Vivado comes from `vivado` above. Not provided yet: Vitis and
          # PetaLinux (versions.env); the same installer has Vitis, so it
          # can be added the same way without another download.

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
              center "git clone https://github.com/ElliotScher/GompeiVision-FPGA.git ."
            fi
          '';
        in
        let
          # Not on aarch64: AMD ships Vivado for x86-64 only.
          amdTools = nixpkgs.lib.optionals (system == "x86_64-linux") [ vivado ];
        in
        rec {
          # Every track: RTL/simulation, RPU, APU, robot library, ML.
          gompeivision = pkgs.mkShell {
            name = "gompeivision";
            packages = commonPackages ++ amdTools;
            shellHook = ''
              ${shellBanner {
                title = "Welcome to the GompeiVision-FPGA Development Environment";
                subtitle = "Verilator ${pkgs.verilator.version}, ARM GCC, AArch64 GCC ${aarch64Cc.version}, JDK 25${nixpkgs.lib.optionalString (system == "x86_64-linux") ", Vivado 2023.1"}.";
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
                title = "Welcome to the GompeiVision-FPGA CAD Environment";
                subtitle = "KiCad and FreeCAD (CAM for the 3-axis mill).";
              }}
              echo "$BAR"
            '';
          };

          default = gompeivision;
        });
    };
}

{
  description = "190battMonitor (Gompei Power) Development Flake";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      # Supported systems for development
      supportedSystems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];

      # Helper function to generate attributes for each system
      forEachSystem = f: nixpkgs.lib.genAttrs supportedSystems (system: f rec {
        pkgs = import nixpkgs {
          inherit system;
          config.allowUnfree = true; # Allow unfree packages if needed
        };
      });

      shellBanner = import ../../../lib/shell-banner.nix;
    in
    {
      devShells = forEachSystem ({ pkgs, ... }:
        let
          lib = pkgs.lib;

          # desktop/package.json pins electron ^45 and node >=22.12.
          # The -bin build avoids compiling Chromium locally.
          electron = pkgs.electron_45-bin;

          # tools/pit_monitor.py (tools/requirements.txt: pyserial).
          python = pkgs.python3.withPackages (ps: [ ps.pyserial ]);

          basePackages = [
            pkgs.nodejs_22 # desktop/ (Vite, Vitest, Electron)
            electron
            pkgs.gcc # firmware/test/run.sh builds the sketches for the PC simulator
            pkgs.gnumake
            pkgs.clang-tools # clangd for the .ino/.cpp sources
            python
            pkgs.arduino-cli # flashing the Nano (core arduino:avr, lib "Adafruit NeoPixel")
            pkgs.avrdude
            pkgs.picocom # quick look at the monitor's serial output (57600 baud)
            pkgs.git
          ];

          mkBattShell = { name, packages, pcb }: pkgs.mkShell {
            inherit name packages;

            # npm's prebuilt Electron is a generic-Linux binary that can't run on
            # NixOS, so skip the download and point Electron at nixpkgs' build.
            env = {
              ELECTRON_SKIP_BINARY_DOWNLOAD = "1";
            } // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
              ELECTRON_OVERRIDE_DIST_PATH = "${electron}/libexec/electron";
            };

            shellHook = ''
              ${shellBanner {
                title = "Welcome to the 190battMonitor Development Environment";
                subtitle = "Node.js $(node --version), Electron ${electron.version}${lib.optionalString pcb ", KiCad ${pkgs.kicad.version}"}.";
              }}
              echo ""

              # Install/sync desktop/node_modules from package-lock.json.
              if [ -f desktop/package-lock.json ]; then
                if [ ! -d desktop/node_modules ]; then
                  center "Installing desktop dependencies..."
                  (cd desktop && npm install)
                elif [ desktop/package-lock.json -nt desktop/node_modules ]; then
                  center "package-lock.json updated. Reinstalling dependencies..."
                  (cd desktop && npm install && touch node_modules)
                else
                  center "Desktop dependencies are up-to-date."
                fi
                echo ""
                center "You can run your project using:"
                center "cd desktop && npm run app   (the desktop app)"
                center "cd desktop && npm test"
                center "bash firmware/test/run.sh   (firmware sim tests)"
                center "python tools/pit_monitor.py live"
                ${lib.optionalString pcb ''center "kicad pcbs/battmonitr/battmonitr.kicad_pro"''}
                echo ""
                center "First-time flashing setup:"
                center "arduino-cli core install arduino:avr"
                center "arduino-cli lib install \"Adafruit NeoPixel\""
              else
                center "No project checked out here yet. Clone it first:"
                center "git clone https://github.com/strongalex/190battMonitor.git ."
              fi
              echo "$BAR"
            '';
          };
        in
        rec {
          # Desktop app, firmware tests/flashing, and the Python pit tool.
          battmonitor = mkBattShell {
            name = "190battmonitor";
            packages = basePackages;
            pcb = false;
          };

          # Same, plus KiCad for pcbs/battmonitr (large download, so kept separate).
          pcb = mkBattShell {
            name = "190battmonitor-pcb";
            packages = basePackages ++ [ pkgs.kicad ];
            pcb = true;
          };

          default = battmonitor;
        });
    };
}

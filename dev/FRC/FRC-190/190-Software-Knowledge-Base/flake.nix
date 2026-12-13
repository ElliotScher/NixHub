{
  description = "190-Software-Knowledge-Base Development Flake";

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
          linux = pkgs.stdenv.hostPlatform.isLinux;

          # Versions match the repo's pins: training/toolchain.json (wpilib.java = 25),
          # .github/workflows/training.yml (node 22, FLUTTER_VERSION 3.41.9) and
          # platform/windows/launcher/go.mod (go 1.26).
          jdk = pkgs.jdk25;

          # The docs site and the training tooling (`npm run training -- ...`): Docusaurus,
          # GompeiLib / track builds via ./gradlew, and the javadoc API docs (`apidocs`).
          sitePackages = [
            pkgs.nodejs_22
            jdk
            pkgs.git
            pkgs.curl
            pkgs.jq
            pkgs.python3 # platform/stack/make-compose.py, build-deb.sh, test-deb.sh
          ];

          # The training platform: desktop app (Flutter), Linux .deb + apt repo, Windows
          # launcher/installer pieces, AdvantageScope Lite. Docker itself comes from the system.
          platformPackages = [
            pkgs.go_1_26 # platform/windows/launcher, platform/stack/start.sh
            pkgs.shellcheck # CI lints platform/linux and platform/stack scripts
            pkgs.gnupg # apt repo signing (make-apt-repo.sh, build-deb.sh)
            pkgs.gnupatch # advantagescope-lite/build.sh
          ]
          ++ lib.optionals linux [
            pkgs.flutter341 # platform/desktop; same version as CI
            # `flutter build linux` (platform/desktop/linux/CMakeLists.txt: gtk+-3.0, glib, gio)
            pkgs.clang
            pkgs.cmake
            pkgs.ninja
            pkgs.pkg-config
            pkgs.gtk3
            pkgs.dpkg # dpkg-deb: platform/linux/build-deb.sh
            pkgs.apt # apt-ftparchive: platform/linux/make-apt-repo.sh
            pkgs.pkgsCross.mingwW64.buildPackages.binutils # x86_64-w64-mingw32-windres: windows/build.sh
          ];

          mkKbShell = { name, packages, full }: pkgs.mkShell {
            inherit name packages;

            JAVA_HOME = "${jdk}";

            shellHook = ''
              ${shellBanner {
                title = "Welcome to the 190-Software-Knowledge-Base Development Environment";
                subtitle = "Node.js $(node --version), Java ${jdk.version}${lib.optionalString (full && linux) ", Flutter ${pkgs.flutter341.version}"}.";
              }}
              echo ""

              # Install/sync node_modules from package-lock.json (the site, and the training server).
              sync_node_modules() {
                local dir=$1 label=$2
                [ -f "$dir/package-lock.json" ] || return 0
                if [ ! -d "$dir/node_modules" ]; then
                  center "Installing $label dependencies..."
                  (cd "$dir" && npm install)
                elif [ "$dir/package-lock.json" -nt "$dir/node_modules" ]; then
                  center "$label package-lock.json updated. Reinstalling dependencies..."
                  (cd "$dir" && npm install && touch node_modules)
                else
                  center "$label dependencies are up-to-date."
                fi
              }
              sync_node_modules . "Site"
              ${lib.optionalString full ''sync_node_modules platform/server "Server"''}

              echo ""
              center "You can run your project using:"
              center "npm start  (the site)"
              center "npm run build"
              center "npm run training -- apidocs  (API docs for /api)"
              center "npm run training -- pages --check"
              ${lib.optionalString full ''
                center "cd platform/server && npm run dev:local"
                center "cd platform/desktop && flutter run -d linux"
              ''}
              echo "$BAR"
            '';
          };
        in
        rec {
          # Everything: site, training tooling, and the training platform (desktop app, packaging).
          knowledge-base = mkKbShell {
            name = "190-software-knowledge-base";
            packages = sitePackages ++ platformPackages;
            full = true;
          };

          # Just the site and training tooling (no Flutter or packaging tools).
          site = mkKbShell {
            name = "190-software-knowledge-base-site";
            packages = sitePackages;
            full = false;
          };

          default = knowledge-base;
        });
    };
}

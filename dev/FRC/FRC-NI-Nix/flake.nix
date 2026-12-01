{
  description = "FRC-NI-Nix: dev shell, plus its NixHub system module and rebuild hook";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    # The project itself (pinned in this flake's flake.lock); its NixOS module is
    # what nixosModules.nixhub below configures. Update with
    #   nix flake update frc-ni-nix   (in this directory)
    frc-ni-nix.url = "github:ElliotScher/FRC-NI-Nix";
  };

  outputs = { self, nixpkgs, frc-ni-nix }:
    let
      # The NI tools and the Windows VM are x86-only.
      supportedSystems = [ "x86_64-linux" ];

      # Helper function to generate attributes for each system
      forEachSystem = f: nixpkgs.lib.genAttrs supportedSystems (system: f rec {
        pkgs = import nixpkgs {
          inherit system;
          config.allowUnfree = true; # Allow unfree packages if needed
        };
      });

      shellBanner = import ../../lib/shell-banner.nix;
      nixhubHooks = import ../../lib/nixhub-hooks.nix;
    in
    {
      # ---------------------------------------------------------------------
      # System config NixHub's `rebuild` adds to the host (see the hook below):
      # the frc-windows VM (official NI Driver Station + Phoenix Tuner X), the
      # roboRIO 2 SD flasher and the host-side robot networking. On only when
      # the hook chose it (choices.frc-ni.enable); a plain nixos-rebuild leaves
      # FRC out.
      # ---------------------------------------------------------------------
      nixosModules.nixhub = { config, lib, pkgs, choices, ... }:
        let
          vm = config.frc-ni.vm;

          # The FIRST symbol from the FRC logo, cropped (viewBox) away from the
          # "FIRST ROBOTICS COMPETITION" wordmark underneath it, which is
          # unreadable at taskbar size.
          frcIcon = pkgs.runCommand "frc-windows-icon.svg" {
            src = pkgs.fetchurl {
              url = "https://upload.wikimedia.org/wikipedia/en/a/a4/FIRST_Robotics_Competition_%28logo%29.svg";
              hash = "sha256-d2n2ePqhMZ/AirMPB1rPav0tEZIt3ja55kbab+A47KU=";
            };
          } ''
            sed -e '0,/viewBox="[^"]*"/s//viewBox="80 -4 86 72"/' "$src" > "$out"
          '';
        in
        {
        imports = [ frc-ni-nix.nixosModules.default ];

        # App-grid / taskbar launcher for the VM (pinned in home.nix's
        # favorite-apps). The launcher only prints to stderr when it fails
        # (e.g. the Driver Station ports are already taken), so it runs without
        # a terminal; run `frc-windows` in one to see why if nothing opens.
        # StartupWMClass groups the running virt-viewer window under this icon.
        environment.systemPackages = lib.mkIf (config.frc-ni.enable && vm.enable) [
          (pkgs.makeDesktopItem {
            name = vm.name;
            desktopName = "FRC Windows VM";
            genericName = "FRC Driver Station";
            comment = "Windows VM with the official NI Driver Station and Phoenix Tuner X";
            exec = vm.name;
            icon = "${frcIcon}";
            categories = [ "Development" "Utility" ];
            startupWMClass = "virt-viewer";
          })
        ];

        frc-ni = {
          enable = choices.frc-ni.enable or false;
          vm = {
            users = lib.attrNames (lib.filterAttrs (_: u: u.isNormalUser) config.users.users);
            # Not redistributable, so not fetched: added to the store once with
            #   nix-store --add-fixed sha256 ~/Documents/ISOs/Win11_25H2_English_x64_v2.iso
            windowsIso = pkgs.requireFile {
              name = "Win11_25H2_English_x64_v2.iso";
              hash = "sha256-domEcGuQlHlBeyNoQ4kJRA8pZ/8FxqkZXtJmclTkZeM=";
              message = ''
                Add the Windows 11 ISO to the Nix store:
                  nix-store --add-fixed sha256 ~/Documents/ISOs/Win11_25H2_English_x64_v2.iso
              '';
            };
          };
        };
      };

      # ---------------------------------------------------------------------
      # Rebuild hook (common interface: dev/lib/nixhub-hooks.nix). Only asks
      # when there's a decision:
      #   - installed and up to date -> keep them, no prompt
      #   - installed, but this rebuild would change them -> "update?"; no =
      #     rebuild the installed version (its FRC-NI-Nix source, recorded in
      #     /etc/frc-ni/fingerprint)
      #   - not installed -> "install?"
      # "Up to date" = every slow-to-build store path in the fingerprint (VM
      # discs, tool packages) is already in the running system. After a switch
      # that reinstalls the VM, `post` follows the headless install.
      # `rebuild --set frc-ni.enable=true|false` skips the question.
      # ---------------------------------------------------------------------
      nixhub.rebuildHook = forEachSystem ({ pkgs }: nixhubHooks.mkRebuildHook {
        inherit pkgs;
        name = "frc-ni";
        pre = ''
          current=$NIXHUB_CURRENT_SYSTEM
          installed_fp=""
          # /etc/nixhub/frc-fingerprint: systems from before the dev-flake move
          for f in "$current/etc/frc-ni/fingerprint" "$current/etc/nixhub/frc-fingerprint"; do
            if [ -f "$f" ]; then installed_fp=$f; break; fi
          done
          was_installed=no
          if [ -n "$installed_fp" ] || [ -e "$current/sw/bin/frc-windows" ]; then was_installed=yes; fi
          echo "$was_installed" > "$NIXHUB_HOOK_STATE/was-installed"

          decide() { # yes|no -> choice for this build, saved as the answer after it
            choose enable "$( [ "$1" = yes ] && echo true || echo false )"
            echo "$1" > "$NIXHUB_HOOK_STATE/pending"
          }

          case "$(preset enable)" in
            true|yes) decide yes; return 0 ;;
            false|no) decide no; return 0 ;;
            "") ;;
            *) say "--set frc-ni.enable: expected true or false"; return 1 ;;
          esac

          say "checking the FRC tools..."
          wanted=$(eval_config_with '{"frc-ni":{"enable":true}}' \
            'config.environment.etc."frc-ni/fingerprint".text') ||
            { say "couldn't evaluate the FRC tools (see the error above)"; return 1; }
          wanted_paths=$(awk '$1 != "source" { print $2 }' <<<"$wanted")
          have=$(nix-store -qR "$current")
          missing=$(grep -vxF -f <(printf '%s\n' "$have") <<<"$wanted_paths" || true)

          if [ "$was_installed" = no ]; then
            default=no
            if [ -f "$NIXHUB_HOOK_STATE/answer" ]; then
              default=$(cat "$NIXHUB_HOOK_STATE/answer")
            elif [ -f "$NIXHUB_STATE_DIR/frc" ]; then # answer saved before the move
              default=$(cat "$NIXHUB_STATE_DIR/frc")
            fi
            say "the FRC tools (frc-windows VM: official Driver Station + Phoenix Tuner X) aren't installed"
            ask "install them? (several GB of ISOs; the VM installs itself headless, 30-60 min)" "$default"
            decide "$answer"
            return 0
          fi

          if [ -z "$missing" ]; then
            say "FRC tools are installed and up to date"
            decide yes
            return 0
          fi

          changes=$(grep -F -f <(printf '%s\n' "$missing") <<<"$wanted")
          say "the FRC tools have an update: $(awk '{ sub(/^pkg-/, "", $1); sub(/^vm-/, "VM ", $1); print $1 }' <<<"$changes" | paste -sd ',' | sed 's/,/, /g')"
          if grep -q '^vm-' <<<"$changes"; then
            say "  The frc-windows VM's install settings changed: updating ERASES the VM"
            say "  and reinstalls it from scratch, headless (30-60 min; rebuild waits"
            say "  for it, Ctrl-C stops waiting and the install carries on)."
          fi
          ask "update the FRC tools?" yes
          if [ "$answer" = yes ]; then
            decide yes
            return 0
          fi

          old_source=$(awk '$1 == "source" { print $2 }' "$installed_fp" 2>/dev/null || true)
          if [ "$installed_fp" = "$current/etc/frc-ni/fingerprint" ] && [ -n "$old_source" ] && [ -e "$old_source" ]; then
            say "keeping the installed FRC tools ($old_source)"
            decide yes
            rebuild_args --override-input "$NIXHUB_HOOK_INPUT/frc-ni-nix" "path:$old_source"
          else
            say "the installed FRC tools predate this setup, so they can't be kept as they are:"
            say "  rerun and update them, or pass --set frc-ni.enable=false to remove them"
            return 1
          fi
        '';
        post = ''
          [ -f "$NIXHUB_HOOK_STATE/pending" ] || return 0
          enabled=$(cat "$NIXHUB_HOOK_STATE/pending")
          mv "$NIXHUB_HOOK_STATE/pending" "$NIXHUB_HOOK_STATE/answer"
          was_installed=$(cat "$NIXHUB_HOOK_STATE/was-installed" 2>/dev/null || echo no)

          if [ "$enabled" = no ] && [ "$was_installed" = yes ]; then
            say "FRC tools removed. The frc-windows VM and its disk are kept; to delete them:"
            say "  virsh -c qemu:///system undefine frc-windows --nvram"
            say "  sudo rm /var/lib/libvirt/images/frc-windows.qcow2"
          fi
          [ "$enabled" = yes ] && [ "$NIXHUB_ACTION" = switch ] || return 0

          # The VM's define service starts frc-windows-reprovision (with
          # --no-block) when its install settings changed; follow it until the
          # VM powers itself off. Ctrl-C only stops watching.
          unit=frc-windows-reprovision.service
          state=""
          for _ in 1 2 3 4 5; do
            state=$(systemctl show -p ActiveState --value "$unit" 2>/dev/null || true)
            [ "$state" = activating ] && break
            sleep 1
          done
          [ "$state" = activating ] || return 0

          echo
          say "the frc-windows VM is being (re)installed, headless (30-60 min)."
          say "  Watching it here; Ctrl-C stops watching, the install keeps going"
          say "  (journalctl -fu $unit, or open it with frc-windows)."
          since=$(systemctl show -p ExecMainStartTimestamp --value "$unit")
          journalctl -fu "$unit" -o cat --since "$since" &
          follower=$!
          trap 'kill $follower 2>/dev/null; echo; say "stopped watching; the VM install continues in the background"; exit 0' INT
          while [ "$(systemctl show -p ActiveState --value "$unit")" = activating ]; do
            sleep 5
          done
          sleep 1
          kill $follower 2>/dev/null || true
          wait $follower 2>/dev/null || true
          trap - INT
          result=$(systemctl show -p Result --value "$unit")
          if [ "$result" != success ]; then
            say "the frc-windows VM install failed ($result); see journalctl -u $unit"
          fi
        '';
      });

      # ---------------------------------------------------------------------
      # Dev shell for working on the FRC-NI-Nix checkout. frc-ni-update runs
      # the working tree's current script (no rebuild needed after edits).
      # ---------------------------------------------------------------------
      devShells = forEachSystem ({ pkgs, ... }:
        let
          # msitools' own test suite fails in some nixpkgs revisions; the tools
          # work (same override as the project's frc-ni-update package).
          msitools = pkgs.msitools.overrideAttrs { doCheck = false; };

          # writeShellApplication (what the project packages it with) runs the
          # script under these options, so match them here.
          frc-ni-update = pkgs.writeShellScriptBin "frc-ni-update" ''
            root=$(git rev-parse --show-toplevel 2>/dev/null) || {
              echo "frc-ni-update: run this inside the FRC-NI-Nix checkout" >&2
              exit 1
            }
            exec ${pkgs.lib.getExe pkgs.bash} -o errexit -o nounset -o pipefail \
              "$root/pkgs/frc-ni-update/frc-ni-update.sh" "$@"
          '';
        in
        rec {
          frc-ni-nix = pkgs.mkShell {
            name = "FRC-NI-Nix";

            packages = [
              frc-ni-update

              # frc-ni-update's runtime dependencies.
              pkgs.p7zip
              pkgs.binutils
              pkgs.gnutar
              pkgs.jq
              pkgs.curl
              msitools

              # Poking at NI installers / ISOs by hand, and tools/fake-robot.py.
              pkgs.cabextract
              pkgs.python3

              pkgs.nixfmt-tree # what the project's `nix fmt` uses
              pkgs.shellcheck
            ];

            shellHook = ''
              ${shellBanner {
                title = "Welcome to the FRC-NI-Nix Development Environment";
                subtitle = "Using $(nix --version).";
              }}
              echo ""
              center "You can work on the project using:"
              center "frc-ni-update SEASON ISO_YEAR VERSION"
              center "nix build .#frc-flash-roborio2"
              center "nix flake check"
              center "nix fmt"
              echo "$BAR"
            '';
          };
          default = frc-ni-nix;
        });
    };
}

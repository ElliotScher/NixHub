{
  description = "System configurations and development environments";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    # Per-model hardware profiles (e.g. Framework mainboards), imported by
    # individual hosts.
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Every input that has its own nixpkgs follows ours, so the whole system
    # is built from one package set (and the lock holds one nixpkgs).
    antigravity-cli-nix = {
      url = "github:bigFin/antigravity-cli-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    claude-code-nix = {
      url = "github:sadjow/claude-code-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    claude-desktop = {
      url = "github:aaddrick/claude-desktop-debian";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Desktop FRC tools (AdvantageScope, Choreo, ...): pinned to the 2026 season branch,
    # since upstream's default branch has moved on to 2027 prereleases.
    frc-nix = {
      url = "github:frc4451/frc-nix/season/2026";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The `wpilib` launcher for robot projects.
    wpilib-nixos = {
      url = "github:ElliotScher/WPILib-NixOS";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    globalprotect-openconnect = {
      url = "github:yuezk/GlobalProtect-openconnect";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Declarative Flatpak installs, for apps nixpkgs no longer carries (Brave).
    nix-flatpak.url = "github:gmodena/nix-flatpak/?ref=latest";
  };

  outputs = { self, nixpkgs, home-manager, ... }@inputs:
    let
      system = "x86_64-linux";
      lib = nixpkgs.lib;
      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
        # CVE-2026-111497 (nixpkgs#590447). Pinned to the exact version so a
        # newer CLion isn't silently permitted; drop once a fixed one lands.
        config.permittedInsecurePackages = [ "clion-2026.2.4.1" ];
        overlays = import ./overlays.nix;
      };

      hostNames = builtins.attrNames (
        lib.filterAttrs (_name: type: type == "directory") (builtins.readDir ./hosts)
      );

      # `choices` (what the dev flakes' rebuild hooks chose) and `extraModules`
      # (their `nixosModules.nixhub`) come from the flake `rebuild` generates
      # (scripts/rebuild-hooks-lib.sh), which builds the host through
      # lib.nixosConfigurationsWith below. A plain `nixos-rebuild --flake .`
      # gets neither.
      mkHost = { choices ? { }, extraModules ? [ ] }: name:
        let
          hostUsers = import ./hosts/${name}/users.nix;
          hostUserHome = user: ./hosts/${name}/home/${user}.nix;
        in
        lib.nixosSystem {
          inherit system pkgs;
          specialArgs = {
            inherit inputs choices;
          };
          modules = [
            ./common/configuration.nix
            { networking.hostName = name; }
            ./hosts/${name}/configuration.nix
            ./hosts/${name}/hardware-configuration.nix
            home-manager.nixosModules.home-manager
            inputs.nix-flatpak.nixosModules.nix-flatpak
            {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.backupFileExtension = "backup";
              home-manager.extraSpecialArgs = { inherit inputs; };
              home-manager.users = lib.genAttrs hostUsers (user: {
                imports = [ ./users/${user}/home.nix ]
                  ++ lib.optional (builtins.pathExists (hostUserHome user)) (hostUserHome user);
              });
            }
          ] ++ map (user: ./users/${user}/account.nix) hostUsers
            ++ extraModules;
        };
    in
    {
      nixosConfigurations = lib.genAttrs hostNames (mkHost { });

      lib.nixosConfigurationsWith = args: lib.genAttrs hostNames (mkHost args);

      packages.${system} = {
        bootstrap = pkgs.writeShellApplication {
          name = "bootstrap";
          runtimeInputs = [ pkgs.git pkgs.gh pkgs.nixos-install-tools ];
          text = builtins.readFile ./bootstrap.sh;
        };

        # `nixos-rebuild switch` for this machine, preceded by locating every
        # dev project in users/elliotscher/dev-projects.nix (fails before
        # switching if one is missing or duplicated). See scripts/rebuild.sh.
        rebuild = pkgs.writeShellApplication {
          name = "rebuild";
          runtimeInputs = [ pkgs.git pkgs.jq pkgs.gawk pkgs.findutils pkgs.coreutils ];
          text = ''
            NIXHUB_DEV_PROJECTS_LIB=${./scripts/dev-projects-lib.sh}
            NIXHUB_REBUILD_HOOKS_LIB=${./scripts/rebuild-hooks-lib.sh}
          '' + builtins.readFile ./scripts/rebuild.sh;
        };
      };

      apps.${system} = {
        bootstrap = {
          type = "app";
          program = "${self.packages.${system}.bootstrap}/bin/bootstrap";
          meta.description = "Set up a new machine: clone NixHub, assign the next hostname, generate hardware config, and scaffold the host";
        };
        rebuild = {
          type = "app";
          program = "${self.packages.${system}.rebuild}/bin/rebuild";
          meta.description = "Locate every dev project, then nixos-rebuild switch this machine";
        };
        default = self.apps.${system}.bootstrap;
      };

      checks.${system} =
        # Full system closure for every host - catches build failures that
        # plain evaluation won't (e.g. a package that fails to build).
        (lib.listToAttrs (
          map (
            name:
            lib.nameValuePair "system-${name}" self.nixosConfigurations.${name}.config.system.build.toplevel
          ) hostNames
        ))
        // {
          # Pure, sandboxable test of bootstrap.sh's hostname-picking logic.
          pick-hostname-logic = pkgs.runCommand "pick-hostname-tests" { } ''
            cp ${./scripts/pick-hostname.sh} pick-hostname.sh
            cp ${./scripts/test-pick-hostname.sh} test-pick-hostname.sh
            ${pkgs.bash}/bin/bash test-pick-hostname.sh
            touch $out
          '';

          # Pure, sandboxable test of the dev-project matching and .envrc
          # writing shared by rebuild.sh and home.nix's nixhubEnvrcs step.
          dev-projects-logic = pkgs.runCommand "dev-projects-tests" {
            nativeBuildInputs = [ pkgs.git pkgs.jq pkgs.gawk ];
          } ''
            cp ${./scripts/dev-projects-lib.sh} dev-projects-lib.sh
            cp ${./scripts/test-dev-projects.sh} test-dev-projects.sh
            ${pkgs.bash}/bin/bash test-dev-projects.sh
            touch $out
          '';

          # Pure, sandboxable test of the generic rebuild hooks (rebuild-hooks-lib.sh)
          # against a real hook built from the common interface (dev/lib/nixhub-hooks.nix).
          rebuild-hooks-logic =
            let
              hook = (import ./dev/lib/nixhub-hooks.nix).mkRebuildHook {
                inherit pkgs;
                name = "test-hook";
                pre = ''
                  choose enable true
                  choose opts '{"x": 1}'
                  rebuild_args --override-input "$NIXHUB_HOOK_INPUT/x" "path:/a b"
                  preset mode > "$NIXHUB_HOOK_STATE/preset"
                  echo "$NIXHUB_HOOK_INPUT" > "$NIXHUB_HOOK_STATE/input"
                  echo "$NIXHUB_PROJECT_DIR" > "$NIXHUB_HOOK_STATE/project"
                  read -r line || true
                  echo "$line" > "$NIXHUB_HOOK_STATE/stdin"
                  ask "really?" no
                  echo "$answer" > "$NIXHUB_HOOK_STATE/asked"
                '';
                post = ''touch "$NIXHUB_HOOK_STATE/post"'';
              };
            in
            pkgs.runCommand "rebuild-hooks-tests" {
              nativeBuildInputs = [ pkgs.jq pkgs.gawk ];
            } ''
              cp ${./scripts/rebuild-hooks-lib.sh} rebuild-hooks-lib.sh
              cp ${./scripts/test-rebuild-hooks.sh} test-rebuild-hooks.sh
              HOOK_UNDER_TEST=${hook}/bin/nixhub-hook-test-hook ${pkgs.bash}/bin/bash test-rebuild-hooks.sh
              touch $out
            '';

          # NixOS VM smoke test of the shared config (common/ + home-manager),
          # independent of any single host's real hardware.
          vm-smoke-test = import ./tests/vm-test.nix { inherit pkgs inputs home-manager; };
        };
    };
}

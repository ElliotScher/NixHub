{ config, pkgs, lib, inputs, ... }:

{
  # ---------------------------
  # Nix settings
  # ---------------------------
  nix.settings.experimental-features = lib.mkDefault [ "nix-command" "flakes" ];
  nix.settings.auto-optimise-store = lib.mkDefault true;

  # Trust elliotscher (and root) to supply extra-substituters /
  # extra-trusted-public-keys via a flake's `nixConfig` (e.g. project flakes
  # pulling from ros.cachix.org) without an interactive per-shell prompt, and
  # without Nix silently ignoring the setting because the invoking user is
  # untrusted.
  #
  # mkForce, not mkDefault: upstream's own nix.nix module sets this list via
  # a plain (priority-100) assignment, which already beats mkDefault
  # (priority 1000) outright - a plain assignment here would only get merged
  # in via list concatenation, not reliably override it.
  nix.settings.trusted-users = lib.mkForce [ "root" "elliotscher" ];

  # NOTE: allowUnfree is set when pkgs is constructed in flake.nix, not here -
  # setting nixpkgs.config/overlays as a module option is deprecated once
  # home-manager.useGlobalPkgs is enabled.

  # Enable nix-ld to run pre-compiled Gradle/wpilib binaries dynamically.
  # libraries: mesa + libglvnd cover OpenGL/GLX for WPILib's halsim_gui
  # extension (the sim GUI) - without them GLFW fails with
  # "GLX: Failed to load GLX" since the default nix-ld library set doesn't
  # include the graphics stack. The X11 client libs are the ones GLFW's X11
  # backend dlopen()s itself; Java sims get libX11 from the JVM, but a C++
  # robot program loads nothing X11, so without them GLFW fails with
  # "X11: Failed to load Xlib". The Gradle init script in
  # users/elliotscher/home.nix links all of these next to the sim binary.
  programs.nix-ld.enable = lib.mkDefault true;
  programs.nix-ld.libraries = lib.mkOverride 100 [
    pkgs.mesa
    pkgs.libglvnd
    pkgs.libx11
    pkgs.libxcursor
    pkgs.libxext
    pkgs.libxi
    pkgs.libxinerama
    pkgs.libxrandr
    pkgs.libxrender
    pkgs.libxxf86vm
  ];

  nix.gc = lib.mkDefault {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 7d";
  };

  # ---------------------------
  # Bootloader
  # ---------------------------
  boot.loader.grub.enable = lib.mkDefault true;
  boot.loader.grub.efiSupport = lib.mkDefault true;
  boot.loader.grub.device = lib.mkDefault "nodev";
  boot.loader.grub.useOSProber = lib.mkDefault true;
  boot.loader.grub.theme = lib.mkDefault (pkgs.callPackage ./grub-theme-mr-robot.nix { });
  boot.loader.grub.gfxmodeEfi = lib.mkDefault "1920x1080";
  boot.loader.grub.gfxmodeBios = lib.mkDefault "1920x1080";
  boot.loader.efi.canTouchEfiVariables = lib.mkDefault true;

  # ---------------------------
  # Networking
  # ---------------------------
  networking.networkmanager.enable = lib.mkDefault true;

  # ---------------------------
  # Time / Locale
  # ---------------------------
  time.timeZone = lib.mkDefault "America/New_York";
  i18n.defaultLocale = lib.mkDefault "en_US.UTF-8";

  # ---------------------------
  # GNOME Desktop
  # ---------------------------
  services.xserver.enable = lib.mkDefault true;

  services.displayManager.gdm.enable = lib.mkDefault true;
  services.desktopManager.gnome.enable = lib.mkDefault true;
  services.gnome.core-apps.enable = lib.mkDefault true;

  programs.dconf.enable = lib.mkDefault true;

  # GNOME Shell can silently reset org/gnome/shell/enabled-extensions back to
  # empty on its own (observed after a shell version upgrade triggered its
  # "welcome" flow), clobbering whatever home-manager's dconf activation had
  # written. A locked system dconf database always wins over the user db, so
  # this makes the setting stick no matter what GNOME (or the Extensions app)
  # later writes. Keep this list in sync with the
  # dconf.settings."org/gnome/shell".enabled-extensions list in
  # ../users/elliotscher/home.nix.
  #
  # Deliberately NOT wrapped in mkDefault, unlike almost everything else in
  # this file: nixpkgs' programs/virt-manager.nix module (enabled on atta via
  # programs.virt-manager.enable) sets this exact same option - a plain list,
  # at normal priority - to lock its own org/virt-manager/virt-manager/
  # connections database. NixOS only concatenates multiple definitions of a
  # listOf option when they share the same priority; a lower-priority
  # (mkDefault) list here would lose outright to virt-manager's and be
  # dropped entirely, not merged - which is exactly what was happening
  # (confirmed via `nix eval ...#nixosConfigurations.atta.config.programs.
  # dconf.profiles.user.databases`: only virt-manager's entry ever showed up,
  # silently discarding every change made here). Matching its normal
  # priority lets both databases coexist in the final concatenated list.
  programs.dconf.profiles.user.databases = [
    {
      settings."org/gnome/shell".enabled-extensions = [
        "dash-to-panel@jderose9.github.com"
        "appindicatorsupport@rgcjonas.gmail.com"
        "gsconnect@andyholmes.github.io"
        "unlockDialogBackground@sun.wxg@gmail.com"
      ];
      locks = [ "/org/gnome/shell/enabled-extensions" ];
    }
  ];

  # ---------------------------
  # Keyboard layout
  # ---------------------------
  services.xserver.xkb = lib.mkDefault {
    layout = "us";
    variant = "";
  };

  # ---------------------------
  # Audio (PipeWire)
  # ---------------------------
  security.rtkit.enable = lib.mkDefault true;

  services.pipewire = lib.mkDefault {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
    wireplumber.enable = true;
  };

  # ---------------------------
  # Printing
  # ---------------------------
  services.printing.enable = lib.mkDefault true;

  # ---------------------------
  # mDNS (WPILib NetworkTables announces itself via Avahi)
  # ---------------------------
  services.avahi = {
    enable = lib.mkDefault true;
    publish = {
      enable = lib.mkDefault true;
      userServices = lib.mkDefault true;
    };
  };

  # ---------------------------
  # Xbox controllers (FRC sim driver input)
  # ---------------------------
  # xone is the out-of-tree GIP (Xbox One/Series protocol) driver. The
  # in-kernel xpad driver doesn't complete the GIP handshake with
  # Xbox-licensed third-party pads like the GameSir G7 SE (3537:10a0): the
  # controller fails to configure ("can't set config #1, error -71"), then
  # re-enumerates in a fallback generic-HID mode (3537:1082) with its LED
  # off and a non-standard button/axis layout. xone also handles the
  # wireless dongle and the controller's headset jack.
  hardware.xone.enable = lib.mkDefault true;

  # The G7 SE's Xbox-mode firmware also chokes on Linux's 9-byte initial
  # config-descriptor read ("config index 0 descriptor too short (expected
  # 80, got 73)") before any driver even sees it. Quirk flag "r"
  # (USB_QUIRK_WINDOWS_CONFIG_REQ_SIZE, upstream in 7.2, backported to
  # 6.18.x) makes usbcore ask for 255 bytes like Windows does instead.
  # NOTE: a plain list, not mkDefault, so hosts can append their own params.
  boot.kernelParams = [ "usbcore.quirks=3537:10a0:r" ];

  # ---------------------------
  # Firmware updates
  # ---------------------------
  services.fwupd.enable = lib.mkDefault true;

  # ---------------------------
  # Fingerprint Sensor
  # ---------------------------
  services.fprintd.enable = lib.mkDefault true;

  # ---------------------------
  # System packages
  # ---------------------------
  # NOTE: not wrapped in mkDefault - this is a list, so hosts can add to it
  # with a plain `environment.systemPackages = with pkgs; [ ... ];` of their
  # own, which concatenates rather than conflicts.
  environment.systemPackages = with pkgs; [
    gnome-tweaks
    gnome-extension-manager
    fprintd
  ];

  # ---------------------------
  # Shell Aliases (System-wide)
  # ---------------------------
  # NOTE: assigned per-key rather than as one mkDefault-wrapped blob - NixOS
  # provides its own baseline environment.shellAliases definition, and a
  # blob assignment loses to it wholesale (dropping every key, not just
  # overlapping ones). Per-key assignment only competes on the exact same
  # key, so it doesn't get excluded like that.
  environment.shellAliases.grep = lib.mkDefault "grep --color=auto";
  environment.shellAliases.fgrep = lib.mkDefault "fgrep --color=auto";
  environment.shellAliases.egrep = lib.mkDefault "egrep --color=auto";
  environment.shellAliases.gs = lib.mkDefault "git status";
  environment.shellAliases.gp = lib.mkDefault "git pull";
  environment.shellAliases.gco = lib.mkDefault "git checkout";
  environment.shellAliases.gb = lib.mkDefault "git branch";
  environment.shellAliases.fuck = lib.mkDefault "echo \"Fuck This Shit, Rebooting\" && sudo reboot now";
  environment.shellAliases.fuckoff = lib.mkDefault "echo \"Fuck This Shit, I'm Out\" && sudo shutdown now";
  # The everyday way to apply NixHub: locates every dev project first (see
  # scripts/rebuild.sh), then runs `sudo nixos-rebuild switch` for this host.
  # Runs whichever checkout the last rebuild recorded, so it keeps working
  # after NixHub moves (once `nix run <new path>#rebuild` has been run).
  # Extra args pass through, e.g. `rebuild boot`, `rebuild --show-trace`.
  environment.shellAliases.rebuild = lib.mkDefault ''nix run "$(cat ~/.local/state/nixhub/root 2>/dev/null || echo ~/Documents/NixHub)#rebuild" --'';

  # Catches a habitual `nixos-rebuild switch` typed straight into a shell,
  # which would skip the dev project check above. `command nixos-rebuild ...`
  # (or `sudo nixos-rebuild ...`, which never sees shell functions) still
  # works when bypassing it is actually intended.
  programs.bash.interactiveShellInit = ''
    nixos-rebuild() {
      local arg
      for arg in "$@"; do
        case $arg in
          switch|boot|test)
            echo "nixos-rebuild: use 'rebuild' instead - it re-checks your dev projects first." >&2
            echo "               To skip that on purpose: command nixos-rebuild $*" >&2
            return 1
            ;;
        esac
      done
      command nixos-rebuild "$@"
    }

    # direnv's shell hook, so every interactive bash (GNOME Console, the VS
    # Code and JetBrains integrated terminals, ...) loads a project's .envrc
    # on cd. home-manager's programs.direnv only installs this hook into a
    # home-manager-managed ~/.bashrc (programs.bash.enable), which this
    # config doesn't use - without this line direnv never ran in a shell.
    eval "$(${pkgs.direnv}/bin/direnv hook bash)"
  '';

  # One alias per development flake under dev/ (e.g. `WPI-RBE-4540` runs
  # `nix develop /home/elliotscher/Documents/NixHub/dev/WPI/WPI-RBE-4540`),
  # discovered by recursing dev/ for flake.nix files rather than hand-listed
  # here - a new dev/ flake gets its alias automatically on the next
  # `nixos-rebuild switch`. See lib/dev-flake-aliases.nix.
  #
  # Each alias is its own single-key module in `imports`, not one
  # `environment.shellAliases = { ... }` blob, to match the per-key
  # mkDefault pattern above exactly (see the NOTE at the top of this
  # section) - `imports` merges every module's config the same way separate
  # top-level assignments would.
  imports = lib.mapAttrsToList
    (name: value: { environment.shellAliases.${name} = lib.mkDefault value; })
    (import ../lib/dev-flake-aliases.nix {
      inherit lib;
      devDir = ../dev;
      devRoot = "/home/elliotscher/Documents/NixHub/dev";
    });

  # ---------------------------
  # System version
  # ---------------------------
  system.stateVersion = lib.mkDefault "26.05";
}

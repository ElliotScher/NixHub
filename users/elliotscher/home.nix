{ config, pkgs, lib, inputs, ... }:

let
  # Google Messages (messages.google.com/web) is the only client that
  # actually surfaces RCS alongside SMS/MMS, since RCS is proprietary to
  # Google's Jibe backend and isn't exposed through KDE Connect/GSConnect's
  # SMS plugin (which only reads the phone's local SMS/MMS content
  # provider). There's no native Linux client for it, so this wraps Chrome
  # in --app mode against the site instead - same mechanism as manually
  # clicking "Install page as app" in Chrome's UI, just declared here so it
  # survives a rebuild. A dedicated --user-data-dir keeps its paired
  # session/cookies isolated from the main Chrome profile.
  googleMessagesIcon = pkgs.fetchurl {
    url = "https://ssl.gstatic.com/android-messages-web/images/2022.3/1x/messages_2022_round_512dp.png";
    sha256 = "sha256-sB4HWGCksWFkTUzWHcFfioqepcRfILCbZcC/TOmHRU0=";
  };

  # karere (see account.nix) ships its own koru-spiral app icon rather than
  # the real WhatsApp logo, deliberately avoiding Meta's trademark. The
  # xdg.desktopEntries override below swaps in the actual logo for taskbar/
  # app-grid consistency with the other messaging apps.
  whatsappIcon = pkgs.fetchurl {
    url = "https://upload.wikimedia.org/wikipedia/commons/6/6b/WhatsApp.svg";
    sha256 = "sha256-3WpNssOUyhGqirCHNp8vUKEub4dOSdt7HVYJ0Kj7KMo=";
  };


  defaultVscodeExtensions = [
    pkgs.vscode-extensions.github.vscode-pull-request-github
    # Loads a project's .envrc (see devProjects below) into the extension
    # host, terminals, tasks and debuggers, so language tooling runs inside
    # that project's devshell without launching `code` from `nix develop`.
    pkgs.vscode-extensions.mkhl.direnv
  ];

  # better_direnv (JetBrains Marketplace plugin 19275); see home.file below.
  # 1.4.2 declares since-build 261 with no upper bound.
  betterDirenvPlugin = pkgs.fetchzip {
    url = "https://plugins.jetbrains.com/files/19275/1139989/better_direnv-1.4.2.zip";
    hash = "sha256-Use9CLSKRhn5LqcBrMOUgrsTsa0qH86QI4GBGssM0kI=";
  };

  # cmake/ctest/cpack for CLion's toolchain setting. better_direnv has no CLion
  # support, and a CLion started from the desktop has no compiler on PATH, so
  # these run the real tool inside the devshell of whichever project they're
  # called for (its .envrc, found upwards from the source directory).
  # Outside such a project (e.g. CLion's version probe) they're plain cmake.
  clionCmake = pkgs.symlinkJoin {
    name = "clion-cmake";
    paths = map
      (tool: pkgs.writeShellScriptBin tool ''
        # A build directory may be outside the project; its cache says where
        # the source is.
        source_of() {
          ${pkgs.gnused}/bin/sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$1/CMakeCache.txt" 2>/dev/null
        }
        dir= prev=
        for arg in "$@"; do
          case $prev in
            -S) dir=$arg ;;
            -B|--build|--test-dir) dir=$(source_of "$arg") ;;
            *)
              case $arg in
                -S?*) dir=''${arg:2} ;;
                -B?*) dir=$(source_of "''${arg:2}") ;;
                --test-dir=*) dir=$(source_of "''${arg#*=}") ;;
              esac ;;
          esac
          if [ -d "$dir" ]; then break; fi
          prev=$arg
        done
        if [ ! -d "$dir" ]; then dir=$(source_of .); fi
        if [ ! -d "$dir" ]; then dir=$PWD; fi
        # CLion's own wrapper (account.nix) sets this for its bundled tools; it
        # outranks RUNPATH and breaks programs built with a newer gcc.
        unset LD_LIBRARY_PATH
        # Fallback only: the devshell's own cmake comes first on PATH.
        export PATH="$PATH:${pkgs.cmake}/bin"
        exec ${lib.getExe config.programs.direnv.package} exec "$dir" ${tool} "$@"
      '')
      [ "cmake" "ctest" "cpack" ];
  };

  # Desktop/lock-screen wallpapers, unpacked from the repo's zip at build time.
  # dconf points straight at these store paths, and ~/Pictures/Backgrounds is
  # a read-only link to the same directory for browsing - add a wallpaper by
  # adding it to the zip.
  backgrounds = pkgs.runCommand "backgrounds" { nativeBuildInputs = [ pkgs.unzip ]; } ''
    unzip -q ${../common/Backgrounds.zip}
    # The zip carries group-writable modes, which Nix rejects in the store.
    chmod -R go-w Backgrounds
    mv Backgrounds "$out"
  '';
  background = name: "file://${backgrounds}/${name}";

  # settings.json of every VS Code profile declared below (the default one
  # lives directly in User/), for the activation steps that make them writable.
  vscodeSettingsFiles = map
    (profile:
      ''"$HOME/.config/Code/User/${lib.optionalString (profile != "default") "profiles/${profile}/"}settings.json"'')
    (lib.attrNames config.programs.vscode.profiles);

  devProjects = import ./dev-projects.nix;
  devProjectsManifest = builtins.toJSON devProjects;

  defaultVscodeUserSettings = {
    "window.autoDetectColorScheme" = true;
    "workbench.preferredDarkColorTheme" = "Dark Modern";
    "workbench.preferredLightColorTheme" = "Default Light Modern";
    "editor.hover.enabled" = true;
    "editor.hover.delay" = 500;
    # Suppress the "Welcome"/"Get Started" tab that otherwise opens on every
    # new window, and stop extensions (e.g. an update to vscode-java-pack)
    # from popping their own walkthrough open unprompted.
    "workbench.startupEditor" = "none";
    "workbench.tips.enabled" = false;
    "workbench.welcomePage.walkthroughs.openOnInstall" = false;
    "extensions.ignoreRecommendations" = true;
    # `code` started from a `nix develop` shell inherits that shell's
    # SHELL, which is stdenv.shell - nixpkgs's
    # minimal, non-interactive bash (no readline), not bashInteractive. VS
    # Code inherits that env var and uses it to spawn integrated terminals,
    # so without this override, terminals there get a bash build
    # that never strips "\[" "\]" PS1 markers before printing, leaving them
    # visible in the prompt. Pinning the terminal profile to the system's
    # real interactive bash sidesteps whatever $SHELL the launching process
    # happened to inherit.
    "terminal.integrated.profiles.linux" = {
      bash = {
        path = "${pkgs.bashInteractive}/bin/bash";
      };
    };
    "terminal.integrated.defaultProfile.linux" = "bash";
  };
in
{
  programs.direnv = lib.mkDefault {
    enable = true;
    nix-direnv.enable = true;
    # (hide_env_diff is set in `imports` below, not here - see there.)
    # `use nixhub <dir under dev/>[#shell]` - what the generated project
    # .envrc files call. NixHub's location is read at load time from the
    # state file `rebuild` records (never baked in here), so moving the
    # checkout only takes one `nix run <new path>#rebuild`.
    # NIXHUB_DIRENV is deliberately not exported: it's only visible to the
    # devshell's shellHook running in this same shell, which uses it to stay
    # quiet (see dev/lib/shell-banner.nix).
    stdlib = ''
      use_nixhub() {
        local root ref=$1 dir=''${1%%#*}
        root=$(cat "$HOME/.local/state/nixhub/root" 2>/dev/null) || {
          log_error "NixHub's location is unknown - run: nix run <path to NixHub>#rebuild"
          return 1
        }
        if [[ ! -f $root/dev/$dir/flake.nix ]]; then
          log_error "NixHub devshell '$dir' not found under $root/dev (renamed? update users/elliotscher/dev-projects.nix)"
          return 1
        fi
        watch_file "$HOME/.local/state/nixhub/root"
        NIXHUB_DIRENV=1
        use flake "$root/dev/$ref"
        unset NIXHUB_DIRENV
      }
    '';
  };

  # JetBrains counterpart of mkhl.direnv: better_direnv applies a project's
  # .envrc to its run configurations - not CLion's CMake ones, which clionCmake
  # above covers (tick "Enable direnv" per run config, or
  # once in the run configuration templates). Linked into each IDE's user
  # plugin directory rather than baked in with jetbrains.plugins.addPlugins,
  # which would copy and re-patch every multi-GB IDE locally on each nixpkgs
  # bump. The directory name is derived from the installed IDE's version, so
  # this follows 2026.2 -> 2026.3 on its own. Pinned and read-only, so the
  # IDE's own "update plugin" prompt can't apply - bump the URL/hash instead.
  #
  # One single-key module per IDE in `imports` (same pattern as the dev
  # flake aliases in common/configuration.nix): a computed key can't be
  # written as `home.file."..."` here, and a whole `home.file = { ... }`
  # would clash with the per-key home.file assignments further down.
  imports = [ inputs.wpilib-nixos.homeModules.default ] ++ map
    (ide: {
      home.file.".local/share/JetBrains/${ide.dir}${lib.versions.majorMinor ide.pkg.version}/better_direnv".source =
        betterDirenvPlugin;
    })
    [
      { dir = "IntelliJIdea"; pkg = pkgs.intellij-idea; }
      { dir = "PyCharm"; pkg = pkgs.pycharm; }
      { dir = "CLion"; pkg = pkgs.clion; }
      { dir = "WebStorm"; pkg = pkgs.webstorm; }
    ]
    ++ [
      {
        # Devshells export ~80 variables; without this every `cd` into a
        # project prints them all as one giant "direnv: export +AR ..." line.
        # Kept out of the mkDefault-wrapped programs.direnv above: home-
        # manager's own direnv module defines programs.direnv.config at
        # normal priority (for its `silent` option), and that definition
        # silently outranks a mkDefault one wholesale.
        programs.direnv.config.global.hide_env_diff = true;
      }
    ];

  # Read by `rebuild` (evaluated from the configuration about to be built)
  # and by the activation step below.
  xdg.configFile."nixhub/dev-projects.json".text = devProjectsManifest;

  # Writes each dev project's .envrc at the location `rebuild` just found it
  # (see scripts/dev-projects-lib.sh's write_envrcs for the details), then
  # `direnv allow`s exactly those files - nothing else under ~/Documents gets
  # auto-trusted, so a freshly cloned repo's own .envrc still asks first.
  home.activation.nixhubEnvrcs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    PATH="${lib.makeBinPath [ pkgs.git pkgs.jq pkgs.gawk pkgs.findutils pkgs.coreutils ]}:$PATH"
    source ${../../scripts/dev-projects-lib.sh}
    run write_envrcs ${pkgs.writeText "dev-projects.json" devProjectsManifest} ${config.programs.direnv.package}/bin/direnv
  '';

  # NOTE: allowUnfree is set when pkgs is constructed in flake.nix, not here -
  # setting nixpkgs.config/overlays as a module option is deprecated once
  # home-manager.useGlobalPkgs is enabled.

  home.stateVersion = lib.mkDefault "26.05";

  # NOTE: assigned per-key rather than as a blob - home-manager provides its
  # own baseline home.sessionVariables definition, and a blob assignment
  # loses to it wholesale. See the equivalent note in common/configuration.nix.
  home.sessionVariables.SAL_USE_VCLPLUGIN = lib.mkDefault "kf5";

  gtk = lib.mkDefault {
    enable = true;
    theme = {
      name = "Adwaita-dark";
      package = pkgs.gnome-themes-extra;
    };
    gtk3.extraConfig = {
      gtk-application-prefer-dark-theme = 1;
    };
    gtk4.extraConfig = {
      gtk-application-prefer-dark-theme = 1;
    };
  };

  qt = lib.mkDefault {
    enable = true;
    platformTheme.name = "adwaita";
    style.name = "adwaita-dark";
  };

  programs.vscode = lib.mkDefault {
    enable = true;
    profiles.default = {
      extensions = defaultVscodeExtensions;
      # Extensions here are declaratively pinned via nixpkgs and read-only,
      # so VSCode's own update prompts can't be acted on anyway - bump
      # nixpkgs and rebuild to get newer versions instead.
      enableExtensionUpdateCheck = false;
      userSettings = defaultVscodeUserSettings;
    };
  };

  # The FRC launchers used to be named VS Code profiles, which made
  # ~/.vscode/extensions one combined store link that activation unfolded into
  # real files. Clear what that left behind, as it would collide with the
  # per-extension links home-manager makes now. Anything installed from within
  # VS Code stays (its directories carry a version, unlike these).
  home.activation.removeUnfoldedVscodeExtensions = lib.hm.dag.entryBefore [ "checkLinkTargets" ] ''
    extDir="$HOME/.vscode/extensions"
    if [ -d "$extDir" ] && [ ! -L "$extDir" ]; then
      run find "$extDir" -mindepth 1 -maxdepth 1 -type l \
        -lname '/nix/store/*-vscode-extensions/share/vscode/extensions/*' -delete
      run rm -rf "$extDir.backup"
      if [ ! -L "$extDir/vscjava.vscode-java-debug" ]; then
        run rm -rf "$extDir/vscjava.vscode-java-debug"
      fi
    fi
  '';

  # Any robot project with any WPILib 2026+ version
  # (github:ElliotScher/WPILib-NixOS). Its Gradle and simulator fixes stay
  # inside the environments it starts.
  programs.wpilib = {
    enable = true;
    icon = "nixos-colors";
    inherit (devProjects) searchRoot;
    vscodeSettings = defaultVscodeUserSettings;
  };

  # ---------------------------
  # Default Applications
  # ---------------------------
  # Brave is the default browser. It's the Flathub build (see account.nix),
  # whose desktop ID is com.brave.Browser.desktop - not the old nixpkgs
  # brave-browser.desktop, which no longer exists and left GNOME falling
  # back to Epiphany.
  #
  # This makes ~/.config/mimeapps.list a read-only store symlink, so any
  # "set as default" from an app or GNOME Settings won't stick; change
  # defaults here instead. The non-browser handlers below were previously
  # registered imperatively by their apps and are kept so they keep working.
  xdg.mimeApps = {
    enable = lib.mkDefault true;
    defaultApplications = lib.mkDefault (
      lib.genAttrs [
        "text/html"
        "application/xhtml+xml"
        "x-scheme-handler/http"
        "x-scheme-handler/https"
        "x-scheme-handler/about"
        "x-scheme-handler/unknown"
        "x-scheme-handler/mailto"
      ] (_: "com.brave.Browser.desktop")
      // {
        "x-scheme-handler/claude-cli" = "claude-code-url-handler.desktop";
        "x-scheme-handler/jetbrains" = "jetbrainsd.desktop";
        "x-scheme-handler/slack" = "slack.desktop";
      }
    );
  };
  # Replace the old imperatively-written mimeapps.list rather than backing it
  # up - a leftover mimeapps.list.backup would wedge the next switch.
  xdg.configFile."mimeapps.list".force = true;

  # ---------------------------
  # GNOME Settings
  # ---------------------------
  dconf.enable = lib.mkDefault true;
  # NOTE: mkDefault is applied per dconf path (not to the whole dconf.settings
  # blob) - a blob assignment risks being excluded wholesale if anything else
  # ever defines dconf.settings. See the equivalent note further up for
  # environment.shellAliases.
  dconf.settings = {
    "org/gnome/shell" = lib.mkDefault {
      # enabled-extensions is deliberately not set here - it's locked via
      # programs.dconf.profiles.user in common/configuration.nix instead, and
      # home-manager's own dconf activation would fail outright ("attempted
      # to modify one or more non-writable keys") if it tried to write a
      # locked key too.

      disable-user-extensions = false;

      favorite-apps = [
        "com.brave.Browser.desktop"
        "google-chrome.desktop"
        "org.gnome.Console.desktop"
        "org.gnome.Nautilus.desktop"
        "google-messages.desktop"
        "slack.desktop"
        "io.github.tobagin.karere.desktop"
        "discord.desktop"
        "spotify.desktop"
        "code.desktop"
        "wpilib.desktop"
        # FIRST Driver Station (2027 on), from programs.wpilib like the tools below.
        "wpilib-driverstation.desktop"
        # FRC Windows VM (NI Driver Station); only installed when `rebuild`
        # includes the FRC tools, and GNOME skips the pin when it's absent.
        "frc-windows.desktop"
        # WPILib tools: app entries from programs.wpilib, which ask for the version.
        "wpilib-advantagescope.desktop"
        "wpilib-elastic.desktop"
        "choreo.desktop"
        "pathplanner.desktop"
        "clion.desktop"
        "intellij-idea.desktop"
        "pycharm.desktop"
        "webstorm.desktop"
        "jetbrains-toolbox.desktop"
        # Flathub install from account.nix (nix-flatpak).
        "com.bambulab.BambuStudio.desktop"
        "org.zotero.Zotero.desktop"
        "com.anthropic.Claude.desktop"
        "org.gnome.Settings.desktop"
        "nixos-manual.desktop"
      ];
    };

    "org/gnome/desktop/interface" = lib.mkDefault {
      color-scheme = "prefer-dark";
      accent-color = "green";

      enable-hot-corners = true;

      clock-show-weekday = true;
      clock-show-date = true;
      clock-show-seconds = false;

      show-battery-percentage = true;

      cursor-theme = "Adwaita";
      cursor-size = 24;

      gtk-theme = "Adwaita-dark";
      icon-theme = "Adwaita";
    };

    "org/gnome/desktop/background" = lib.mkDefault {
      picture-uri = background "farewelltolorien.jpg";
      picture-uri-dark = background "lothlorien3.jpg";

      picture-options = "zoom";
    };

    # picture-uri/picture-options/primary-color/secondary-color are
    # deliberately not set here: GNOME Shell's current UnlockDialog no longer
    # renders a background from this schema at all (confirmed empirically -
    # it stays black regardless of this key, even across a full
    # logout/login), and the Settings app no longer exposes a picture
    # chooser for Screen Lock either. The actual lock-screen background is
    # now supplied by the unlockDialogBackground extension below, via its
    # own schema.
    "org/gnome/desktop/screensaver" = lib.mkDefault {
      lock-enabled = true;
      lock-delay = lib.hm.gvariant.mkUint32 0;
    };

    "org/gnome/shell/extensions/unlock-dialog-background" = lib.mkDefault {
      switch = true;

      picture-uri = background "pascal-debrunner-d7Bvh_2cFnA-unsplash.jpg";
      picture-uri-dark = background "pascal-debrunner-d7Bvh_2cFnA-unsplash.jpg";

      picture-options = "zoom";
    };

    "org/gnome/desktop/session" = lib.mkDefault {
      idle-delay = lib.hm.gvariant.mkUint32 300;
    };

    "org/gnome/settings-daemon/plugins/power" = lib.mkDefault {
      sleep-inactive-ac-type = "suspend";
      sleep-inactive-ac-timeout = 3600;

      sleep-inactive-battery-type = "suspend";
      sleep-inactive-battery-timeout = 1800;
    };

    "org/gnome/nautilus/preferences" = lib.mkDefault {
      default-folder-viewer = "icon-view";
      show-hidden-files = true;
      show-delete-permanently = true;
      recursive-search = "always";
    };

    "org/gnome/nautilus/icon-view" = lib.mkDefault {
      default-zoom-level = "standard";
    };

    "org/gnome/desktop/wm/preferences" = lib.mkDefault {
      button-layout = "appmenu:minimize,maximize,close";
      focus-mode = "click";
      num-workspaces = 4;
    };

    # Default is `true`, which scopes a workspace to the primary monitor
    # only - windows on a secondary monitor stay fixed regardless of the
    # active workspace, so switching workspaces or changing the monitor
    # layout (plug/unplug) reshuffles window-to-workspace assignments.
    # `false` makes a workspace span every connected display as one unit.
    "org/gnome/mutter" = lib.mkDefault {
      workspaces-only-on-primary = false;
    };

    "org/gnome/desktop/peripherals/keyboard" = lib.mkDefault {
      repeat = true;
      delay = lib.hm.gvariant.mkUint32 250;
      repeat-interval = lib.hm.gvariant.mkUint32 30;
    };

    "org/gnome/desktop/peripherals/touchpad" = lib.mkDefault {
      tap-to-click = true;
      natural-scroll = true;
      two-finger-scrolling-enabled = true;
      click-method = "fingers";
    };

    # Replaced dash-to-dock with dash-to-panel (see account.nix's package
    # comment). dash-to-dock's isolate-workspaces only filters which
    # non-favorited running apps appear in the dock - favorited icons are
    # unconditionally always shown (dash.js: `newApps.push(...favorites)`
    # runs before any isolation filtering), and even their running-dot
    # indicator only gets recomputed when a window actually moves between
    # workspaces or the app's own state changes, never on a plain
    # workspace switch (confirmed against the shipped source, and matches
    # a known open upstream regression:
    # https://github.com/micheleg/dash-to-dock/issues/1685). dash-to-panel
    # doesn't have that gap: every TaskbarAppIcon (favorited or not)
    # registers its own unconditional `switch-workspace` listener
    # (appIcons.js: `_onSwitchWorkspace` -> `_displayProperIndicator`), so
    # the indicator is correctly recomputed for the current workspace on
    # every switch.
    #
    # One real behavior change: dash-to-panel has no direct equivalent of
    # dash-to-dock's autohide (always hidden, reveal on pointer-at-edge).
    # Its closest analog is intellihide (hide only while a window would
    # overlap the panel), so the panel is visible by default rather than
    # hidden until hovered.
    "org/gnome/shell/extensions/dash-to-panel" = lib.mkDefault {
      intellihide = true;

      isolate-workspaces = true;

      panel-position = "BOTTOM";

      trans-use-custom-opacity = true;
      trans-panel-opacity = 0.8;

      # Smaller panel and tighter icon spacing (dash-to-panel's defaults are
      # margin 8, padding 4) so all ~30 favorites fit on one row, even on a
      # 1680px-wide external monitor.
      panel-size = 40;
      appicon-margin = 2;
      appicon-padding = 4;

      multi-monitors = false;

      # dash-to-panel's clickAction enum nicks are uppercase, unlike
      # dash-to-dock's lowercase ones.
      click-action = "MINIMIZE";
    };
  };

  programs.git = lib.mkDefault {
    enable = true;
    # The per-project .envrc files are generated from dev-projects.nix and
    # point at this machine's NixHub, so they never belong in a project's
    # own (often shared) repo. Repos that already track an .envrc are
    # unaffected - ignore rules only apply to untracked files.
    ignores = [ ".envrc" ".direnv/" ];
    settings = {
      user = {
        name = "ElliotScher";
        email = "ecscher84@gmail.com";
      };
      init.defaultBranch = "main";
      credential = {
        helper = "!gh auth git-credential";
      };
      alias = {
        prune-branches = ''!git remote prune origin && git worktree prune && git for-each-ref --format='%(refname:short) %(upstream:track)' refs/heads | awk '$2 == "[gone]" {print $1}' | xargs -r git branch -d'';
      };
    };
  };

  xdg.desktopEntries.google-messages = lib.mkDefault {
    name = "Messages";
    genericName = "SMS/MMS/RCS Messaging";
    # --ozone-platform=x11 forces this window onto XWayland instead of
    # native Wayland. Chrome's `--app=` mode treats every launch as its own
    # installed web app and, on native Wayland, sets the window's app_id
    # from that internal web-app identity - not from --class - so GNOME
    # can never match the live window back to this .desktop file's
    # StartupWMClass, and falls back to a generic icon for the running
    # window/taskbar entry (the pinned launcher icon looks fine regardless,
    # since that's read straight from this file's Icon=, with no matching
    # involved). Under XWayland, --class sets the classic X11 WM_CLASS,
    # which GNOME's window matching handles correctly.
    exec = "${pkgs.google-chrome}/bin/google-chrome-stable --ozone-platform=x11 --app=https://messages.google.com/web/ --class=google-messages --user-data-dir=${config.home.homeDirectory}/.config/google-messages-pwa";
    icon = "${googleMessagesIcon}";
    comment = "Send and receive SMS, MMS, and RCS messages linked to your Android phone";
    categories = [ "Network" "InstantMessaging" ];
    settings = {
      StartupWMClass = "google-messages";
    };
  };

  # Overrides karere's own bundled desktop entry (same desktop-file ID) purely
  # to swap Icon= to the real WhatsApp logo - a user-level entry with a
  # matching ID takes precedence over the system one it shadows. Exec,
  # StartupWMClass and MimeType mirror karere's upstream .desktop file so
  # window matching and the whatsapp:// URL handler keep working.
  xdg.desktopEntries."io.github.tobagin.karere" = lib.mkDefault {
    name = "Karere";
    genericName = "WhatsApp Client";
    exec = "karere %U";
    icon = "${whatsappIcon}";
    comment = "Native WhatsApp Web client for Linux desktop";
    categories = [ "Network" "InstantMessaging" "Chat" ];
    mimeType = [ "x-scheme-handler/whatsapp" ];
    settings = {
      StartupWMClass = "karere";
    };
  };


  # The Driver Station's own icon instead of the WPILib one. mkForce because
  # programs.wpilib already sets it.
  xdg.desktopEntries.wpilib-driverstation.icon = lib.mkForce "${pkgs.callPackage ./driverstation-icon.nix {
    inherit (inputs) wpilib-nixos;
  }}";

  home.file."Pictures/Backgrounds".source = backgrounds;

  # A fixed path for clionToolchains (below), so settings CLion carries over
  # to its next version don't point at a store path that's been collected.
  home.file.".local/share/nixhub/clion-cmake".source = clionCmake;

  # CLion's Settings > Build, Execution, Deployment > Toolchains, with
  # clionCmake (above) as its CMake. A writable copy rather than a home.file
  # link because CLion rewrites the file itself; every rebuild resets it, so
  # add further toolchains here, not in the IDE. CLion reads it at startup.
  # Skipped until a new CLion version has made its own config directory: one
  # that already exists can stop it importing the previous version's settings
  # (which include this file, so nothing is lost meanwhile).
  home.activation.clionToolchains =
    let
      version = lib.versions.majorMinor pkgs.clion.version;
      toolchains = pkgs.writeText "clion-toolchains.xml" ''
        <application>
          <component name="CPPToolchains" version="10">
            <toolchains detectedVersion="5">
              <toolchain name="Default" toolSetKind="SYSTEM_UNIX_TOOLSET" customCMakePath="${config.home.homeDirectory}/.local/share/nixhub/clion-cmake/bin/cmake" debuggerKind="BUNDLED_GDB" />
            </toolchains>
          </component>
        </application>
      '';
    in
    lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      clionConfig="$HOME/.config/JetBrains/CLion${version}"
      if [ -d "$clionConfig" ] || ! compgen -G "$HOME/.config/JetBrains/CLion*" > /dev/null; then
        run install -Dm644 ${toolchains} "$clionConfig/options/linux/toolchains.xml"
      fi
    '';

  # makeVscodeSettingsWritable (below) intentionally turns the settings.json
  # symlink back into a writable regular file after every activation. That
  # means the *next* activation's checkLinkTargets step always finds a real
  # file in the way and tries to move it to a `.backup` sibling - which fails
  # if a `.backup` from the previous run is still there (checkLinkTargets
  # runs before writeBoundary, so makeVscodeSettingsWritable never gets a
  # chance to clean it up first). Clear those backups pre-emptively so
  # activation never gets stuck failing on itself.
  home.activation.removeStaleVscodeSettingsBackups = lib.hm.dag.entryBefore [ "checkLinkTargets" ] ''
    for settings in ${lib.concatStringsSep " " vscodeSettingsFiles}; do
      run rm -f "$settings.backup"
    done
  '';

  home.activation.makeVscodeSettingsWritable = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    for settings in ${lib.concatStringsSep " " vscodeSettingsFiles}; do
      if [ -L "$settings" ]; then
        target=$(readlink "$settings")
        run rm "$settings"
        run cp "$target" "$settings"
        run chmod u+w "$settings"
      fi
    done
  '';
}

{ config, pkgs, lib, inputs, ... }:

let
  # The icon ships inside the vscode-wpilib extension's own (versioned)
  # directory, so its path shifts on every frc-nix update - pull it out by
  # name at build time instead of hardcoding a path that'll go stale.
  # roboRIO stays on the stable frc-nix input; SystemCore tracks the alpha
  # (2027) input, so each needs its own icon pulled from its own extension.
  mkWpilibIcon = frcNixInput: pkgs.runCommand "wpilib-icon.svg" { } ''
    cp "$(find ${frcNixInput.packages.${pkgs.stdenv.hostPlatform.system}.vscode-wpilib} -name 'wpilib-icon.svg' | head -n1)" "$out"
  '';
  wpilibIconRoborio = mkWpilibIcon inputs.frc-nix;
  wpilibIconSystemcore = mkWpilibIcon inputs.frc-nix-alpha;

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

  # The only JDK that's ever a permanent part of this closure - it's
  # referenced directly (not via the flake below) purely to host
  # redhat.java's language server, which needs Java 21+ just to run,
  # independent of whatever JDK the open project actually builds with.
  # Shared by both FRC profiles below.
  frcJdk21 = pkgs.jdk21;

  # JDK 17 (roboRIO) and JDK 25 (SystemCore) are NOT referenced here at all -
  # they exist only as devshells in this flake, so Nix only builds/fetches
  # whichever one a given launcher actually enters, rather than keeping
  # both permanently installed.
  # Relative to the NixHub checkout, which the launcher looks up when it runs
  # (the one the last `rebuild` recorded, same as `use nixhub` below), so it
  # follows NixHub if it moves.
  frcRobotCodeFlake = "dev/FRC/FRC-190/Robot-Code";

  # Two separate profiles/launchers (roboRIO vs SystemCore), each wrapping
  # its own fixed devshell, rather than one profile with a runtime
  # switch: VS Code enforces a single running instance *per profile*, so a
  # single shared profile can't have two simultaneously-open windows with
  # different real environments anyway - a second launch would just open a
  # window in the first one's already-running process, silently ignoring
  # whichever JDK the second launch tried to select. Separate profiles give
  # separate single-instance locks, so both can genuinely be open at once,
  # each with only its own JDK (17 or 25) ever reachable - JDK 21 is never
  # part of either devshell, so neither can build using it.
  #
  # vscode-gradle picks the JVM for its Gradle daemon by checking, in order,
  # java.import.gradle.java.home, then java.jdt.ls.java.home, then java.home
  # - it never looks at $JAVA_HOME at all. Since java.jdt.ls.java.home is
  # always JDK 21 (below), leaving java.import.gradle.java.home unset means
  # the daemon runs on 21, which then can't satisfy either project's
  # toolchain (languageVersion 17/25) and fails to import - breaking hover
  # and semantic highlighting along with the build. Pointing that setting at
  # a real JDK 17/25 store path directly would pin both permanently into
  # this closure, so instead each launcher rewrites a stable symlink to
  # $JAVA_HOME (set by the devshell it just entered) before handing off to
  # `code` - the Nix-declared setting below is a fixed path, but its target
  # is only ever whichever JDK that devshell already fetched on demand.
  frcGradleJavaHomeDir = "${config.home.homeDirectory}/.cache/frc-vscode";
  frcGradleJavaHomeLink = devShellAttr: "${frcGradleJavaHomeDir}/gradle-java-home-${devShellAttr}";

  mkFrcCodeLauncher = devShellAttr: pkgs.writeShellScript "code-frc-${devShellAttr}-launcher" ''
    nixhub=$(cat "$HOME/.local/state/nixhub/root" 2>/dev/null || echo "$HOME/Documents/NixHub")
    exec ${pkgs.nix}/bin/nix develop "$nixhub/${frcRobotCodeFlake}#${devShellAttr}" --command bash -c '
      mkdir -p "${frcGradleJavaHomeDir}"
      ln -sfn "$JAVA_HOME" "${frcGradleJavaHomeLink devShellAttr}"
      exec code --class=code-frc-${devShellAttr} --profile frc-${devShellAttr} -n
    '
  '';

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
    # The FRC launchers wrap `code` in `nix develop <flake># ...`, which sets
    # SHELL in the environment it hands to `code` to stdenv.shell - nixpkgs's
    # minimal, non-interactive bash (no readline), not bashInteractive. VS
    # Code inherits that env var and uses it to spawn integrated terminals,
    # so without this override, terminals in those profiles get a bash build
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
  # .envrc to its run configurations (tick "Enable direnv" per run config, or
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
  imports = map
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
    profiles.frc-roborio = {
      extensions = defaultVscodeExtensions ++ [
        inputs.frc-nix.packages.${pkgs.stdenv.hostPlatform.system}.vscode-wpilib
        pkgs.vscode-extensions.vscjava.vscode-java-pack
        pkgs.vscode-extensions.vscjava.vscode-java-debug
        pkgs.vscode-extensions.redhat.java
        pkgs.vscode-extensions.vscjava.vscode-gradle
      ];
      userSettings = defaultVscodeUserSettings // {
        # redhat.java's language server needs Java 21+ just to run, separate
        # from whatever JDK the open project actually builds with (17 here,
        # provided by this profile's wrapped launcher's real process
        # environment, not by a static setting - so it's never a permanent
        # part of this closure).
        "java.jdt.ls.java.home" = "${frcJdk21.home}";
        # See mkFrcCodeLauncher's comment above - this must be set
        # explicitly or vscode-gradle silently runs its daemon on JDK 21
        # instead, which can't satisfy this project's JDK 17 toolchain.
        "java.import.gradle.java.home" = frcGradleJavaHomeLink "roborio";
      };
    };
    profiles.frc-systemcore = {
      extensions = defaultVscodeExtensions ++ [
        # Alpha (2027) build of the WPILib tooling - SystemCore-native,
        # tracked separately from frc-nix so roboRIO stays on the stable
        # input regardless of what upstream does to the alpha channel.
        inputs.frc-nix-alpha.packages.${pkgs.stdenv.hostPlatform.system}.vscode-wpilib
        pkgs.vscode-extensions.vscjava.vscode-java-pack
        pkgs.vscode-extensions.redhat.java
        pkgs.vscode-extensions.vscjava.vscode-java-debug
        pkgs.vscode-extensions.ms-vscode.cpptools
        pkgs.vscode-extensions.vscjava.vscode-gradle
      ];
      userSettings = defaultVscodeUserSettings // {
        # Unlike frc-roborio, this points at the same per-profile symlink as
        # java.import.gradle.java.home below, rather than the static JDK 21 -
        # WPILib's own Build/Deploy/Simulate commands have their own internal
        # JDK-detection chain (findJdkPath in vscode-wpilib's extension.js)
        # that checks java.jdt.ls.java.home FIRST, accepting any JDK >=17 it
        # finds there and completely ignoring java.import.gradle.java.home -
        # so leaving this statically pinned to JDK 21 made WPILib always
        # build/deploy/simulate on 21, which SystemCore's build.gradle Java
        # toolchain (languageVersion=25) rejects outright ("Cannot find a
        # Java installation ... matching languageVersion=25"). JDK 25 is
        # still >=21, so pointing this at the symlink satisfies both roles:
        # redhat.java can still host its language server on it, and it's now
        # also the first (decisive) value WPILib's own detection reads.
        # roboRIO can't use this same trick: redhat.java enforces a hard >=21
        # minimum on this exact setting, and JDK 17 < 21 - but that's fine
        # there, since roboRIO's build has no explicit toolchain requirement
        # and compiles successfully under a JDK 21 host JVM anyway.
        "java.jdt.ls.java.home" = frcGradleJavaHomeLink "systemcore";
        "java.import.gradle.java.home" = frcGradleJavaHomeLink "systemcore";
      };
    };
  };

  # vscode-java-debug's "No-Config Debug" feature always tries to mkdir a
  # scratch dir at ~/.vscode/extensions/vscjava.vscode-java-debug, regardless
  # of which profile actually loaded the extension - a known unresolved
  # nixpkgs/VS Code packaging issue (NixOS/nixpkgs#394692; the same pattern
  # hits ms-python.debugpy and github.copilot-chat). Because frc-roborio and
  # frc-systemcore are named profiles, home-manager's vscode module
  # collapses ~/.vscode/extensions into a single read-only symlink into the
  # nix store (its writable, per-extension-symlink layout only applies when
  # no named profiles exist - mkVscodeModule.nix branches on
  # `allProfilesExceptDefault == {}`), so that mkdir always fails with
  # ENOENT and aborts the whole extension's activation - which is exactly
  # why VS Code reports "Couldn't find a debug adapter descriptor for debug
  # type 'java'" (and, downstream, WPILib's "no registered deployers" for
  # Simulate specifically). Force the
  # module to let us clobber its symlink each switch, then immediately
  # unfold it into individual per-extension symlinks (mirroring what
  # mutableExtensionsDir=true does when it can apply). For most extensions
  # that's a single symlink per id, same as before.
  #
  # For extensions known to write into their own install path, a symlink
  # (even one-level-deep, per-child) isn't enough: Node resolves symlinks
  # when computing a loaded module's own path, so `dist/extension.js`'s
  # real path is still the nix store, while VS Code's `extensionPath` for a
  # named-profile-loaded extension resolves to this legacy directory - the
  # mismatch shows up as "Could not identify extension for 'vscode' require
  # call" and can leave things like registerDebugAdapterDescriptorFactory
  # misattributed even though activation reports success. So for these ids
  # specifically, make a real, fully dereferenced copy instead of symlinks
  # - small (a few MB) and cheap to redo every switch - so every file's
  # real path already lives under ~/.vscode/extensions/<id>, matching what
  # extensionPath expects, while the directory stays genuinely writable for
  # the runtime mkdir.
  #
  # Also skip symlinking extensions.json itself: it's a generated manifest
  # from the combined store derivation, and a read-only symlink there means
  # any real `code --install-extension` (e.g. this machine's Claude Code
  # VS Code companion extension, self-installed on first terminal use)
  # fails with EROFS trying to record itself. Leaving it absent lets VS
  # Code (re)generate its own writable one by scanning the directory.
  #
  # None of this is used to load extensions for any named profile - those
  # reference their own nix store paths directly via
  # ~/.config/Code/User/profiles/<name>/extensions.json - so nothing here
  # changes what's actually enabled in frc-roborio or frc-systemcore.
  home.file.".vscode/extensions".force = true;
  # This repo's global home-manager.backupFileExtension ("backup", set in
  # flake.nix) makes the core link step back up any existing non-symlink
  # target before it can (re)place the store symlink here - and since
  # unfoldVscodeExtensionsDir below always leaves a real directory in place
  # of that symlink, every switch produces a fresh $extDir.backup that the
  # *next* switch's backup step then collides with (mv refuses to merge it
  # into the still-present one from last time), permanently wedging
  # activation. Nothing under $extDir is unique - it's either a store
  # symlink or a dereferenced copy sourced from the store (see comment
  # above) - so there's nothing worth keeping in that backup; clear it right
  # before the core link step runs so this switch's backup always lands
  # clean.
  home.activation.cleanupVscodeExtensionsBackup = lib.hm.dag.entryBefore [ "writeBoundary" ] ''
    run rm -rf "$HOME/.vscode/extensions.backup"
  '';
  home.activation.unfoldVscodeExtensionsDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    extDir="$HOME/.vscode/extensions"
    if [ -L "$extDir" ]; then
      target=$(readlink -f "$extDir")
      run rm -f "$extDir"
      run mkdir -p "$extDir"
      if [ -d "$target" ]; then
        for entry in "$target"/*; do
          name=$(basename "$entry")
          case "$name" in
            extensions.json|.init-default-profile-extensions)
              ;;
            vscjava.vscode-java-debug|ms-python.debugpy|github.copilot-chat)
              run cp -rL --no-preserve=mode "$entry" "$extDir/$name"
              run chmod -R u+w "$extDir/$name"
              ;;
            *)
              run ln -sfn "$entry" "$extDir/$name"
              ;;
          esac
        done
      fi
    fi
  '';

  xdg.desktopEntries.code-frc-roborio = lib.mkDefault {
    name = "VS Code (FRC RoboRIO)";
    genericName = "Text Editor";
    exec = "${mkFrcCodeLauncher "roborio"}";
    icon = "${wpilibIconRoborio}";
    comment = "VS Code with FRC WPILib tools and extensions, for roboRIO (JDK 17) robot code";
    categories = [ "Utility" "TextEditor" "Development" "IDE" ];
    mimeType = [ "text/plain" ];
    settings = {
      StartupWMClass = "code-frc-roborio";
    };
  };

  xdg.desktopEntries.code-frc-systemcore = lib.mkDefault {
    name = "VS Code (FRC SystemCore)";
    genericName = "Text Editor";
    exec = "${mkFrcCodeLauncher "systemcore"}";
    icon = "${wpilibIconSystemcore}";
    comment = "VS Code with FRC WPILib tools and extensions, for SystemCore (JDK 25) robot code";
    categories = [ "Utility" "TextEditor" "Development" "IDE" ];
    mimeType = [ "text/plain" ];
    settings = {
      StartupWMClass = "code-frc-systemcore";
    };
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
        "code-frc-roborio.desktop"
        "code-frc-systemcore.desktop"
        # FRC Windows VM (NI Driver Station); only installed when `rebuild`
        # includes the FRC tools, and GNOME skips the pin when it's absent.
        "frc-windows.desktop"
        "advantagescope.desktop"
        "elastic-dashboard.desktop"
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


  home.file."Pictures/Backgrounds".source = backgrounds;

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

  # Gradle's Java Toolchain auto-detection (used by any project, like
  # SystemCore's, that declares an explicit `languageVersion` toolchain
  # requirement) only scans conventional system JDK locations by default -
  # it never considers arbitrary Nix store paths, so without this it fails
  # outright with "Cannot find a Java installation ... Toolchain download
  # repositories have not been configured" even once $JAVA_HOME is correctly
  # set (see java.jdt.ls.java.home's comment in the frc-systemcore profile
  # above). Pointing auto-detection at $JAVA_HOME lets it find whichever JDK
  # the active FRC devshell already put there, instead of trying to download
  # one. Declared globally (GRADLE_USER_HOME's gradle.properties applies to
  # every Gradle project on this machine) rather than per-project, matching
  # the nixld-halsim-gui-fix init script below.
  home.file.".gradle/gradle.properties".text = ''
    org.gradle.java.installations.fromEnv=JAVA_HOME
  '';

  # WPILib's prebuilt halsim_gui.so (the sim GUI) calls
  # dlopen("libGL.so.1")/dlopen("libGLX.so.0") itself at runtime (GLFW's GLX
  # backend), rather than declaring them as normal ELF NEEDED entries. That
  # dlopen only searches the process's LD_LIBRARY_PATH, which WPILib's
  # simulate launcher hardcodes to just build/jni/{release,debug} - it never
  # sees this machine's nix-ld library set (NIX_LD_LIBRARY_PATH is not
  # consulted by a plain dlopen() call; that's only for nix-ld's own loader
  # substitution on foreign executables). Symlinking mesa/libglvnd's OpenGL
  # libs directly into that directory is the only place guaranteed to be on
  # LD_LIBRARY_PATH for the java process WPILib actually launches, and it
  # needs to be redone every time extractReleaseNative/extractDebugNative
  # actually re-runs (e.g. after `gradlew clean`), since that task syncs its
  # output directory and deletes anything not part of the extracted archive.
  #
  # C++ robot programs hit the same wall one step earlier: GLFW also
  # dlopen()s the X11 client libs (libX11, libXcursor, libXrandr, ...), which
  # the JVM happens to have loaded for Java sims but nothing loads for a C++
  # one, so the GUI fails with "X11: Failed to load Xlib". The binary is built
  # by the devshell's Nix GCC (Nix glibc loader, not nix-ld), and its install
  # script sets LD_LIBRARY_PATH to just <install dir>/lib. So the same links
  # (GL and X11, all from the nix-ld set in common/configuration.nix) also go
  # into every desktop C++ install directory after its install task runs.
  #
  # Declared as a Gradle init script (applies to every WPILib project on this
  # machine) so nothing about it is project-specific or imperative - a
  # `home-manager switch` (or nixos-rebuild) is what puts it in place, not an
  # ad hoc file write.
  home.file.".gradle/init.d/nixld-halsim-gui-fix.gradle".text = ''
    // Personal, machine-local fix (not part of any project repo): see NixHub
    // users/elliotscher/home.nix for the full explanation.
    def nixLdLibDir = new File("/run/current-system/sw/share/nix-ld/lib")
    // What GLFW (inside halsim_gui) dlopen()s: the GL stack and the X11 client libs.
    def guiLibPattern = ~/lib(GL|GLX|GLdispatch|EGL|X11|X11-xcb|Xcursor|Xext|Xi|Xinerama|Xrandr|Xrender|Xxf86vm)[._].*/

    def linkGuiLibs = { File outDir ->
        if (!nixLdLibDir.isDirectory() || !outDir.isDirectory()) return
        nixLdLibDir.listFiles().findAll { it.name ==~ guiLibPattern }.each { src ->
            new File(outDir, src.name).toPath().with { link ->
                java.nio.file.Files.deleteIfExists(link)
                java.nio.file.Files.createSymbolicLink(link, src.toPath())
            }
        }
    }

    allprojects {
        // Java: the JNI directory the simulate launcher puts on LD_LIBRARY_PATH.
        tasks.matching { it.name == "extractReleaseNative" || it.name == "extractDebugNative" }.configureEach { t ->
            doLast {
                linkGuiLibs(t.name == "extractReleaseNative" ? new File(buildDir, "jni/release") : new File(buildDir, "jni/debug"))
            }
        }
        // C++: <install dir>/lib, which the desktop install script puts on LD_LIBRARY_PATH.
        tasks.withType(org.gradle.nativeplatform.tasks.InstallExecutable).matching { it.name.contains("x86-64") }.configureEach { t ->
            doLast {
                linkGuiLibs(new File(t.installDirectory.get().asFile, "lib"))
            }
        }
    }
  '';

}

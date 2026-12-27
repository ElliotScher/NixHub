# NixHub

Single flake covering every machine's full NixOS system (packages, GNOME
desktop, home-manager dotfiles) plus standalone development-environment
flakes under `dev/` (`dev/WPI/WPI-Acadia-AI-E26/`, etc.). Cloning this repo
and running one command reproduces a whole machine.

## Layout

```
NixHub/
  flake.nix               # inputs + auto-discovers hosts/ as nixosConfigurations
  overlays.nix            # nixpkgs fixes applied to every host
  bootstrap.sh            # new-machine setup script, exposed as `nix run .#bootstrap`
  HOSTNAMES.md            # ordered hostname sequence (see below)
  common/
    configuration.nix     # system config shared by every host, no specific user
  users/
    common/               # assets shared by users (wallpapers)
    <name>/
      account.nix         # this user's NixOS account (users.users.<name>)
      home.nix            # this user's home-manager config, shared by every host
      dev-projects.nix    # which dev/ flake each of their projects uses
  hosts/
    <name>/
      configuration.nix   # this host's system deltas
      hardware-configuration.nix  # machine-generated, never hand-edited
      users.nix           # list of usernames that exist on this host
      home/
        <user>.nix        # this host's home-manager deltas for <user> (optional)
  dev/                    # standalone devshell flakes, one per project
    lib/                  # shared by them: shell banner, rebuild hook interface
  lib/                    # Nix helpers for the system config (dev flake aliases)
  scripts/                # rebuild, bootstrap helpers, and their tests
  tests/                  # NixOS VM smoke test
```

`common/configuration.nix` holds system config shared by every host,
independent of who's logged in. `users/<name>/` holds one user's account
definition and home-manager config, shared across every host they appear on.
`hosts/<name>/users.nix` is the list of which of those users actually exist
on that host - most hosts will just have `[ "elliotscher" ]`, but a shared
machine can list more than one. `hosts/<name>/` otherwise holds only what's
specific to one machine - typically nothing at all beyond hardware
detection and its user list, until a specific host needs to deviate from
the shared config.

## Overriding shared config per-host

Every overridable value in `common/configuration.nix` and
`users/<name>/home.nix` is wrapped in `lib.mkDefault`. That gives it low
priority, so a plain assignment in a host's own `configuration.nix` or
`home/<user>.nix` silently wins - no conflict, no need for `lib.mkForce`.
For example, to change the timezone on just one host:

```nix
# hosts/<name>/configuration.nix
{ config, pkgs, lib, inputs, ... }:
{
  time.timeZone = "America/Los_Angeles";
}
```

List-valued options (`environment.systemPackages`, `home.packages`,
`users.users.elliotscher.packages`, `users.users.elliotscher.extraGroups`,
etc.) are deliberately left *unwrapped* in the shared files. Lists from
multiple modules at the same priority concatenate rather than conflict, so a
host can add to these lists with a plain assignment of its own instead of
replacing them:

```nix
# hosts/<name>/configuration.nix
environment.systemPackages = with pkgs; [ someExtraTool ];
```

If you need a value shared by *some* hosts but not all (not "the one host"
tier, not "every host" tier), add a new file under `common/` (e.g.
`common/laptop.nix`) and list it in the `modules` for just the hosts that
need it, in `flake.nix`.

## Hostnames

Machines are named after Quenya (Elvish) numerals, spelled without
diacritics since NixOS hostnames only allow ASCII letters, digits, hyphens,
and underscores (`mine`, `atta`, `nelde`, `canta`, ...). See `HOSTNAMES.md`
for the full ordered list.

A name is picked by taking the first entry in `HOSTNAMES.md` that doesn't
already have a matching `hosts/<name>/` directory. Once a name is assigned,
it's permanent - `HOSTNAMES.md` can be freely edited (reordered, appended
to) afterward without any risk, since assignment is based on which
directories actually exist, not on the file's exact contents at any given
moment. Append more numerals to the list whenever you're running low.

## Setting up a new machine

After installing NixOS (or on an already-running system), the only
prerequisite is a network connection - run:

```
nix --extra-experimental-features "nix-command flakes" run github:ElliotScher/NixHub#bootstrap
```

The `--extra-experimental-features` flag is there because a completely
fresh install doesn't have flakes enabled yet; it's harmless to pass even
once flakes are already enabled (e.g. after this repo's own config, which
turns them on, has been applied), so this one form of the command always
works regardless of the machine's state.

This clones the repo (if not already present) to `~/Documents/NixHub`,
picks the next unused hostname, and then asks a few questions about the
machine being set up:

- **Headless?** - if yes, `hosts/<name>/configuration.nix` and each
  selected user's `hosts/<name>/home/<user>.nix` are scaffolded with the
  overrides needed to skip GNOME entirely (`services.xserver`, GDM, the
  GNOME desktop manager and core apps, system + home-manager `dconf`, GTK,
  Qt, and VS Code) instead of empty stubs. Good for servers and other
  machines that will never have a monitor attached.
- **Users** - which of the existing `users/<name>/` profiles (found by
  scanning for a `home.nix`) should exist on this host; defaults to just
  `elliotscher`. Invalid names are rejected and re-prompted.
- **Timezone** - optional per-host override; leave blank to inherit the
  shared default from `common/configuration.nix`.

It then generates that machine's `hardware-configuration.nix` and scaffolds
`hosts/<name>/configuration.nix`, `users.nix`, and a `home/<user>.nix` per
selected user accordingly, and commits the new host. It then asks before
each of the last two steps, so you can look over what was generated (and add
any host-specific config) first:

- **Push?** - pushes the commit to GitHub; skip it and push later yourself.
- **Rebuild?** - runs the first switch,
  `sudo nixos-rebuild switch --flake ~/Documents/NixHub#<name>`; if you skip
  it, the exact command is printed for later. Every switch after this one
  should use `rebuild` (below).

Before scaffolding anything, the script checks `gh auth status` and runs
`gh auth login` if you're not authenticated yet - this is what the push at
the end (and any `git push` afterward, before this repo's own home-manager
config has ever been applied) relies on. If you skip that login prompt (or
it fails), the script still leaves you with a local commit; authenticate
and push it manually.

## Tests

```
nix flake check
```

runs everything below in one command:

- **Evaluation** - every `nixosConfigurations.<name>` and other flake output
  is evaluated for type errors, invalid option values, and `mkDefault`
  conflicts. Free and fast; the baseline sanity check.
- **`checks.system-<name>`** - builds that host's full bootable system
  closure (`config.system.build.toplevel`) - GNOME, all packages,
  home-manager activation - without touching any real machine. Catches
  build failures evaluation alone won't (e.g. a package that fails to
  build). One of these exists per host in `hosts/`.
- **`checks.pick-hostname-logic`** - a pure, sandboxed test of the
  hostname-assignment logic in `scripts/pick-hostname.sh`
  (`scripts/test-pick-hostname.sh`), covering the no-hosts-used, some-used,
  all-used, and mid-list-insertion cases.
- **`checks.dev-projects-logic`** - a pure, sandboxed test of the dev
  project matching and `.envrc` writing in `scripts/dev-projects-lib.sh`
  (`scripts/test-dev-projects.sh`).
- **`checks.rebuild-hooks-logic`** - a pure, sandboxed test of the dev flake
  rebuild hooks (`scripts/rebuild-hooks-lib.sh`) against a real hook built
  from `dev/lib/nixhub-hooks.nix` (`scripts/test-rebuild-hooks.sh`).
- **`checks.vm-smoke-test`** - boots `common/configuration.nix` +
  `users/elliotscher/{account,home}.nix` (the config shared by every host,
  independent of any one host's real hardware) in a NixOS VM and asserts
  the system reaches `multi-user.target`, the `elliotscher` user and its
  packages exist, home-manager activation completed, and GDM reaches
  `graphical.target`.

The individual checks can also be run on their own, e.g.
`nix build .#checks.x86_64-linux.vm-smoke-test -L`. The system-closure and
VM checks are meaningfully slower than plain evaluation (several minutes),
since they build real system closures and boot a VM.

## Rebuilding an existing machine

```
rebuild
```

`rebuild` (a shell alias for `nix run <NixHub>#rebuild --`, run from the
checkout the last rebuild recorded - see `scripts/rebuild.sh`) locates every
dev project listed in `users/elliotscher/dev-projects.nix`, then runs
`sudo nixos-rebuild switch --flake <NixHub>#$(hostname)`. Extra arguments pass
through (`rebuild boot`, `rebuild --show-trace`). If a project can't be found,
or is cloned in more than one place, it stops **before** switching;
`rebuild --skip-project-check` switches anyway (e.g. on a fresh machine before
the projects are cloned). A plain `nixos-rebuild switch` typed into a shell is
caught and points you at `rebuild`; `command nixos-rebuild ...` bypasses that.

No symlink to `/etc/nixos` is used - the repo's location is the single
source of truth. `rebuild` records where it ran from in
`~/.local/state/nixhub/root`, so after moving the checkout, run
`nix run <new path>#rebuild` once and everything follows it. The same goes for
the per-devshell aliases (e.g. `WPI-RBE-4540` runs `nix develop` on
`<NixHub>/dev/WPI/WPI-RBE-4540`) and the `wpilib` launcher.

## Robot projects (`wpilib`)

The WPILib app (or the `wpilib` command) opens, simulates, builds or deploys any
robot project with any WPILib version from 2026 on. It's its own project,
[WPILib-NixOS](https://github.com/ElliotScher/WPILib-NixOS), configured by
`programs.wpilib` in `users/elliotscher/home.nix`. Its Gradle and simulator
fixes only apply to what it starts and to the dev shells that use its
`gradleHook`, not to Gradle in general.

To pick up a new version of it (new WPILib releases included), run
`nix flake update wpilib-nixos`, then `rebuild`.

## Dev project environments in IDEs

Each project in `users/elliotscher/dev-projects.nix` - keyed by its git
remote, never its path - gets a generated, globally git-ignored `.envrc`
containing `use nixhub <flake under dev/>`. direnv loads that project's
devshell on `cd`, and the IDEs pick it up through their direnv plugins:

- **VS Code:** the `mkhl.direnv` extension is installed declaratively.
- **JetBrains:** the better_direnv plugin is linked into IDEA, PyCharm,
  CLion and WebStorm declaratively (pinned in `home.nix`). Tick "Enable
  direnv" in a run configuration, or once in the run configuration
  templates; the built-in terminal already gets the env from your shell.
- **CLion:** better_direnv doesn't support CMake projects. Instead, `home.nix`
  writes CLion's toolchain settings with a CMake wrapper that runs inside the
  devshell of whichever project is open. Restart CLion after the first
  `rebuild`; add further toolchains in `home.nix`, not in the IDE.

Adding a project is one line in `dev-projects.nix` plus a `rebuild`. Moving
or renaming a project needs no edit at all - the next `rebuild` finds it.

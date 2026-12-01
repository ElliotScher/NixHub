# shellcheck shell=bash
# Wraps `nixos-rebuild` so that every dev project in
# users/elliotscher/dev-projects.nix is located (by its git remote, anywhere
# under the search root) *before* anything is switched - a project that can't
# be found, or is found in more than one place, fails the rebuild here instead
# of silently losing its .envrc. The locations found are handed to the
# nixhubEnvrcs activation step through NIXHUB_STATE_DIR.
#
# Usage: rebuild [switch|boot|test|build|dry-activate] [--nixhub DIR]
#                [--frc|--no-frc] [--skip-project-check]
#                [extra nixos-rebuild args...]
#
# FRC robot tools (common/frc.nix: the frc-windows VM with the official
# Driver Station and Phoenix Tuner X, plus the roboRIO 2 SD flasher): kept silently when installed and up to date; otherwise asks
# to install or update them, then builds <host>-with-frc or
# <host>-without-frc. --frc/--no-frc skip the check; without a terminal the
# default answer is used.
#
# Exposed as `nix run .#rebuild` (and the `rebuild` shell alias); the shared
# helpers come from scripts/dev-projects-lib.sh, sourced via
# NIXHUB_DEV_PROJECTS_LIB which the flake sets to its store path.

# shellcheck source=/dev/null
source "${NIXHUB_DEV_PROJECTS_LIB:-$(dirname "${BASH_SOURCE[0]}")/dev-projects-lib.sh}"

die() {
  echo "rebuild: $*" >&2
  exit 1
}

usage() {
  echo "Usage: rebuild [switch|boot|test|build|dry-activate] [--nixhub DIR]"
  echo "               [--frc|--no-frc] [--skip-project-check]"
  echo "               [extra nixos-rebuild args...]"
}

is_nixhub() {
  [ -f "$1/flake.nix" ] && [ -d "$1/dev" ] && [ -d "$1/hosts" ]
}

action=switch
nixhub=""
skip_check=0
frc=""
extra_args=()
if [ $# -gt 0 ]; then
  case $1 in
    switch|boot|test|build|dry-activate)
      action=$1
      shift
      ;;
  esac
fi
while [ $# -gt 0 ]; do
  case $1 in
    --nixhub)
      [ $# -ge 2 ] || die "--nixhub needs a directory"
      nixhub=$2
      shift 2
      ;;
    --skip-project-check)
      skip_check=1
      shift
      ;;
    --frc)
      frc=yes
      shift
      ;;
    --no-frc)
      frc=no
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      extra_args+=("$1")
      shift
      ;;
  esac
done

# Where NixHub lives is never hard-coded: an explicit --nixhub wins, then the
# checkout you're standing in, then wherever the last rebuild ran from. The
# result is recorded for the `use nixhub` direnv helper and the alias, so
# moving NixHub only takes one `nix run <new path>#rebuild`.
if [ -z "$nixhub" ]; then
  top=$(git rev-parse --show-toplevel 2>/dev/null || true)
  if [ -n "$top" ] && is_nixhub "$top"; then
    nixhub=$top
  elif [ -f "$NIXHUB_STATE_DIR/root" ]; then
    nixhub=$(cat "$NIXHUB_STATE_DIR/root")
  fi
fi
if [ -z "$nixhub" ] || ! is_nixhub "$nixhub"; then
  die "can't find the NixHub checkout - run this from inside it, or pass --nixhub DIR"
fi
nixhub=$(realpath "$nixhub")
mkdir -p "$NIXHUB_STATE_DIR"
printf '%s\n' "$nixhub" > "$NIXHUB_STATE_DIR/root"

host=$(hostname)
user=$(id -un)

# FRC robot tools (common/frc.nix). Only asks when there's a decision:
#   - installed and up to date -> keep them, no prompt
#   - installed, but this config would change them -> "update?"; no = rebuild
#     the installed version (its FRC-NI-Nix source, from the fingerprint)
#   - not installed -> "install?"
# "Up to date" means every slow-to-build store path the config wants (the
# fingerprint in common/frc.nix: VM discs, tool packages) is already in
# the running system, so nothing FRC-related would be built or downloaded.
frc_state="$NIXHUB_STATE_DIR/frc"
override_args=()
# NIXHUB_CURRENT_SYSTEM: for testing this logic against another system build.
current_system=${NIXHUB_CURRENT_SYSTEM:-/run/current-system}
installed_fp=$current_system/etc/nixhub/frc-fingerprint
# Decided before switching: afterwards /run/current-system is the new system.
frc_was_installed=no
if [ -f "$installed_fp" ] || [ -e "$current_system/sw/bin/frc-driver-station" ]; then
  frc_was_installed=yes
fi

answer=""
ask() { # ask QUESTION DEFAULT(yes|no) -> sets $answer to yes|no
  local hint reply
  if [ "$2" = yes ]; then hint="Y/n"; else hint="y/N"; fi
  if [ ! -t 0 ]; then
    answer=$2
    echo "rebuild: $1 -> $answer (no terminal to ask; --frc/--no-frc to choose)"
    return
  fi
  while true; do
    read -r -p "rebuild: $1 [$hint] " reply
    case $reply in
      [yY]*) answer=yes; return ;;
      [nN]*) answer=no; return ;;
      "") answer=$2; return ;;
      *) echo "rebuild: answer y or n" >&2 ;;
    esac
  done
}

if [ -z "$frc" ]; then
  echo "rebuild: checking the FRC tools..."
  wanted=$(nix eval --raw \
    "$nixhub#nixosConfigurations.\"$host-with-frc\".config.environment.etc.\"nixhub/frc-fingerprint\".text") ||
    die "couldn't evaluate the FRC tools for $host (see the error above)"
  wanted_paths=$(awk '$1 != "source" { print $2 }' <<<"$wanted")
  have=$(nix-store -qR "$current_system")
  missing=$(grep -vxF -f <(printf '%s\n' "$have") <<<"$wanted_paths" || true)

  if [ $frc_was_installed = yes ]; then
    if [ -z "$missing" ]; then
      echo "rebuild: FRC tools are installed and up to date"
      frc=yes
    else
      changed=$(grep -F -f <(printf '%s\n' "$missing") <<<"$wanted" |
        awk '{ sub(/^pkg-/, "", $1); sub(/^vm-/, "VM ", $1); print $1 }' | paste -sd ',' | sed 's/,/, /g')
      echo "rebuild: the FRC tools have an update: $changed"
      if grep -q '^vm-' <<<"$(grep -F -f <(printf '%s\n' "$missing") <<<"$wanted")"; then
        echo "         The frc-windows VM's install settings changed: updating ERASES the VM"
        echo "         and reinstalls it from scratch, headless (30-60 min; rebuild waits"
        echo "         for it, Ctrl-C stops waiting and the install carries on)."
      fi
      ask "update the FRC tools?" yes
      if [ "$answer" = yes ]; then
        frc=yes
      else
        old_source=""
        [ -f "$installed_fp" ] && old_source=$(awk '$1 == "source" { print $2 }' "$installed_fp")
        if [ -n "$old_source" ] && [ -e "$old_source" ]; then
          echo "rebuild: keeping the installed FRC tools ($old_source)"
          frc=yes
          override_args=(--override-input frc-ni-nix "path:$old_source")
        else
          die "the installed FRC tools predate version tracking, so they can't be kept as-is - rerun and update them, or pass --no-frc to remove them"
        fi
      fi
    fi
  else
    if [ -f "$frc_state" ]; then
      default_frc=$(cat "$frc_state")
    elif [ "$(nix eval --json "$nixhub#nixosConfigurations.\"$host\".config.nixhub.frc.enable" 2>/dev/null)" = true ]; then
      default_frc=yes
    else
      default_frc=no
    fi
    echo "rebuild: the FRC tools (frc-windows VM: official Driver Station + Phoenix Tuner X) aren't installed"
    ask "install them? (several GB of ISOs; the VM installs itself headless, 30-60 min)" "$default_frc"
    frc=$answer
  fi
fi
if [ "$frc" = yes ]; then
  target="$host-with-frc"
else
  target="$host-without-frc"
fi

if [ $skip_check = 0 ]; then
  tmp=$(mktemp -d)
  # Not an EXIT trap: the final `exec` below would skip it.
  cleanup() { rm -rf "$tmp"; }

  # Read the map from the configuration about to be built, not from whatever
  # the currently-running generation has - so the check always matches what
  # this switch will apply.
  nix eval --raw \
    "$nixhub#nixosConfigurations.\"$host\".config.home-manager.users.\"$user\".xdg.configFile.\"nixhub/dev-projects.json\".text" \
    > "$tmp/manifest.json" ||
    { cleanup; die "couldn't evaluate the dev project map for $host/$user (see the error above)"; }

  search_root=$(jq -r '.searchRoot' "$tmp/manifest.json")
  jq -r '.projects | keys[]' "$tmp/manifest.json" > "$tmp/keys"
  echo "rebuild: locating $(wc -l < "$tmp/keys") dev projects under $search_root..."

  failed=0
  while IFS=$'\t' read -r key ref; do
    if [ ! -f "$nixhub/dev/${ref%%#*}/flake.nix" ]; then
      echo "error: $key: its devshell flake dev/${ref%%#*} doesn't exist in $nixhub" >&2
      failed=1
    fi
  done < <(manifest_refs "$tmp/manifest.json")

  scan_repos "$search_root" > "$tmp/scan"
  resolve_projects "$tmp/keys" "$tmp/scan" > "$tmp/resolved" || failed=1

  if [ $failed != 0 ]; then
    echo >&2
    echo "rebuild: aborted before switching - fix the projects above, or edit users/elliotscher/dev-projects.nix" >&2
    echo "         (to rebuild anyway, without updating any .envrc: rebuild --skip-project-check)" >&2
    cleanup
    exit 1
  fi

  previous="$NIXHUB_STATE_DIR/dev-projects.resolved"
  while IFS=$'\t' read -r key dir; do
    old=""
    [ -f "$previous" ] && old=$(awk -F'\t' -v k="$key" '$1 == k { print $2 }' "$previous")
    if [ -n "$old" ] && [ "$old" != "$dir" ]; then
      echo "  moved  $key -> $dir"
    else
      echo "  ok     $key  $dir"
    fi
  done < "$tmp/resolved"

  mv "$tmp/resolved" "$previous"
  cleanup
  # Only for actions that activate (now or at next boot) - tells the
  # nixhubEnvrcs step these locations came from this run's check.
  case $action in
    switch|boot|test) touch "$NIXHUB_STATE_DIR/check-pending" ;;
  esac
fi

# After a switch that changed the frc-windows VM's install settings, its
# define service starts frc-windows-reprovision in the background (common/frc.nix
# -> FRC-NI-Nix windows-vm module), which installs Windows + Phoenix Tuner X +
# the NI Game Tools headless and finishes when the VM powers itself off. Follow
# it here; Ctrl-C only stops watching.
follow_vm_install() {
  local unit=frc-windows-reprovision.service state result
  # the define service queued it with --no-block; give it a moment to start
  for _ in 1 2 3 4 5; do
    state=$(systemctl show -p ActiveState --value "$unit" 2>/dev/null || true)
    [ "$state" = activating ] && break
    sleep 1
  done
  [ "$state" = activating ] || return 0

  echo
  echo "rebuild: the frc-windows VM is being (re)installed, headless (30-60 min)."
  echo "         Watching it here; Ctrl-C stops watching, the install keeps going"
  echo "         (journalctl -fu $unit, or open it with frc-windows)."
  local since
  since=$(systemctl show -p ExecMainStartTimestamp --value "$unit")
  journalctl -fu "$unit" -o cat --since "$since" &
  local follower=$!
  trap 'kill $follower 2>/dev/null; echo; echo "rebuild: stopped watching; the VM install continues in the background"; exit 0' INT
  while [ "$(systemctl show -p ActiveState --value "$unit")" = activating ]; do
    sleep 5
  done
  sleep 1
  kill $follower 2>/dev/null || true
  wait $follower 2>/dev/null || true
  trap - INT
  result=$(systemctl show -p Result --value "$unit")
  if [ "$result" != success ]; then
    echo "rebuild: the frc-windows VM install failed ($result); see journalctl -u $unit"
  fi
}

case $action in
  build|dry-activate)
    exec nixos-rebuild "$action" --flake "$nixhub#$target" "${override_args[@]}" "${extra_args[@]}"
    ;;
  *)
    status=0
    sudo nixos-rebuild "$action" --flake "$nixhub#$target" "${override_args[@]}" "${extra_args[@]}" || status=$?
    if [ $status = 0 ]; then
      printf '%s\n' "$frc" > "$frc_state"
      if [ "$frc" = no ] && [ $frc_was_installed = yes ]; then
        echo "rebuild: FRC tools removed. The frc-windows VM and its disk are kept; to delete them:"
        echo "           virsh -c qemu:///system undefine frc-windows --nvram"
        echo "           sudo rm /var/lib/libvirt/images/frc-windows.qcow2"
      fi
    fi
    # nixhubEnvrcs consumes this flag when it runs, but home-manager's
    # activation is skipped entirely when nothing in it changed - don't let
    # a leftover flag make a later plain nixos-rebuild look checked.
    rm -f "$NIXHUB_STATE_DIR/check-pending"
    if [ $status = 0 ] && [ "$action" = switch ] && [ "$frc" = yes ]; then
      follow_vm_install
    fi
    exit $status
    ;;
esac

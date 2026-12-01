# shellcheck shell=bash
# Wraps `nixos-rebuild` so that every dev project in
# users/elliotscher/dev-projects.nix is located (by its git remote, anywhere
# under the search root) *before* anything is switched - a project that can't
# be found, or is found in more than one place, fails the rebuild here instead
# of silently losing its .envrc. The locations found are handed to the
# nixhubEnvrcs activation step through NIXHUB_STATE_DIR.
#
# Usage: rebuild [switch|boot|test|build|dry-activate] [--nixhub DIR]
#                [--set HOOK.KEY=VALUE]... [--skip-project-check]
#                [extra nixos-rebuild args...]
#
# Dev flakes can hook in (dev/lib/nixhub-hooks.nix): rebuild loops over every
# dev flake, runs their `pre` steps (which may ask questions, choose options
# for the build and add nixos-rebuild args), builds the host with their
# `nixosModules.nixhub` added, then runs their `post` steps
# (scripts/rebuild-hooks-lib.sh). --set answers a hook's question up front.
#
# Exposed as `nix run .#rebuild` (and the `rebuild` shell alias); the shared
# helpers come from scripts/dev-projects-lib.sh and scripts/rebuild-hooks-lib.sh,
# sourced via NIXHUB_DEV_PROJECTS_LIB / NIXHUB_REBUILD_HOOKS_LIB, which the
# flake sets to their store paths.

# shellcheck source=/dev/null
source "${NIXHUB_DEV_PROJECTS_LIB:-$(dirname "${BASH_SOURCE[0]}")/dev-projects-lib.sh}"
# shellcheck source=/dev/null
source "${NIXHUB_REBUILD_HOOKS_LIB:-$(dirname "${BASH_SOURCE[0]}")/rebuild-hooks-lib.sh}"

die() {
  echo "rebuild: $*" >&2
  exit 1
}

usage() {
  echo "Usage: rebuild [switch|boot|test|build|dry-activate] [--nixhub DIR]"
  echo "               [--set HOOK.KEY=VALUE]... [--skip-project-check]"
  echo "               [extra nixos-rebuild args...]"
}

is_nixhub() {
  [ -f "$1/flake.nix" ] && [ -d "$1/dev" ] && [ -d "$1/hosts" ]
}

action=switch
nixhub=""
skip_check=0
presets=()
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
    --set)
      [ $# -ge 2 ] || die "--set needs HOOK.KEY=VALUE"
      [[ $2 == *.*=* ]] || die "--set $2: expected HOOK.KEY=VALUE"
      presets+=("$2")
      shift 2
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

tmp=$(mktemp -d)
# Not an EXIT trap: the final `exec` below would skip it.
cleanup() { rm -rf "$tmp"; }

# Read the dev project map from the configuration about to be built, not from
# whatever the currently-running generation has - so the check and the hooks
# always match what this rebuild will apply.
nix eval --raw \
  "$nixhub#nixosConfigurations.\"$host\".config.home-manager.users.\"$user\".xdg.configFile.\"nixhub/dev-projects.json\".text" \
  > "$tmp/manifest.json" ||
  { cleanup; die "couldn't evaluate the dev project map for $host/$user (see the error above)"; }

if [ $skip_check = 0 ]; then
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

  cp "$tmp/resolved" "$previous"
  # Only for actions that activate (now or at next boot) - tells the
  # nixhubEnvrcs step these locations came from this run's check.
  case $action in
    switch|boot|test) touch "$NIXHUB_STATE_DIR/check-pending" ;;
  esac
fi

# Dev flake hooks (scripts/rebuild-hooks-lib.sh, dev/lib/nixhub-hooks.nix).
export NIXHUB=$nixhub NIXHUB_HOST=$host NIXHUB_ACTION=$action NIXHUB_STATE_DIR
export NIXHUB_EXTENSIONS="$NIXHUB_STATE_DIR/extensions"
export NIXHUB_PRESETS="$tmp/presets"
hooks_write_presets "$NIXHUB_PRESETS" "${presets[@]}"
dev_dirs=()
while IFS= read -r d; do
  # (a missing one is reported by the project check; skip it here)
  # (dev flakes that don't implement the hook interface aren't loaded at all)
  if [ -f "$nixhub/dev/$d/flake.nix" ] && hooks_exports "$nixhub/dev/$d/flake.nix"; then
    dev_dirs+=("$d")
  fi
done < <(hooks_dev_dirs "$tmp/manifest.json")
hooks_write_extensions "$nixhub" "$NIXHUB_EXTENSIONS" "${dev_dirs[@]}"
# the located checkouts, for NIXHUB_PROJECT_DIR (from this run's check, else the last one)
resolved="$tmp/resolved"
[ -f "$resolved" ] || resolved="$NIXHUB_STATE_DIR/dev-projects.resolved"

hooks_build "$NIXHUB_EXTENSIONS" "$(nix eval --raw --impure --expr builtins.currentSystem)" > "$tmp/hooks" ||
  { cleanup; die "couldn't build the dev flakes' rebuild hooks (see the error above)"; }
hook_args=()
hooks_run pre "$tmp/hooks" "$tmp/manifest.json" "$resolved" || { cleanup; die "aborted before building"; }

# The generated flake wraps NixHub with the dev flakes' modules and choices.
build_args=(--flake "path:$NIXHUB_EXTENSIONS#$host" "${hook_args[@]}" "${extra_args[@]}")

case $action in
  build|dry-activate)
    cleanup
    exec nixos-rebuild "$action" "${build_args[@]}"
    ;;
  *)
    status=0
    sudo nixos-rebuild "$action" "${build_args[@]}" || status=$?
    # nixhubEnvrcs consumes this flag when it runs, but home-manager's
    # activation is skipped entirely when nothing in it changed - don't let
    # a leftover flag make a later plain nixos-rebuild look checked.
    rm -f "$NIXHUB_STATE_DIR/check-pending"
    if [ $status = 0 ]; then
      hooks_run post "$tmp/hooks" "$tmp/manifest.json" "$resolved" || status=$?
    fi
    cleanup
    exit $status
    ;;
esac

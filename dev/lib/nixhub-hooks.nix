# Common interface for NixHub rebuild hooks.
#
# A dev flake (dev/<project>/flake.nix) can hook into `rebuild` by exporting
#
#   nixhub.rebuildHook.<system> = (import ../../lib/nixhub-hooks.nix).mkRebuildHook {
#     inherit pkgs;
#     name = "my-project";     # namespace for its choices, presets and state
#     pre  = '' ... '';        # optional: runs before the system is built
#     post = '' ... '';        # optional: runs after a successful switch/boot/test
#   };
#
# and, optionally, `nixosModules.nixhub`: a NixOS module that rebuild adds to
# the host. That module receives `choices` (what the hooks chose, see `choose`
# below) as a module argument; with a plain `nixos-rebuild` it's `{ }`.
#
# Both steps default to doing nothing, so a hook only overrides what it needs.
# rebuild only loads dev flakes whose flake.nix mentions `rebuildHook`,
# `nixosModules.nixhub` or a `nixhub = ...` set, so ones without hooks cost
# nothing.
# rebuild (scripts/rebuild-hooks-lib.sh) loops over every dev flake listed in
# users/elliotscher/dev-projects.nix and runs the hooks it finds.
#
# Helpers available in `pre` / `post`:
#   say MSG...              print "rebuild: MSG" (to stderr)
#   ask QUESTION DEFAULT    yes/no prompt -> $answer; without a terminal it
#                           takes DEFAULT and says so
#   preset KEY              value given as `rebuild --set <name>.<KEY>=VALUE`
#                           (empty if not given)
#   choose KEY JSON         set choices.<name>.<KEY> = JSON for this build
#   rebuild_args ARG...     extra arguments for nixos-rebuild
#   eval_config_with CHOICES_JSON ATTR [nix eval args...]
#                           evaluate nixosConfigurations.<host>.ATTR as it would
#                           be with these choices (default: --raw)
#
# Environment:
#   NIXHUB                  the NixHub checkout
#   NIXHUB_HOST             host being rebuilt
#   NIXHUB_ACTION           switch | boot | test | build | dry-activate
#   NIXHUB_CURRENT_SYSTEM   the running system (/run/current-system unless testing)
#   NIXHUB_HOOK_STATE       a private, persistent state directory for this hook
#   NIXHUB_HOOK_INPUT       this dev flake's input name in the build, for
#                           nested overrides (`--override-input $NIXHUB_HOOK_INPUT/x ...`)
#   NIXHUB_PROJECT_DIR      the project's located checkout ("" if unknown)
{
  mkRebuildHook =
    {
      pkgs,
      name,
      pre ? "",
      post ? "",
      runtimeInputs ? [ ],
    }:
    pkgs.writeShellApplication {
      name = "nixhub-hook-${name}";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gawk
        pkgs.jq
      ]
      ++ runtimeInputs;
      text = ''
        NIXHUB_HOOK_NAME=${pkgs.lib.escapeShellArg name}

        say() { echo "rebuild: $*" >&2; }

        answer=""
        ask() {
          local hint reply
          if [ "$2" = yes ]; then hint="Y/n"; else hint="y/N"; fi
          if [ ! -t 0 ]; then
            answer=$2
            say "$1 -> $answer (no terminal to ask; rebuild --set $NIXHUB_HOOK_NAME.<key>=... to choose)"
            return
          fi
          while true; do
            read -r -p "rebuild: $1 [$hint] " reply
            case $reply in
              [yY]*) answer=yes; return ;;
              [nN]*) answer=no; return ;;
              "") answer=$2; return ;;
              *) say "answer y or n" ;;
            esac
          done
        }

        preset() {
          [ -f "''${NIXHUB_PRESETS:-}" ] || return 0
          awk -v k="$NIXHUB_HOOK_NAME.$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { if (v != "") print v }' "$NIXHUB_PRESETS"
        }

        choose() {
          jq . >/dev/null 2>&1 <<<"$2" || { say "choose $1: not JSON: $2"; return 1; }
          printf '%s\t%s\n' "$1" "$(jq -c . <<<"$2")" >> "$NIXHUB_HOOK_CHOICES"
        }

        rebuild_args() {
          printf '%s\0' "$@" >> "$NIXHUB_HOOK_ARGS"
        }

        eval_config_with() {
          local choices=$1 attr=$2 tmp rc=0
          shift 2
          tmp=$(mktemp -d)
          cp "$NIXHUB_EXTENSIONS/flake.nix" "$tmp/"
          if [ -f "$NIXHUB_EXTENSIONS/flake.lock" ]; then cp "$NIXHUB_EXTENSIONS/flake.lock" "$tmp/"; fi
          printf '%s\n' "$choices" > "$tmp/choices.json"
          [ $# -gt 0 ] || set -- --raw
          # the extensions flake (same lock, other choices) builds the hosts
          nix eval "$@" "path:$tmp#nixosConfigurations.\"$NIXHUB_HOST\".$attr" || rc=$?
          rm -rf "$tmp"
          return $rc
        }

        hook_pre() {
          :
          ${pre}
        }

        hook_post() {
          :
          ${post}
        }

        case "''${1:-}" in
          pre) mkdir -p "$NIXHUB_HOOK_STATE"; hook_pre ;;
          post) mkdir -p "$NIXHUB_HOOK_STATE"; hook_post ;;
          name) echo "$NIXHUB_HOOK_NAME" ;;
          *)
            echo "usage: nixhub-hook-$NIXHUB_HOOK_NAME pre|post|name (run by NixHub's rebuild)" >&2
            exit 2
            ;;
        esac
      '';
    };
}

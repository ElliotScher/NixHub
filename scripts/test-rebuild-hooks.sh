#!/usr/bin/env bash
# Tests for scripts/rebuild-hooks-lib.sh and the common hook interface
# (dev/lib/nixhub-hooks.nix): manifest -> dev dirs, the generated extensions
# flake, choice merging, arg collection, presets and pre/post running. Pure and
# sandboxable - run by the rebuild-hooks-logic flake check, which builds a real
# hook with mkRebuildHook and passes it as $HOOK_UNDER_TEST.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME"

# shellcheck source=rebuild-hooks-lib.sh
source "$script_dir/rebuild-hooks-lib.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

expect_eq() {
  [ "$2" = "$3" ] || fail "$1: expected '$3', got '$2'"
}

# --- manifest -> dev dirs ------------------------------------------------------
cat > "$tmp/manifest.json" <<'EOF'
{
  "searchRoot": "/x",
  "projects": {
    "owner/a": { "flake": "FRC/FRC-NI-Nix" },
    "owner/b": { "flake": "WPI/RBE-4540" },
    "owner/c": { "flake": "WPI/RBE-4540" },
    "owner/d": { "flake": "FRC/Robot-Code#systemcore" }
  }
}
EOF
expect_eq "dev dirs (unique, #shell stripped)" "$(hooks_dev_dirs "$tmp/manifest.json" | tr '\n' ' ')" \
  "FRC/FRC-NI-Nix FRC/Robot-Code WPI/RBE-4540 "
expect_eq "input name" "$(hooks_input_name "FRC/FRC-NI-Nix")" "dev-FRC-FRC-NI-Nix"
expect_eq "input name (odd chars)" "$(hooks_input_name "A b/c.d")" "dev-A-b-c-d"

# --- which dev flakes implement the interface ----------------------------------
mkflake() { mkdir -p "$tmp/f"; printf '%s\n' "$1" > "$tmp/f/flake.nix"; }
mkflake '{ outputs = _: { nixhub.rebuildHook = { }; }; }'
hooks_exports "$tmp/f/flake.nix" || fail "exports: nixhub.rebuildHook"
mkflake '{ outputs = _: { nixosModules.nixhub = { }; }; }'
hooks_exports "$tmp/f/flake.nix" || fail "exports: nixosModules.nixhub"
mkflake '{ outputs = _: { nixhub = { rebuildHook = { }; }; }; }'
hooks_exports "$tmp/f/flake.nix" || fail "exports: nixhub = {...}"
mkflake '{ outputs = _: { devShells = { }; }; } # use nixhub; NixHub dev shell; mynixhub = 1'
if hooks_exports "$tmp/f/flake.nix"; then fail "exports: a plain dev shell flake"; fi

# --- generated extensions flake -------------------------------------------------
ext="$tmp/ext"
mkdir -p "$ext"
echo stale > "$ext/flake.lock"
hooks_write_extensions /nix/hub "$ext" FRC/FRC-NI-Nix WPI/RBE-4540
[ ! -e "$ext/flake.lock" ] || fail "stale flake.lock should be removed"
expect_eq "fresh choices" "$(cat "$ext/choices.json")" "{}"
grep -qF 'dev-FRC-FRC-NI-Nix.url = "git+file:///nix/hub?dir=dev/FRC/FRC-NI-Nix";' "$ext/flake.nix" ||
  fail "extensions flake: FRC input missing"
grep -qF 'dev-WPI-RBE-4540.url = "git+file:///nix/hub?dir=dev/WPI/RBE-4540";' "$ext/flake.nix" ||
  fail "extensions flake: WPI input missing"
grep -q 'nixosModules.nixhub' "$ext/flake.nix" || fail "extensions flake: no nixosModules collection"
grep -qF 'nixhub.url = "git+file:///nix/hub";' "$ext/flake.nix" || fail "extensions flake: NixHub input missing"
grep -q 'nixosConfigurationsWith' "$ext/flake.nix" || fail "extensions flake: doesn't build the hosts"

# --- choice merging -------------------------------------------------------------
printf 'enable\ttrue\nlevel\t3\n' > "$tmp/lines1"
printf 'enable\tfalse\nmode\t{"a":[1,2]}\n' > "$tmp/lines2"
hooks_merge_choices "$ext/choices.json" proj-a "$tmp/lines1"
hooks_merge_choices "$ext/choices.json" other "$tmp/lines2"
expect_eq "merged choices" "$(jq -cS . "$ext/choices.json")" \
  '{"other":{"enable":false,"mode":{"a":[1,2]}},"proj-a":{"enable":true,"level":3}}'
: > "$tmp/empty"
hooks_merge_choices "$ext/choices.json" proj-a "$tmp/empty"
expect_eq "empty choices change nothing" "$(jq -r '."proj-a".level' "$ext/choices.json")" "3"

# --- project dir lookup ---------------------------------------------------------
printf 'owner/b\t/home/me/RBE\nowner/a\t/home/me/FRC-NI-Nix\n' > "$tmp/resolved"
expect_eq "project dir" "$(hooks_project_dir "$tmp/resolved" "$tmp/manifest.json" FRC/FRC-NI-Nix)" "/home/me/FRC-NI-Nix"
expect_eq "project dir (shared flake)" "$(hooks_project_dir "$tmp/resolved" "$tmp/manifest.json" WPI/RBE-4540)" "/home/me/RBE"
expect_eq "project dir (unknown)" "$(hooks_project_dir "$tmp/resolved" "$tmp/manifest.json" FRC/Robot-Code)" ""

# --- running a real mkRebuildHook hook -------------------------------------------
[ -n "${HOOK_UNDER_TEST:-}" ] || fail "HOOK_UNDER_TEST not set (run via the rebuild-hooks-logic check)"
hooks_write_extensions /nix/hub "$ext" FRC/FRC-NI-Nix
printf 'dev-FRC-FRC-NI-Nix\t%s\n' "$HOOK_UNDER_TEST" > "$tmp/hooks"

export NIXHUB=/nix/hub NIXHUB_HOST=testhost NIXHUB_ACTION=switch
export NIXHUB_STATE_DIR="$tmp/state" NIXHUB_EXTENSIONS="$ext" NIXHUB_PRESETS="$tmp/presets"
hooks_write_presets "$NIXHUB_PRESETS" "test-hook.mode=fast" "other.mode=slow" "test-hook.mode=faster"

hook_args=()
# stdin must reach the hook (it's the terminal for `ask`), not the hooks list
hooks_run pre "$tmp/hooks" "$tmp/manifest.json" "$tmp/resolved" <<<"from-stdin"

state="$NIXHUB_STATE_DIR/hooks/test-hook"
expect_eq "pre: choices" "$(jq -cS . "$ext/choices.json")" '{"test-hook":{"enable":true,"opts":{"x":1}}}'
expect_eq "pre: rebuild args" "${hook_args[*]}" "--override-input dev-FRC-FRC-NI-Nix/x path:/a b"
expect_eq "pre: arg with a space stays one arg" "${#hook_args[@]}" "3"
expect_eq "pre: last preset wins" "$(cat "$state/preset")" "faster"
expect_eq "pre: hook input env" "$(cat "$state/input")" "dev-FRC-FRC-NI-Nix"
expect_eq "pre: project dir env" "$(cat "$state/project")" "/home/me/FRC-NI-Nix"
expect_eq "pre: stdin is the caller's" "$(cat "$state/stdin")" "from-stdin"
expect_eq "pre: no-terminal ask takes the default" "$(cat "$state/asked")" "no"
[ ! -e "$state/post" ] || fail "post must not run during pre"

hooks_run post "$tmp/hooks" "$tmp/manifest.json" "$tmp/resolved" </dev/null
[ -e "$state/post" ] || fail "post didn't run"

# a failing step stops the loop
printf 'dev-FRC-FRC-NI-Nix\t%s\n' "$tmp/failing" > "$tmp/hooks-fail"
# shellcheck disable=SC2016 # a literal script
printf '#!/bin/sh\n[ "$1" = name ] && echo failing && exit 0\nexit 3\n' > "$tmp/failing"
chmod +x "$tmp/failing"
if hooks_run pre "$tmp/hooks-fail" "$tmp/manifest.json" "$tmp/resolved" 2>/dev/null </dev/null; then
  fail "a failing pre step should fail hooks_run"
fi

echo "rebuild hooks tests passed"

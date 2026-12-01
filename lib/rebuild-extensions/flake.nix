# Stand-in for the extensions flake that `rebuild` generates from the dev
# flakes (scripts/rebuild-hooks-lib.sh) and passes with
# --override-input rebuild-extensions. A plain `nixos-rebuild` or
# `nix flake check` gets this: no dev-flake modules, no choices.
{
  outputs = _: {
    choices = { };
    nixosModules = [ ];
    rebuildHooks = { };
  };
}

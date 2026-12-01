# `pkgs` is the flake's own nixpkgs instance (flake.nix), so the test sees the
# same allowUnfree / permittedInsecurePackages / overlays as the real hosts
# instead of a second copy of that config that can drift out of sync.
{ pkgs, inputs, home-manager }:

pkgs.testers.nixosTest {
  name = "nixhub-common-smoke-test";

  nodes.machine =
    { ... }:
    {
      _module.args.inputs = inputs;

      imports = [
        ../common/configuration.nix
        ../users/elliotscher/account.nix
        home-manager.nixosModules.home-manager
        inputs.nix-flatpak.nixosModules.nix-flatpak
      ];

      home-manager.useGlobalPkgs = true;
      home-manager.useUserPackages = true;
      home-manager.backupFileExtension = "backup";
      home-manager.extraSpecialArgs = { inherit inputs; };
      home-manager.users.elliotscher = import ../users/elliotscher/home.nix;
    };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.succeed("id elliotscher")
    machine.succeed("su - elliotscher -c 'command -v git'")
    machine.wait_for_unit("home-manager-elliotscher.service")
    machine.succeed("test -f /home/elliotscher/.config/git/config")
    machine.wait_for_unit("display-manager.service")
    machine.wait_for_unit("graphical.target")
  '';
}

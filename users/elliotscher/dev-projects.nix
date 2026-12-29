# Which devshell flake under dev/ each development project uses, so VS Code
# and the JetBrains IDEs (through their direnv plugins) get the same
# environment `nix develop` would give a terminal.
#
# Projects are identified by their git remote ("owner/repo", any URL form,
# case-insensitive) - never by path - so a project can be moved or renamed
# anywhere under `searchRoot` without touching this file. `rebuild` finds each
# one before switching and fails if a project is missing or cloned twice; the
# nixhubEnvrcs activation step in home.nix then writes `use nixhub <flake>`
# into each project's (globally git-ignored) .envrc.
#
# Optional per project: `shell = "<attr>";` picks a non-default devShell.
{
  searchRoot = "/home/elliotscher/Documents";

  projects = {
    "ElliotScher/WPI-RBE-4701" = { flake = "WPI/WPI-RBE-4701"; };
    "ElliotScher/WPI-RBE-4540" = { flake = "WPI/WPI-RBE-4540"; };
    "ElliotScher/WPI-RBE-4540-Final-Project" = { flake = "WPI/WPI-RBE-4540"; };
    "ElliotScher/WPI-Acadia-AI-E26" = { flake = "WPI/WPI-Acadia-AI-E26"; };
    # Database Systems I - Oracle SQL Developer for the WPI Oracle server.
    "ElliotScher/WPI-CS-3431" = { flake = "WPI/WPI-CS-3431"; };
    "ElliotScher/Metrology" = { flake = "Personal/Metrology"; };
    "ElliotScher/Portfolio" = { flake = "Personal/Portfolio"; };
    "ElliotScher/CodeCoach" = { flake = "FRC/CodeCoach"; };
    "Team-190/GompeiLearn" = { flake = "FRC/FRC-190/GompeiLearn"; };
    # build.gradle's Java toolchain asks for languageVersion 25.
    "Team-190/GompeiLib" = { flake = "FRC/FRC-190/Robot-Code"; shell = "systemcore"; };
    "Team-190/GompeiVision" = { flake = "FRC/FRC-190/GompeiVision"; };
    # Field toolsuite (hub + tools). Runs on Windows/Ubuntu; NixOS is dev only.
    "Team-190/GompeiField" = { flake = "FRC/FRC-190/GompeiField"; };
    # Camera capture, lens models and calibration library. Same setup as GompeiField.
    "Team-190/GompeiLens" = { flake = "FRC/FRC-190/GompeiLens"; };
    # The FPGA rewrite (checked out as FRC/GompeiVision-FPGA), not the CPU
    # pipeline above.
    "ElliotScher/GompeiVision-FPGA" = { flake = "FRC/GompeiVision-FPGA"; };
    "ElliotScher/Micnote" = { flake = "Personal/Micnote"; };
    # GaitLib CVT swerve vendordep (WPILib 2026 C++, JDK 17).
    "Quantum-Wind/GaitLib" = { flake = "WPI/GaitLib"; };
    # FRC robot tools (frc-windows VM: official NI DS + Phoenix Tuner X); its dev
    # flake also carries the NixHub system module and rebuild hook.
    "ElliotScher/FRC-NI-Nix" = { flake = "FRC/FRC-NI-Nix"; };
    # The `wpilib` launcher for robot projects, which home.nix installs.
    "ElliotScher/WPILib-NixOS" = { flake = "FRC/WPILib-NixOS"; };
    # 2k26-Robot-Code / 2k26-SystemCore-Alpha deliberately have no devshell:
    # the `wpilib` launcher picks their JDK by WPILib version.
  };
}

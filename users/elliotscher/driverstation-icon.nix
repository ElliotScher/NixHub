{ pkgs, lib, wpilib-nixos, archive ? null }:

# The FIRST Driver Station's own icon, as a PNG. It ships no icon file, and its
# license doesn't allow redistributing it, so rather than committing a copy
# this digs the icon out of the official download at build time.
#
# Follows the newest Driver Station that wpilib-nixos knows of. The icon is
# found by its format (the embedded .ico with the most sizes), not by offset or
# hash, so a new one is picked up by itself. If none is found, the build warns
# and uses the WPILib icon instead of failing. Only a failed download can still
# break it: drop the icon override in home.nix if that ever happens.
let
  inherit (import "${wpilib-nixos}/nix/versions.nix" { inherit lib; }) versions;
  newest = lib.last (builtins.sort (a: b: builtins.compareVersions a b < 0)
    (lib.attrNames (lib.filterAttrs (_: spec: spec ? tools.DriverStation) versions)));
  tools = import "${wpilib-nixos}/nix/tools.nix" {
    inherit pkgs;
    version = newest;
    spec = versions.${newest};
  };
  inherit (pkgs.callPackage "${wpilib-nixos}/nix/tool-meta.nix" { }) wpilibIcon;

  extract = pkgs.writeText "extract-ico.py" ''
    import re, struct, sys

    PNG = b"\x89PNG\r\n\x1a\n"
    best = None
    for path in sys.argv[2:]:
        data = open(path, "rb").read()
        for m in re.finditer(re.escape(b"\x00\x00\x01\x00"), data):
            base = m.start()
            if base + 6 > len(data):
                continue
            count = struct.unpack_from("<H", data, base + 4)[0]
            if not 1 <= count <= 32 or base + 6 + 16 * count > len(data):
                continue
            images = []
            for i in range(count):
                size, offset = struct.unpack_from("<II", data, base + 6 + 16 * i + 8)
                image = data[base + offset:base + offset + size]
                if offset < 6 + 16 * count or len(image) != size:
                    break
                if image.startswith(PNG) and size > 24:
                    images.append((struct.unpack_from(">I", image, 16)[0], image))
                elif not image.startswith(b"\x28\x00\x00\x00"):
                    break
            else:
                if images:
                    width, image = max(images)
                    if best is None or (count, width) > best[:2]:
                        best = (count, width, image)
    if best is None:
        sys.exit("no embedded icon found")
    open(sys.argv[1], "wb").write(best[2])
  '';
in
pkgs.runCommand "first-driverstation-icon.png" {
  nativeBuildInputs = [ pkgs.python3 pkgs.librsvg pkgs.imagemagick ];
  src = if archive != null then archive else tools.driverstation.src;
} ''
  mkdir contents
  if tar xf "$src" -C contents \
    && find contents -type f -print0 | xargs -0 python3 -I ${extract} icon.png \
    && magick identify icon.png; then
    cp icon.png $out
  else
    echo "warning: no icon found in the FIRST Driver Station; using the WPILib icon" >&2
    rsvg-convert -w 256 -h 256 --keep-aspect-ratio ${wpilibIcon} -o $out
  fi
''

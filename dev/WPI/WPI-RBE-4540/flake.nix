{
  description = "WPI-RBE-4540 ROS 2 (Jazzy) Development Flake";

  inputs = {
    nix-ros-overlay.url = "github:lopsided98/nix-ros-overlay/master";
    nixpkgs.follows = "nix-ros-overlay/nixpkgs";
  };
  outputs = { self, nix-ros-overlay, nixpkgs }:
    nix-ros-overlay.inputs.flake-utils.lib.eachDefaultSystem (system:
      let
        # Kinova Gen3 lite (final project, real arm) fixes for the released
        # ros2_kortex 0.2.6 packages:
        #  - kortex-driver: its CMakeLists.txt FetchContent-downloads Kinova's
        #    prebuilt API zip at configure time, which the Nix build sandbox
        #    can't do. Fetch it as a fixed-output derivation and point
        #    FetchContent at it instead.
        #  - kortex-description: 0.2.6's gen3_lite `load_arm` macro is missing
        #    the `gripper` param that kortex_robot.xacro passes it, so xacro
        #    fails to generate the robot description at all (same bug as the
        #    apt package; fixed upstream on the jazzy branch, but that branch's
        #    description also adds velocity interfaces the 0.2.6 driver doesn't
        #    export, so patch the one line instead of switching branches).
        #    The file has CRLF line endings, hence the sed with `\r\?`.
        #  - kinova-gen3-lite-moveit-config: drop moveit-setup-assistant (the
        #    config-generator GUI, never used at runtime and not in the binary
        #    cache, so it would otherwise build from source).
        kinovaFix = final: prev: {
          rosPackages = prev.rosPackages // {
            jazzy = prev.rosPackages.jazzy.overrideScope (rfinal: rprev: {
              kortex-driver = rprev.kortex-driver.overrideAttrs (old: {
                cmakeFlags = (old.cmakeFlags or [ ]) ++ [
                  "-DFETCHCONTENT_SOURCE_DIR_KINOVA_BINARY_API=${final.fetchzip {
                    url = "https://artifactory.kinovaapps.com:443/artifactory/generic-public/kortex/API/2.5.0/linux_x86-64_x86_gcc.zip";
                    sha256 = "0izma2q5k5kfqx4xbvfrzw6bmwk5sdl0pdg3jlni4km8f2shrxgr";
                    stripRoot = false;
                  }}"
                ];
              });
              kortex-description = rprev.kortex-description.overrideAttrs (old: {
                postPatch = (old.postPatch or "") + ''
                  sed -i 's/^\(\s*\)gripper_joint_name\r\?$/\1gripper:=gen3_lite_2f\n&/' \
                    arms/gen3_lite/6dof/urdf/gen3_lite_macro.xacro
                  grep -q "gripper:=gen3_lite_2f" arms/gen3_lite/6dof/urdf/gen3_lite_macro.xacro
                '';
              });
              kinova-gen3-lite-moveit-config = rprev.kinova-gen3-lite-moveit-config.overrideAttrs (old: {
                propagatedBuildInputs = builtins.filter
                  (p: (p.pname or "") != "ros-jazzy-moveit-setup-assistant")
                  (old.propagatedBuildInputs or [ ]);
              });
            });
          };
        };

        pkgs = import nixpkgs {
          inherit system;
          overlays = [ nix-ros-overlay.overlays.default kinovaFix ];
          # ur-description's package.xml lists BSD-3 plus an "unknown" license,
          # which nixpkgs treats as unfree. Allowed by name, not wholesale.
          config.allowUnfreePredicate = pkg:
            builtins.elem (nixpkgs.lib.getName pkg) [ "ros-jazzy-ur-description" ];
        };

        # `pkgs.colcon` (ROS-overlaid) already bundles colcon-ros, -cmake,
        # -mixin and -argcomplete, so it alone is enough to discover and
        # build ament packages. `colcon-cd` is the one extension that can't
        # be added to it: in nix-ros-overlay's package set, colcon-cd pulls
        # in colcon-package-information, which resolves to a *different*
        # `colcon-core` build (pinned to an older `empy` for ROS ament
        # compatibility) than the one colcon-cd depends on directly -
        # nixpkgs then refuses to build it as a duplicate-package conflict.
        # A plain (non-ROS-overlaid) nixpkgs has no such pin, so colcon-cd
        # is pulled from there instead, as its own self-contained package -
        # it doesn't need to share a closure with `pkgs.colcon` to work.
        pkgsPlain = import nixpkgs { inherit system; };

        # The upstream colcon mixins (release, debug, ccache, lld, ...),
        # pinned instead of fetched imperatively via `colcon mixin add` +
        # `update` (which write network-fetched state into ~/.colcon).
        # colcon-mixin reads any directory on COLCON_MIXIN_PATH directly, so
        # pointing it at this store path is enough - no repository
        # registration step needed.
        colconMixinRepo = pkgsPlain.fetchFromGitHub {
          owner = "colcon";
          repo = "colcon-mixin-repository";
          rev = "7558e35befbff0d88d9b8f701b3ab1b073cbcaba"; # default branch HEAD, 2025-11-07
          hash = "sha256-VWLI/FtHROcndI0D6kiQ7PupKsOvAcUXB6G6nqcMjx0=";
        };

        shellBanner = import ../../lib/shell-banner.nix;

        # Qt5 plugin search path (platforms/xcb, wayland, svg icons, ...)
        # for any Qt5 GUI node built locally in a workspace (e.g. a
        # colcon-rebuilt turtlesim_node, following the "modifying
        # turtlesim" tutorial). A prebuilt Nix package like
        # rosPackages.jazzy.turtlesim gets this baked into its own
        # `makeCWrapper`-generated executable at build time via
        # `wrapQtAppsHook`, but a plain colcon/cmake build has no such
        # wrapping - without QT_PLUGIN_PATH set in the environment it runs
        # in, Qt can't find the "xcb" platform plugin and aborts on
        # startup. Same qt5 packages and relative plugin prefix
        # (`qtPluginPrefix`) that wrapQtAppsHook itself would use.
        qt5PluginPath = pkgs.lib.concatMapStringsSep ":"
          (pkg: "${pkg}/${pkgs.qt5.qtbase.qtPluginPrefix}") [
            pkgs.qt5.qtbase
            pkgs.qt5.qtsvg.bin
            pkgs.qt5.qtdeclarative.bin
            pkgs.qt5.qtwayland.bin
          ];
      in {
        devShells = rec {
          rbe-4540-ros2 = pkgs.mkShell {
            name = "rbe-4540-ros2";
            packages = [
              pkgs.neovim
              pkgs.colcon
              pkgsPlain.python3Packages.colcon-cd
              pkgs.eigen # the actual Eigen3 headers - a plain nixpkgs
                # library, not a ROS package, so it isn't in rosPackages.jazzy
                # at all. Needed by any node that does `#include <Eigen/...>`
                # (e.g. custom_cpp_srvcli's grasp-matrix server).
              pkgs.pcl # the actual PCL (Point Cloud Library) headers/libs -
                # the C++ equivalent of the class-provided libpcl-dev, for any
                # node that does `#include <pcl/...>` directly (rather than
                # going through a ROS message conversion layer).
              pkgs.librealsense # plain nixpkgs build (not ROS-overlaid) -
                # gives `realsense-viewer` (GUI) and `rs-enumerate-devices`/
                # `rs-fw-update` (CLI) for checking the D405 is detected and
                # streaming before debugging it through ROS. The driver node
                # itself (below) pulls in its own librealsense2 build via
                # rosPackages.jazzy, so this is purely for standalone
                # diagnostics. Needs the camera's udev rules installed
                # system-wide (services.udev.packages in the host's NixOS
                # config) for non-root USB access - see the shellHook check
                # below.
              (with pkgs.rosPackages.jazzy; buildEnv {
                paths = [
                  desktop # ros-base + rviz2 + rqt + demos/tutorials
                  rviz2
                  rqt
                  demo-nodes-cpp
                  ament-cmake-core.out # workaround: nix-ros-overlay only
                    # propagates the `dev` output (a no-op marker) of this
                    # package, not `out` (which holds the actual
                    # ament_cmake_coreConfig.cmake), so find_package() fails
                    # without it explicitly listed here.
                  python-cmake-module # needed at CMake configure time by
                    # rosidl_generate_interfaces (e.g. turtlesim's own .msg/
                    # .srv), but not pulled in transitively by `desktop`.
                  eigen3-cmake-module # ament/CMake glue package (rosdep key
                    # `eigen3_cmake_module`) that provides an
                    # ament_cmake-compatible Eigen3Config.cmake wrapping the
                    # plain `pkgs.eigen` above - required by any package
                    # whose CMakeLists.txt does
                    # `find_package(eigen3_cmake_module REQUIRED)` +
                    # `find_package(Eigen3 REQUIRED)`.
                  sensor-msgs # C++ (rclcpp) message definitions for sensor
                    # data (PointCloud2, Image, LaserScan, ...) - the C++
                    # counterpart of the class-provided
                    # ros-jazzy-sensor-msgs-py.
                  tf2-ros # C++ (rclcpp) tf2 buffer/listener/broadcaster -
                    # the C++ counterpart of the class-provided
                    # ros-jazzy-tf2-ros-py.
                 turtlesim

                 # HW4 (rbe4540-gazebo-sim submodule + its ros2_robotiq_gripper
                 # nested submodule): Gazebo scene, MoveIt, UR arm/driver, and
                 # ros2_control stack. None of these are pulled in by `desktop`
                 # - every one below is `find_package()`d or `exec_depend`ed by
                 # some package.xml/CMakeLists.txt under HW4/ros2_ws/src.
                 controller-interface     # robotiq_controllers (custom
                   # ros2_control plugin for the gripper's activation
                   # controller)
                 controller-manager       # spawns/manages controllers at
                   # runtime (ur_sim_control.launch.py)
                 ros2-control             # <ros2_control> URDF/xacro tag
                   # support (ur_gz.ros2_control.xacro)
                 ros2-controllers         # joint_trajectory_controller,
                   # forward_command_controller, etc. (config/ur_controllers_w_gripper.yaml)
                 joint-state-broadcaster
                 joint-state-publisher-gui
                 parallel-gripper-controller
                 gz-ros2-control          # GazeboSimROS2ControlPlugin /
                   # GazeboSimSystem - the URDF plugin bridging Gazebo to
                   # ros2_control
                 ros-gz-sim               # Gazebo Sim itself, launched via
                   # ros_gz_sim's launch helpers
                 ros-gz-bridge            # ROS<->Gazebo topic bridge,
                   # including the palm camera image/camera_info bridge
                 control-msgs
                 moveit-msgs
                 moveit-configs-utils
                 moveit-ros-move-group
                 moveit-servo
                 ur-description
                 ur-controllers
                 ur-moveit-config
                 ur-robot-driver
                 cv-bridge                # ROS Image <-> OpenCV conversion,
                   # used directly in ur_move_merlab/simple_run.py's palm
                   # camera callback

                 # Final project: Intel RealSense D405 (wrist/eye-in-hand
                 # depth camera) driver stack.
                 realsense2-camera        # realsense2_camera_node - publishes
                   # /camera/.../color, depth, and aligned point cloud
                   # topics; bundles its own librealsense2 build.
                 realsense2-camera-msgs   # Metadata/extrinsics messages
                   # published alongside the image/point cloud topics above.
                 realsense2-description   # URDF/xacro for the D405, for
                   # mounting it on the UR arm's end effector in rviz2/tf2.

                 # Final project: Kinova Gen3 lite arm (real robot + Gazebo),
                 # see kinovaFix above for the patches.
                 kortex-driver            # ros2_control hardware plugin
                   # (KortexMultiInterfaceHardware) talking to the arm at
                   # 192.168.1.10.
                 kortex-description       # Gen3 lite + 2F gripper URDF/xacro.
                 kinova-gen3-lite-moveit-config # robot.launch.py: driver +
                   # controllers + move_group.
                 picknik-twist-controller # spawned by robot.launch.py.
                 picknik-reset-fault-controller # spawned by robot.launch.py
                   # on real hardware.
                 pcl-conversions          # cvproc (PCL <-> PointCloud2).
                 tf2-eigen                # cvproc.
                 pkgs.python3Packages.scipy # kinova_sim's multiview_capture.py
                   # / grasp_executor.py (Rotation); same python3 as the ROS
                   # env, so it lands on the same PYTHONPATH as numpy.
                ];
              })
            ];

            shellHook = ''
              # `ls -l` of any connected serial/USB robot hardware, and their
              # perms - handy since NixOS grants /dev/ttyUSB*, /dev/ttyACM*
              # access via a system-level group (see below), not a package.
              alias lsdev="ls -l /dev/ttyUSB* /dev/ttyACM* 2>/dev/null"

              # gz-transport (Gazebo Sim's pub/sub/service layer, separate
              # from ROS 2's own DDS discovery) picks a network interface for
              # its UDP multicast discovery by looking at the default route -
              # on a laptop whose only non-loopback interface is Wi-Fi, that's
              # the Wi-Fi NIC. Campus/enterprise Wi-Fi (eduroam-style AP
              # client isolation, IGMP snooping) commonly drops multicast
              # between processes on the *same* host, so `gz sim server`,
              # `gz sim gui`, and the `ros_gz_sim create`/spawner nodes never
              # discover each other's services - gui sits on a black/frozen
              # window forever waiting for a `/world/<name>/create` service
              # that's actually right there on localhost. Pinning discovery
              # to loopback sidesteps the Wi-Fi path entirely; a single
              # machine's local Gazebo dev workflow never needs multicast to
              # leave the box anyway.
              export GZ_IP=127.0.0.1

              # Snapshot of the env vars a workspace overlay touches, taken
              # before any workspace is sourced - so switching between
              # workspaces later can restore this baseline first instead of
              # stacking one workspace's overlay on top of another's.
              for _v in AMENT_PREFIX_PATH CMAKE_PREFIX_PATH PATH PYTHONPATH LD_LIBRARY_PATH PKG_CONFIG_PATH GZ_SIM_RESOURCE_PATH; do
                export "_ros_pristine_$_v=''${!_v}"
              done
              unset _v

              # colcon_cd: the shell function itself, plus its bash tab
              # completion, and colcon's own bash tab completion
              # (register-python-argcomplete). Unlike Ubuntu's
              # `/usr/share/...` paths, these come from the colcon-cd and
              # colcon-argcomplete packages' own store outputs. argcomplete
              # is read from the ROS-overlaid pkgs since that's the build
              # already embedded in pkgs.colcon's closure above.
              source ${pkgsPlain.python3Packages.colcon-cd}/share/colcon_cd/function/colcon_cd.sh
              source ${pkgsPlain.python3Packages.colcon-cd}/share/colcon_cd/function/colcon_cd-argcomplete.bash
              source ${pkgs.python3Packages.colcon-argcomplete}/share/colcon_argcomplete/hook/colcon-argcomplete.bash

              # colcon mixins (e.g. `colcon build --mixin release`), pinned
              # via colconMixinRepo above instead of `colcon mixin add` +
              # `update` writing state into ~/.colcon.
              export COLCON_MIXIN_PATH="${colconMixinRepo}"

              # See qt5PluginPath above - lets a locally-built Qt5 GUI node
              # (turtlesim_node and friends) find its platform/svg/wayland
              # plugins at runtime, same as a Nix-packaged one already can.
              export QT_PLUGIN_PATH="${qt5PluginPath}"

              # Prompt for the domain ID each time, defaulting to 42 on a
              # bare Enter - or falling back silently when stdin isn't a
              # terminal (e.g. `nix develop -c <cmd>`), since read has
              # nothing to prompt against there.
              if [ -t 0 ]; then
                read -rp "ROS_DOMAIN_ID [42]: " _ros_domain_id
                export ROS_DOMAIN_ID="''${_ros_domain_id:-42}"
                unset _ros_domain_id
              else
                export ROS_DOMAIN_ID=42
              fi

              ${shellBanner {
                title = "Welcome to the WPI-RBE-4540 ROS 2 (Jazzy) Development Environment";
                subtitle = "desktop + rviz2 + rqt + colcon";
              }}
              export -f center # so it's still usable from _ros_ws_autosource
                # below when that runs in a child shell (e.g. `nix develop -c
                # bash -c '...'`), not just this same interactive process.
              center "ROS_DOMAIN_ID: $ROS_DOMAIN_ID"
              echo ""

              # Unlike Ubuntu (`sudo usermod -aG dialout $USER`), serial/USB
              # device access on NixOS is granted via extraGroups in the host's
              # system config, so it can't be fixed from inside this project
              # flake - just flag it if it's missing.
              if id -nG "$USER" | grep -qw dialout; then
                center "Serial/USB device access (dialout group): OK"
              else
                center "WARNING: not in the 'dialout' group - can't access"
                center "/dev/ttyUSB*, /dev/ttyACM* (robot hardware) yet."
                center "Add it via users.users.<you>.extraGroups in your"
                center "host's NixOS configuration.nix, then rebuild+switch."
              fi

              # The RealSense D405's udev rules (MODE 0666 + TAG+="uaccess",
              # so any logged-in user gets access via systemd-logind - no
              # group needed) have to be installed system-wide via
              # services.udev.packages in the host's NixOS config, same
              # reason as the dialout check above - this project flake can't
              # install them itself. Heuristic check: grep the live,
              # merged udev rules directory for the vendor string instead of
              # looking for a specific file name, since NixOS doesn't
              # preserve each package's rule file name there.
              if grep -rlq "RealSense" /etc/udev/rules.d 2>/dev/null; then
                center "RealSense D405 udev rules: OK"
              else
                center "WARNING: RealSense udev rules not found in"
                center "/etc/udev/rules.d - the D405 will only open as root."
                center "Add services.udev.packages = [ pkgs.librealsense ];"
                center "to your host's NixOS configuration.nix, then"
                center "rebuild+switch."
              fi

              # `ros2` is a Nix-generated wrapper that unconditionally
              # re-prepends this environment's AMENT_PREFIX_PATH (and
              # PYTHONPATH/PATH/CMAKE_PREFIX_PATH/...) ahead of whatever a
              # sourced workspace overlay already exported, on every
              # invocation. So `ros2 run`/`ros2 pkg` can never see a
              # locally-rebuilt package that shares a name with one already
              # in this shell (e.g. rebuilding turtlesim in a *_ws to
              # follow the "modifying turtlesim" tutorial) - the
              # Nix-provided one always wins, silently.
              #
              # The wrapper's real Python entry point underneath - the file
              # nixpkgs' `makeWrapper` conventionally names
              # `.<executable-name>-wrapped`, sitting next to the wrapper
              # script in the same output - does no such re-prepending
              # itself; it only extends sys.path for its own dependencies.
              # Calling that directly skips just the offending step and
              # nothing else (ROS_DOMAIN_ID, RMW config, etc. are
              # untouched), so a local overlay's package correctly takes
              # priority.
              #
              # CAVEAT: `.<name>-wrapped` is a private nixpkgs
              # implementation convention, not a public API - it has been
              # stable for years, but a future nix-ros-overlay/nixpkgs
              # update could change it. The check below verifies the file
              # exists before relying on it, and falls back to the normal
              # (shadowing-prone) `ros2` with an explicit warning instead
              # of failing silently if that ever happens.
              _ros2cli_inner="${pkgs.rosPackages.jazzy.ros2cli}/bin/.ros2-wrapped"
              if [ -x "$_ros2cli_inner" ]; then
                ros2() { "${pkgs.rosPackages.jazzy.ros2cli}/bin/.ros2-wrapped" "$@"; }
                export -f ros2
              else
                center "WARNING: ros2's unwrapped entry point was not"
                center "found at the expected path - nixpkgs' internal"
                center "wrapper naming convention likely changed."
                center "'ros2 run'/'ros2 pkg' will now NOT see"
                center "locally-rebuilt packages that share a name with"
                center "one already in this shell (e.g. an overlaid"
                center "turtlesim) - the Nix-provided one will silently"
                center "win instead."
                center "Workaround: run the built executable directly,"
                center "e.g. ./install/<pkg>/lib/<pkg>/<node>, after"
                center "sourcing install/setup.bash."
                center "To fix: find the new unwrapped entry point (check"
                center "\$(dirname \$(readlink -f \$(command -v ros2)))"
                center "for a hidden file next to ros2) and update"
                center "_ros2cli_inner in this flake's shellHook."
              fi
              unset _ros2cli_inner
              echo ""

              # Auto-source a workspace overlay (install/setup.bash, falling
              # back to install/local_setup.bash) whenever $PWD is a
              # directory ending in `_ws` - not just at shell entry, but on
              # every `cd`, via PROMPT_COMMAND, so hopping between different
              # assignments' workspaces in one shell just works. Each switch
              # restores the pristine snapshot from above first, so unrelated
              # workspaces' overlays don't stack on top of each other.
              echo ""
              _ros_ws_autosource() {
                [ "$PWD" = "''${_ros_ws_last_pwd:-}" ] && return
                _ros_ws_last_pwd="$PWD"

                local _v _pv
                for _v in AMENT_PREFIX_PATH CMAKE_PREFIX_PATH PATH PYTHONPATH LD_LIBRARY_PATH PKG_CONFIG_PATH GZ_SIM_RESOURCE_PATH; do
                  _pv="_ros_pristine_$_v"
                  export "$_v=''${!_pv}"
                done

                case "$PWD" in
                  *_ws)
                    center "Workspace detected - sourcing its overlay..."
                    if [ -f install/setup.bash ]; then
                      if source install/setup.bash; then
                        center "Sourced $PWD/install/setup.bash"
                      else
                        center "install/setup.bash failed - build it with"
                        center "'colcon build --symlink-install', then source"
                        center "it manually with 'source install/setup.bash'"
                      fi
                    elif [ -f install/local_setup.bash ]; then
                      if source install/local_setup.bash; then
                        center "Sourced $PWD/install/local_setup.bash"
                      else
                        center "install/local_setup.bash failed - build it with"
                        center "'colcon build --symlink-install', then source it"
                        center "manually with 'source install/local_setup.bash'"
                      fi
                    else
                      center "No install/setup.bash yet - build it with"
                      center "'colcon build --symlink-install', then source it"
                      center "manually with 'source install/setup.bash'"
                    fi

                    # Gazebo Sim resolves `model://<pkg_name>/...` mesh URIs
                    # (e.g. ros2_robotiq_gripper's `model://robotiq_description/
                    # meshes/...`) by scanning GZ_SIM_RESOURCE_PATH for a
                    # directory literally named <pkg_name> - ament's own
                    # AMENT_PREFIX_PATH/install/setup.bash overlay above
                    # doesn't feed that search path, so without this a
                    # colcon-built package's own meshes fail to load in the
                    # GUI (physics/collision are unaffected - visual only).
                    # Built from $PWD, not a hardcoded absolute path, so it
                    # follows wherever this workspace happens to be cloned/
                    # rebuilt, and works for any locally-built package with
                    # meshes, not just robotiq_description.
                    local _share_dir
                    for _share_dir in install/*/share; do
                      [ -d "$_share_dir" ] || continue
                      case ":''${GZ_SIM_RESOURCE_PATH:-}:" in
                        *":$PWD/$_share_dir:"*) ;;
                        *) export GZ_SIM_RESOURCE_PATH="''${GZ_SIM_RESOURCE_PATH:+$GZ_SIM_RESOURCE_PATH:}$PWD/$_share_dir" ;;
                      esac
                    done
                    unset _share_dir
                    ;;
                esac
              }
              export -f _ros_ws_autosource
              PROMPT_COMMAND="_ros_ws_autosource''${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
              _ros_ws_autosource

              # rviz2 needs no nixGL/OpenGL wrapper here: NixOS wires up
              # /run/opengl-driver system-wide, unlike plain Ubuntu+Nix setups.
              echo ""
              center "You can run your project using:"
              center "colcon build --symlink-install"
              center "rviz2"
              center "lsdev   (list connected serial/USB robot hardware)"
              center "realsense-viewer   (check the D405 is detected/streaming)"
              center "colcon_cd <pkg>   (cd into a package, tab-completes)"
              center "colcon build --mixin release   (or debug, ccache, ...)"
              center "cd into any *_ws dir - its overlay auto-sources"
              echo "$BAR"
            '';
          };
          default = rbe-4540-ros2;
        };
      });
  nixConfig = {
    extra-substituters = [ "https://ros.cachix.org" ];
    extra-trusted-public-keys = [ "ros.cachix.org-1:dSyZxI8geDCJrwgvCOHDoAfOm5sV1wCPjBkKL+38Rvo=" ];
  };
}

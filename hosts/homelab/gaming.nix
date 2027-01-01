# Headless Moonlight game streaming via Games on Whales (Wolf).
# Streams Steam Big Picture / RetroArch on demand to Moonlight clients (e.g. Apple TV).
{ config, pkgs, ... }:

let
  nvidiaPkg = config.hardware.nvidia.package;

  # Self-contained FHS-style /usr/nvidia directory (dereferenced copies, no dangling
  # /nix/store symlinks) mounted into Wolf and its child Steam containers.
  wolfNvidiaVol = pkgs.runCommand "wolf-nvidia-vol" { } ''
    mkdir -p $out/lib $out/lib32 \
      $out/share/vulkan/icd.d \
      $out/share/vulkan/implicit_layer.d \
      $out/share/glvnd/egl_vendor.d \
      $out/share/egl/egl_external_platform.d

    cp -rL --no-preserve=mode ${nvidiaPkg}/lib/. $out/lib/
    if [ -d "${nvidiaPkg.lib32}/lib" ]; then
      cp -rL --no-preserve=mode ${nvidiaPkg.lib32}/lib/. $out/lib32/
    fi
    # libnvrtc is needed by GStreamer's cudaconvertscale for NVENC encoding.
    cp -rL --no-preserve=mode ${pkgs.cudaPackages.cuda_nvrtc.lib}/lib/. $out/lib/

    for dir in share/vulkan/icd.d share/vulkan/implicit_layer.d share/glvnd/egl_vendor.d share/egl/egl_external_platform.d; do
      if [ -d "${nvidiaPkg}/$dir" ]; then
        cp -rL --no-preserve=mode "${nvidiaPkg}/$dir/." "$out/$dir/"
      fi
    done

    # Strip host /nix/store/.../lib/ prefixes in ICD/EGL JSONs so container LD_LIBRARY_PATH resolves them.
    chmod -R u+w $out/share
    find $out/share -name '*.json' -exec sed -i -E 's|/nix/store/[^/]+/lib/||g' {} +
  '';
in
{
  boot.kernelModules = [
    "uinput"
    "uhid"
  ];

  # Allow Wolf to create virtual Xbox/PlayStation/Nintendo gamepads.
  services.udev.extraRules = ''
    KERNEL=="uinput", SUBSYSTEM=="misc", MODE="0660", GROUP="input", OPTIONS+="static_node=uinput", TAG+="uaccess"
    KERNEL=="uhid", GROUP="input", MODE="0660", TAG+="uaccess"

    KERNEL=="hidraw*", ATTRS{name}=="Wolf PS5 (virtual) pad", GROUP="root", MODE="0660", ENV{ID_SEAT}="seat9"
    SUBSYSTEMS=="input", ATTRS{name}=="Wolf X-Box One (virtual) pad", GROUP="root", MODE="0660", ENV{ID_SEAT}="seat9"
    SUBSYSTEMS=="input", ATTRS{name}=="Wolf PS5 (virtual) pad", GROUP="root", MODE="0660", ENV{ID_SEAT}="seat9"
    SUBSYSTEMS=="input", ATTRS{name}=="Wolf gamepad (virtual) motion sensors", GROUP="root", MODE="0660", ENV{ID_SEAT}="seat9"
    SUBSYSTEMS=="input", ATTRS{name}=="Wolf Nintendo (virtual) pad", GROUP="root", MODE="0660", ENV{ID_SEAT}="seat9"
  '';

  virtualisation.oci-containers.containers.wolf = {
    image = "ghcr.io/games-on-whales/wolf:stable";
    autoStart = true;
    environment = {
      TZ = "Pacific/Auckland";
      WOLF_RENDER_NODE = "/dev/dri/renderD128";
      NVIDIA_DRIVER_VOLUME_NAME = "${wolfNvidiaVol}";
      HOST_APPS_STATE_FOLDER = "/var/lib/wolf";
      WOLF_CFG_FILE = "/var/lib/wolf/cfg/config.toml";
    };
    volumes = [
      "/var/lib/wolf:/var/lib/wolf:rw"
      "/var/run/docker.sock:/var/run/docker.sock:rw"
      "/dev:/dev:rw"
      "/run/udev:/run/udev:rw"
      "${wolfNvidiaVol}:/usr/nvidia:ro"
    ];
    extraOptions = [
      "--network=host"
      "--device-cgroup-rule=c 13:* rmw"
      "--device=/dev/uinput"
      "--device=/dev/uhid"
      "--device=/dev/dri"
      "--device=/dev/nvidia0"
      "--device=/dev/nvidiactl"
      "--device=/dev/nvidia-modeset"
      "--device=/dev/nvidia-uvm"
      "--device=/dev/nvidia-uvm-tools"
      "--device=/dev/nvidia-caps/nvidia-cap1"
      "--device=/dev/nvidia-caps/nvidia-cap2"
    ];
  };

  systemd.tmpfiles.rules = [
    "d /var/lib/wolf 0755 root root -"
  ];

  # Moonlight streaming ports (LAN).
  networking.firewall = {
    allowedTCPPorts = [
      47984 # Moonlight HTTPS
      47989 # Moonlight HTTP
      48010 # Moonlight RTSP
    ];
    allowedUDPPorts = [
      47998 # Moonlight Video
      47999 # Moonlight Control
      48000 # Moonlight Audio
      48002 # Moonlight Mic
      48010 # Moonlight RTSP
    ];
    allowedUDPPortRanges = [
      {
        from = 48100;
        to = 48110;
      }
      {
        from = 48200;
        to = 48210;
      }
    ];
  };
}

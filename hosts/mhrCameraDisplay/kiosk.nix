# Fullscreen 2x2 camera wall from boot. mhrLab stitches the four substreams
# into a single RTSP feed; mpv decodes and draws it straight to KMS/DRM.
{ pkgs, ... }:

let
  streamHost = "192.168.0.200";
  streamPort = "8556";
  streamUrl = "rtsp://${streamHost}:${streamPort}/cam_wall";

  waitForStreams = pkgs.writeShellScript "wait-for-streams" ''
    for _ in $(seq 1 60); do
      if ${pkgs.coreutils}/bin/timeout 2 ${pkgs.bash}/bin/bash -c "cat < /dev/null > /dev/tcp/${streamHost}/${streamPort}" 2>/dev/null; then
        exit 0
      fi
      sleep 2
    done
    echo "${streamHost}:${streamPort} unreachable after two minutes" >&2
    exit 1
  '';

  # The tiled 1280x960 stream is squashed 16:9; GPU aspect override stretches
  # it to fullscreen with no CPU scaling.
  wall = pkgs.writeShellScript "camera-wall" ''
    exec ${pkgs.mpv}/bin/mpv \
      --vo=gpu --gpu-context=drm \
      --hwdec=no --vd-lavc-threads=4 \
      --no-audio --fullscreen \
      --video-aspect-override=16:9 \
      --cache=no \
      --demuxer-lavf-o=rtsp_transport=tcp,timeout=10000000 \
      --no-osc --osd-level=0 \
      --no-input-default-bindings --input-vo-keyboard=no \
      --msg-level=all=warn \
      "${streamUrl}"
  '';
in
{
  # mpv needs tty1 to become DRM master. systemd-getty-generator spawns
  # autovt@tty1 from the same template as getty@tty1, so both need disabling or
  # it holds the TTY. Consoles stay on tty2-tty6.
  systemd.services."getty@tty1".enable = false;
  systemd.services."autovt@tty1".enable = false;

  # consoleblank: a wall display that blanks after ten minutes looks dead.
  # cma: the 64M default pool is too small for 1080p scanout, and mpv draws
  # nothing without it. Both need a reboot, not just a switch.
  boot.kernelParams = [
    "consoleblank=0"
    "cma=128M"
  ];

  users.users.kiosk = {
    isSystemUser = true;
    group = "kiosk";
    description = "Runs the camera wall";
  };
  users.groups.kiosk = { };

  systemd.services.camera-wall = {
    description = "Four-camera live view, fullscreen on the panel";
    after = [
      "network-online.target"
      "tailscaled.service"
    ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    # Evict a getty that does reach tty1 rather than blocking behind it.
    conflicts = [
      "getty@tty1.service"
      "autovt@tty1.service"
    ];

    serviceConfig = {
      User = "kiosk";
      Group = "kiosk";
      # video and render for /dev/dri, tty for the console it draws on.
      SupplementaryGroups = [
        "video"
        "render"
        "tty"
      ];

      # Somewhere for mpv's shader cache.
      CacheDirectory = "camera-wall";
      Environment = [ "XDG_CACHE_HOME=/var/cache/camera-wall" ];

      TTYPath = "/dev/tty1";
      TTYReset = true;
      TTYVTDisallocate = true;
      StandardInput = "tty";
      StandardOutput = "journal";
      StandardError = "journal";

      # xstack needs all four inputs, so one dead camera takes the wall down
      # until it returns.
      Restart = "always";
      RestartSec = 10;

      # Longer than the default 90s, which would kill it mid-wait.
      TimeoutStartSec = 180;
      ExecStartPre = "${waitForStreams}";
      ExecStart = "${wall}";
    };
  };
}

# Four cameras tiled fullscreen on the panel from boot. ffmpeg pulls and tiles
# the streams, mpv draws the result straight to KMS/DRM with no compositor.
{ pkgs, ... }:

let
  # mhrLab's static LAN address rather than its tailnet name: both boxes are on
  # the same network, and routing the streams through Tailscale costs a fifth of
  # a core in WireGuard encryption.
  streamHost = "192.168.0.200:8554";

  # Substreams, not the 3840x2160 main ones: four 4K decodes are beyond a Pi 4
  # with no video decoder. go2rtc on mhrLab republishes them, so the NVR
  # password stays there.
  cams = [
    "rtsp://${streamHost}/cam1_sub"
    "rtsp://${streamHost}/cam2_sub"
    "rtsp://${streamHost}/cam3_sub"
    "rtsp://${streamHost}/cam4_sub"
  ];

  inputs = pkgs.lib.concatMapStringsSep " " (
    url: "-rtsp_transport tcp -i ${url}"
  ) cams;

  # Must match what the cameras send; anything above it is dropped here.
  fps = 15;

  # Each camera fills a quarter of the panel. xstack needs its inputs on one
  # clock, hence fps on every one. The 640x480 is a squashed 16:9, so
  # stretching to 960x540 is correct.
  tile =
    i: "[${toString i}:v]fps=${toString fps},scale=960:540,setsar=1[t${toString i}]";
  filter =
    pkgs.lib.concatStringsSep ";" (map tile [ 0 1 2 3 ])
    + ";[t0][t1][t2][t3]xstack=inputs=4:layout=0_0|960_0|0_540|960_540[out]";

  # The streams are unreachable until the network comes up, and without this the
  # unit just dies and restarts a few times first. coreutils and bash need
  # absolute paths: a systemd unit has neither on its PATH.
  waitForStreams = pkgs.writeShellScript "wait-for-streams" ''
    for _ in $(seq 1 60); do
      if ${pkgs.coreutils}/bin/timeout 2 ${pkgs.bash}/bin/bash -c "cat < /dev/null > /dev/tcp/192.168.0.200/8554" 2>/dev/null; then
        exit 0
      fi
      sleep 2
    done
    echo "${streamHost} unreachable after two minutes" >&2
    exit 1
  '';

  # mpv can tile this alone with --lavfi-complex, but four live inputs in one
  # filter graph leaves it inventing timestamps. It gets no cache either:
  # ffmpeg absorbs the jitter, and buffering raw 1080p again costs hundreds of
  # megabytes.
  wall = pkgs.writeShellScript "camera-wall" ''
    ${pkgs.ffmpeg}/bin/ffmpeg -hide_banner -loglevel warning -nostdin \
      ${inputs} \
      -filter_complex "${filter}" \
      -map "[out]" -an -c:v rawvideo -pix_fmt yuv420p -r ${toString fps} -f nut - \
    | ${pkgs.mpv}/bin/mpv \
        --vo=gpu --gpu-context=drm \
        --hwdec=no --vd-lavc-threads=4 \
        --no-audio --fullscreen \
        --cache=no \
        --no-osc --osd-level=0 \
        --no-input-default-bindings --input-vo-keyboard=no \
        --msg-level=all=warn \
        -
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

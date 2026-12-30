# Fullscreen 2x2 camera wall from boot. mhrLab stitches the four substreams
# into a single RTSP feed; mpv decodes and draws it straight to KMS/DRM.
{ pkgs, ... }:

let
  streamHost = "192.168.0.200";
  streamPort = "8556";
  streamUrl = "rtsp://${streamHost}:${streamPort}/cam_wall";
  ipcSocket = "/run/camera-wall/mpv.sock";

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
      --input-ipc-server="${ipcSocket}" \
      --msg-level=all=warn \
      "${streamUrl}"
  '';

  # mpv can wedge on a corrupted RTSP packet after a Wi-Fi blip without
  # exiting, so systemd's Restart=always never fires. Poll mpv's frame counter
  # over IPC and restart camera-wall if it stops advancing or stops replying.
  watchdog = pkgs.writeShellScript "camera-wall-watchdog" ''
    set -eu
    state_file="/run/camera-wall-watchdog/state"

    if ! ${pkgs.systemd}/bin/systemctl is-active --quiet camera-wall.service; then
      ${pkgs.coreutils}/bin/rm -f "$state_file"
      exit 0
    fi

    inv="$(${pkgs.systemd}/bin/systemctl show -p InvocationID --value camera-wall.service)"
    frame="$(
      printf '{"command":["get_property","estimated-frame-number"],"request_id":1}\n' \
        | ${pkgs.coreutils}/bin/timeout 5 ${pkgs.socat}/bin/socat -t 1 - "UNIX-CONNECT:${ipcSocket}" 2>/dev/null \
        | ${pkgs.jq}/bin/jq -r 'select(.request_id == 1) | .data // empty' 2>/dev/null \
        | ${pkgs.coreutils}/bin/head -n 1 \
        || true
    )"

    prev_inv=""
    prev_frame=""
    if [ -r "$state_file" ]; then
      read -r prev_inv prev_frame < "$state_file" || true
    fi

    # First check for a fresh service start: record baseline so mpv gets a full
    # interval to connect and decode its first frames.
    if [ "$inv" != "$prev_inv" ]; then
      printf '%s %s\n' "$inv" "$frame" > "$state_file"
      exit 0
    fi

    if [ -z "$frame" ] || [ "$frame" = "$prev_frame" ]; then
      echo "camera-wall stalled (frame=''${frame:-none}, prev=''${prev_frame:-none}); restarting" >&2
      ${pkgs.coreutils}/bin/rm -f "$state_file"
      exec ${pkgs.systemd}/bin/systemctl restart camera-wall.service
    fi

    printf '%s %s\n' "$inv" "$frame" > "$state_file"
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

      # Somewhere for mpv's shader cache and IPC socket.
      CacheDirectory = "camera-wall";
      RuntimeDirectory = "camera-wall";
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

  systemd.services.camera-wall-watchdog = {
    description = "Restart camera-wall if mpv stops decoding frames";
    serviceConfig = {
      Type = "oneshot";
      RuntimeDirectory = "camera-wall-watchdog";
      RuntimeDirectoryPreserve = "yes";
      ExecStart = "${watchdog}";
    };
  };

  systemd.timers.camera-wall-watchdog = {
    description = "Poll camera-wall playback progress";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitActiveSec = "30s";
      AccuracySec = "5s";
    };
  };
}

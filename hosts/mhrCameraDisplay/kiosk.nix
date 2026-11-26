# The actual job: the four cameras live on the panel, from boot, with nothing
# underneath them.
#
# ffmpeg pulls the four streams and tiles them into one 1080p picture; mpv
# draws that straight to KMS/DRM. No X server and no Wayland compositor: on a
# 1GB Pi the compositor would cost more memory than the video does.
{ pkgs, ... }:

let
  # The cameras' small streams, not the main ones. The main feeds are 3840x2160
  # at 15fps each, and four of those are far beyond a Pi 4 with no video
  # decoder. These are 640x480 at 5fps, which is nothing to decode. go2rtc on
  # mhrLab republishes them, so the NVR password stays over there.
  #
  # Addressed by Tailscale MagicDNS name, not by IP, so the same config works
  # here on Olek's LAN and later on the mhr household's without an edit.
  cams = [
    "rtsp://mhrlab:8554/cam1_sub"
    "rtsp://mhrlab:8554/cam2_sub"
    "rtsp://mhrlab:8554/cam3_sub"
    "rtsp://mhrlab:8554/cam4_sub"
  ];

  # Joined on one line on purpose. A backslash-newline separator here would be
  # processed as a Nix string escape, unlike the '' block the script body sits
  # in, and reach the script as two literal characters that ffmpeg reads as a
  # filename.
  inputs = pkgs.lib.concatMapStringsSep " " (
    url: "-rtsp_transport tcp -i ${url}"
  ) cams;

  # Each camera is scaled to a quarter of the panel and pinned to a corner.
  # A common fps on every input matters: xstack expects its inputs on one clock,
  # and four live cameras free-running is how you get a wall that stutters.
  #
  # The 640x480 is a squashed 16:9 picture rather than a true 4:3 one, so
  # stretching back to 960x540 is correct and setsar stops players second
  # guessing it.
  # Must match what the cameras actually send. Set it below what they send and
  # the surplus frames are thrown away here, so raising it on the cameras
  # alone changes nothing on the panel.
  fps = 15;

  tile =
    i: "[${toString i}:v]fps=${toString fps},scale=960:540,setsar=1[t${toString i}]";
  filter =
    pkgs.lib.concatStringsSep ";" (map tile [ 0 1 2 3 ])
    + ";[t0][t1][t2][t3]xstack=inputs=4:layout=0_0|960_0|0_540|960_540[out]";

  # mpv gets no cache of its own: ffmpeg already absorbs network jitter on the
  # RTSP side, and buffering seconds of raw 1080p frames again on this side of
  # a local pipe costs hundreds of megabytes on a box with 865M of RAM.
  #
  # ffmpeg tiles, mpv displays. mpv can do both with --lavfi-complex, but
  # driving four independent live inputs through one filter graph makes it
  # complain about missing timestamps and invent its own. ffmpeg hands over a
  # single stream with sane timing instead, and the raw pipe between them is
  # only about 12MB/s.
  # At boot the streams are not reachable until wifi has associated and
  # tailscaled has come up, so ffmpeg fails, the unit dies, and systemd restarts
  # it two or three times before it sticks. Harmless, but it fills the journal
  # with errors that look like a broken camera. Wait for mhrLab's RTSP port
  # instead, and only then start.
  waitForStreams = pkgs.writeShellScript "wait-for-streams" ''
    for _ in $(seq 1 60); do
      # Absolute paths: a systemd unit does not get coreutils or bash on its
      # PATH, so calling these by name fails silently and the test below can
      # never succeed, however reachable mhrLab actually is.
      if ${pkgs.coreutils}/bin/timeout 2 ${pkgs.bash}/bin/bash -c "cat < /dev/null > /dev/tcp/mhrlab/8554" 2>/dev/null; then
        exit 0
      fi
      sleep 2
    done
    echo "mhrlab:8554 unreachable after two minutes" >&2
    exit 1
  '';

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
  # mpv needs tty1 to itself to become DRM master. Consoles stay on tty2-tty6
  # (Alt+F2) for fixing things at the panel.
  #
  # Both names matter. systemd-getty-generator spawns a getty on the kernel
  # console TTY as autovt@tty1, which is the same getty@ template under another
  # instance name, so disabling getty@tty1 alone leaves it holding the TTY and
  # mpv blocks forever waiting for it.
  systemd.services."getty@tty1".enable = false;
  systemd.services."autovt@tty1".enable = false;

  # The console blanks after ten minutes by default. On a wall display that
  # looks exactly like a dead box.
  #
  # cma: the GPU allocates scanout buffers from a contiguous pool reserved at
  # boot, and the 64M default is not enough for 1080p here. When it runs dry
  # mpv fails with DRM_IOCTL_MODE_CREATE_DUMB "Cannot allocate memory" and
  # draws nothing, while still looking perfectly healthy to systemd.
  #
  # Both of these only take effect on reboot, not on nixos-rebuild switch.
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
    # Belt and braces: if a getty does get onto tty1, evict it rather than
    # sitting blocked behind it.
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

      # mpv wants somewhere to put its shader cache; without this it warns on
      # every start that it cannot write to the service user's empty homedir.
      CacheDirectory = "camera-wall";
      Environment = [ "XDG_CACHE_HOME=/var/cache/camera-wall" ];

      TTYPath = "/dev/tty1";
      TTYReset = true;
      TTYVTDisallocate = true;
      StandardInput = "tty";
      StandardOutput = "journal";
      StandardError = "journal";

      # xstack needs all four inputs, so one dead camera takes the wall down
      # until it returns. Ten seconds between tries, because opening four RTSP
      # streams takes a few seconds on its own and a tighter loop just hammers
      # mhrLab while it is already unhappy.
      Restart = "always";
      RestartSec = 10;

      # Two minutes of waiting is possible, so the default 90s start timeout
      # would kill it mid-wait.
      TimeoutStartSec = 180;
      ExecStartPre = "${waitForStreams}";
      ExecStart = "${wall}";
    };
  };
}

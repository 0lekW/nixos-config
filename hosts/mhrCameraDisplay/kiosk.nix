# The actual job: the four Dahua cameras live on the panel, from boot, with
# nothing underneath them.
#
# mpv draws straight to KMS/DRM. No X server and no Wayland compositor: on a
# 1GB Pi the compositor would cost more memory than the video does.
{ pkgs, ... }:

let
  # Frigate composites all four cameras itself and restreams the result as one
  # 1280x720 H.264 feed, so this box decodes one stream instead of four
  # full-resolution ones. On hardware with no video decoder that is the
  # difference between working and not.
  #
  # Addressed by Tailscale MagicDNS name, not by IP, so the same config works
  # here on Olek's LAN and later on the mhr household's without an edit.
  stream = "rtsp://mhrlab:8554/birdseye";

  # This Pi has no /dev/video*: the bcm2835-codec devices need the vendor
  # device-tree overlay, which the generic aarch64 kernel does not load. So
  # decoding is software, and it gets all four cores rather than the single
  # thread mpv's low-latency profile would pin it to.
  mpvFlags = [
    "--vo=gpu"
    "--gpu-context=drm"
    "--hwdec=no"
    "--vd-lavc-threads=4"
    "--no-audio"
    "--fullscreen"
    # TCP because the stream crosses Tailscale; UDP loss shows up as tearing.
    "--rtsp-transport=tcp"
    # Live view, so prefer being current over being smooth.
    "--cache=no"
    "--demuxer-lavf-o-add=fflags=+nobuffer"
    "--video-latency-hacks=yes"
    # Nothing on screen but the cameras, and no keyboard control of playback.
    "--no-osc"
    "--osd-level=0"
    "--no-input-default-bindings"
    "--input-vo-keyboard=no"
    "--msg-level=all=warn"
  ];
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
  boot.kernelParams = [ "consoleblank=0" ];

  users.users.kiosk = {
    isSystemUser = true;
    group = "kiosk";
    description = "Runs the camera wall";
  };
  users.groups.kiosk = { };

  systemd.services.camera-wall = {
    description = "Frigate birdseye view, fullscreen on the panel";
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

      # The stream is the thing that fails here: mhrLab reboots, Frigate
      # restarts, the tailnet blips. Come back rather than sit on a dead panel.
      Restart = "always";
      RestartSec = 5;

      ExecStart = "${pkgs.mpv}/bin/mpv ${builtins.concatStringsSep " " mpvFlags} ${stream}";
    };
  };
}

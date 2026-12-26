# Immich photo shuffle web app + on-demand 1080p HLS AirPlay streamer.
# Reads photos directly (read-only) from /tank/photos; no API key required.
{ pkgs, ... }:

let
  photoShuffleSrc = ./.;
  pythonEnv = pkgs.python3.withPackages (ps: [ ps.pillow ]);
in
{
  systemd.services.photo-shuffle = {
    description = "mhrLab Immich photo shuffle web app and AirPlay HLS streamer";
    wantedBy = [ "multi-user.target" ];
    requires = [ "zfs-mount.service" ];
    after = [
      "zfs-mount.service"
      "network-online.target"
    ];
    wants = [ "network-online.target" ];
    unitConfig.ConditionPathIsMountPoint = "/tank/photos";

    path = [
      pkgs.ffmpeg
      pkgs.libheif
    ];

    environment = {
      TZ = "Pacific/Auckland";
      SHUFFLE_BIND_HOST = "0.0.0.0";
      SHUFFLE_BIND_PORT = "8086";
      SHUFFLE_PHOTOS_ROOT = "/tank/photos";
      SHUFFLE_FONT_PATH = "${pkgs.dejavu_fonts}/share/fonts/truetype/DejaVuSans.ttf";
    };

    serviceConfig = {
      ExecStart = "${pythonEnv}/bin/python3 ${photoShuffleSrc}/server.py";
      DynamicUser = true;
      # Immich writes files as root inside its container; grant read-only
      # traversal without running the service as root.
      AmbientCapabilities = [ "CAP_DAC_READ_SEARCH" ];
      CapabilityBoundingSet = [ "CAP_DAC_READ_SEARCH" ];
      ReadOnlyPaths = [ "/tank/photos" ];
      Restart = "always";
      RestartSec = 5;
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
    };
  };

  networking.firewall.allowedTCPPorts = [
    8086 # photo-shuffle (web slideshow + AirPlay HLS stream)
  ];
}

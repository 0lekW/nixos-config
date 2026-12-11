# Media stack: Seerr for browsing/requesting, Radarr/Sonarr/Prowlarr for
# fetching and organising, qBittorrent for downloading, and Jellyfin for
# playback. All media lives on a single ZFS dataset (tank/media) mounted at
# /media inside every container so imports are instant hardlinks.
{ ... }:

let
  # Don't start before the pool is mounted, or Docker bind-mounts an empty
  # directory on the SSD and downloads land there (or *arr thinks the library
  # was deleted).
  needsTank = {
    requires = [ "zfs-mount.service" ];
    after = [ "zfs-mount.service" ];
    unitConfig.ConditionPathIsMountPoint = "/tank/media";
  };

  arrEnv = {
    PUID = "1000"; # jozef
    PGID = "100"; # users
    TZ = "Pacific/Auckland";
  };
in
{
  virtualisation.oci-containers.containers = {
    qbittorrent = {
      image = "lscr.io/linuxserver/qbittorrent:5.1.2-r2-ls415@sha256:ffa4e82aa55e3bd3d2d99151f235fcd41b976303c4d4029940363452a59a3833";
      environment = arrEnv // {
        WEBUI_PORT = "8081";
        TORRENTING_PORT = "6881";
      };
      volumes = [
        "/var/lib/qbittorrent/config:/config"
        # Same /media mount as Radarr, Sonarr and Jellyfin for atomic hardlinks.
        "/tank/media:/media"
      ];
      ports = [
        "8081:8081" # Web UI
        "6881:6881" # BitTorrent TCP
        "6881:6881/udp" # BitTorrent UDP
      ];
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    prowlarr = {
      image = "lscr.io/linuxserver/prowlarr:3.1.0.5799-ls171@sha256:5411875d60114c4cedeb0a681b531da790b22e1901d7b15563a742dccea6e628";
      environment = arrEnv;
      volumes = [
        "/var/lib/prowlarr/config:/config"
      ];
      ports = [ "9696:9696" ];
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    # Headless browser proxy for Prowlarr to clear Cloudflare challenges on
    # indexers (internal to the mhrlab Docker network on :8191).
    flaresolverr = {
      image = "ghcr.io/flaresolverr/flaresolverr:v3.5.2@sha256:c80ae007ce2ccdcd217a12426e4f039ef763ff90738c808d38810c3e59323767";
      environment = {
        TZ = "Pacific/Auckland";
        LOG_LEVEL = "info";
      };
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    radarr = {
      image = "lscr.io/linuxserver/radarr:7.0.3.10918-ls330@sha256:aadd795db4c32fd8a94afce373491d37e8030a1c876b845b5eb37f18e79b9bda";
      environment = arrEnv;
      volumes = [
        "/var/lib/radarr/config:/config"
        "/tank/media:/media"
      ];
      ports = [ "7878:7878" ];
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    sonarr = {
      image = "lscr.io/linuxserver/sonarr:4.0.20.3014-ls8@sha256:8f4571cb63ab8f187723a0aa23c9346f5d12b85352e864267e1885ccbafca535";
      environment = arrEnv;
      volumes = [
        "/var/lib/sonarr/config:/config"
        "/tank/media:/media"
      ];
      ports = [ "8989:8989" ];
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    # Parent-facing browse & request UI (formerly Jellyseerr). Runs as node
    # (UID 1000, matching jozef).
    seerr = {
      image = "ghcr.io/seerr-team/seerr:v3.5.2@sha256:aadee014b40e28cf9aa4928bc9d1183a6eb08f8c44d543cddc9efdcb16549be2";
      environment = {
        TZ = "Pacific/Auckland";
      };
      volumes = [
        "/var/lib/seerr/config:/app/config"
      ];
      ports = [ "5055:5055" ];
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    jellyfin = {
      image = "jellyfin/jellyfin:10.11.8@sha256:1694ff069f0c9dafb283c36765175606866769f5d72f2ed56b6a0f1be922fc37";
      environment = {
        TZ = "Pacific/Auckland";
        # Sandy Bridge iGPU: pick VA-API in Jellyfin's playback settings,
        # H.264 only.
        LIBVA_DRIVER_NAME = "i965";
      };
      volumes = [
        "/var/lib/jellyfin/config:/config"
        "/tank/media:/media"
      ];
      ports = [ "8096:8096" ];
      autoStart = true;
      extraOptions = [
        "--network=mhrlab"
        "--device=/dev/dri:/dev/dri"
      ];
    };
  };

  systemd.services.docker-qbittorrent = needsTank;
  systemd.services.docker-radarr = needsTank;
  systemd.services.docker-sonarr = needsTank;
  systemd.services.docker-jellyfin = needsTank;

  systemd.tmpfiles.rules = [
    "d /var/lib/qbittorrent 0755 jozef users - -"
    "d /var/lib/qbittorrent/config 0755 jozef users - -"
    "d /var/lib/prowlarr 0755 jozef users - -"
    "d /var/lib/prowlarr/config 0755 jozef users - -"
    "d /var/lib/radarr 0755 jozef users - -"
    "d /var/lib/radarr/config 0755 jozef users - -"
    "d /var/lib/sonarr 0755 jozef users - -"
    "d /var/lib/sonarr/config 0755 jozef users - -"
    "d /var/lib/seerr 0755 jozef users - -"
    "d /var/lib/seerr/config 0755 jozef users - -"
    "d /var/lib/jellyfin 0755 root root - -"
    "d /var/lib/jellyfin/config 0755 root root - -"
  ];

  networking.firewall.allowedTCPPorts = [
    5055 # Seerr
    7878 # Radarr
    8081 # qBittorrent web UI
    8096 # Jellyfin
    8989 # Sonarr
    9696 # Prowlarr
    6881 # BitTorrent
  ];
  networking.firewall.allowedUDPPorts = [ 6881 ];
}

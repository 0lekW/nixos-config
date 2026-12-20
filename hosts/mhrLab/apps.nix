# Photos, cameras, dashboard and file browser.
{ config, ... }:

{
  virtualisation.oci-containers.containers = {
    # Immich photo backup. Library on tank/photos, database on the SSD.
    # Same images and layout as the one on homelab_zfs.
    immich-server = {
      image = "ghcr.io/immich-app/immich-server:v4.0.0@sha256:88829492f94adbfd74200408039fb0be870ebeff1c374976a55a8bfdc7f90ed0";
      ports = [ "2283:2283" ];
      # DB_PASSWORD
      environmentFiles = [ config.sops.secrets.immich_env.path ];
      dependsOn = [
        "immich-redis"
        "immich-postgres"
      ];
      environment = {
        TZ = "Pacific/Auckland";
        DB_HOSTNAME = "immich-postgres";
        DB_USERNAME = "postgres";
        DB_DATABASE_NAME = "immich";
        REDIS_HOSTNAME = "immich-redis";
      };
      volumes = [ "/tank/photos:/data" ];
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    # Face and object search. Slow on the i5-2400, but it only works through
    # the backlog once.
    immich-machine-learning = {
      image = "ghcr.io/immich-app/immich-machine-learning:v4.0.0@sha256:bf48002b2d1a0e0a63fd4c9d9f43e554fc92c3f488bcf11952f3efe33fb5ca87";
      volumes = [ "/var/lib/immich/model-cache:/cache" ];
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    immich-redis = {
      image = "docker.io/valkey/valkey:9@sha256:4963247afc4cd33c7d3b2d2816b9f7f8eeebab148d29056c2ca4d7cbc966f2d9";
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    immich-postgres = {
      image = "ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0@sha256:bcf63357191b76a916ae5eb93464d65c07511da41e3bf7a8416db519b40b1c23";
      # POSTGRES_PASSWORD
      environmentFiles = [ config.sops.secrets.immich_env.path ];
      environment = {
        POSTGRES_USER = "postgres";
        POSTGRES_DB = "immich";
      };
      volumes = [ "/var/lib/immich/postgres:/var/lib/postgresql/data" ];
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    # Frigate NVR for the four Dahua cameras.
    #
    # Only the container is declared here. Cameras, detection and recording
    # retention live in Frigate's own config.yml under /var/lib/frigate/config,
    # which Frigate creates on first start and you edit from its web UI.
    # Recordings go to tank/frigate; set a retention there or they fill the pool.
    #
    # No GPU passthrough: the Sandy Bridge iGPU can't decode the NVR's H.265 and
    # its VA-API scaler fails even on H.264, and Frigate auto-picks VA-API when it
    # sees /dev/dri. Decoding the small detect streams on the CPU is cheap enough.
    frigate = {
      image = "ghcr.io/blakeblackshear/frigate:0.18.2@sha256:fd60f99ffd4eb6c42360ed4e14953e270586f239309ab3983e55b2e97ffac09a";
      environment = {
        TZ = "Pacific/Auckland";
      };
      # FRIGATE_RTSP_USER / FRIGATE_RTSP_PASSWORD for the NVR, so config.yml can
      # say {FRIGATE_RTSP_PASSWORD} instead of holding the password.
      environmentFiles = [ config.sops.secrets.frigate_env.path ];
      volumes = [
        "/var/lib/frigate/config:/config"
        "/tank/frigate:/media/frigate"
      ];
      ports = [
        "8971:8971" # Web UI (with login)
        "8554:8554" # RTSP restream
        "8555:8555/tcp" # WebRTC
        "8555:8555/udp" # WebRTC
      ];
      autoStart = true;
      extraOptions = [
        "--network=mhrlab"
        "--shm-size=512m"
        "--tmpfs=/tmp/cache:size=1g"
      ];
    };

    # Glance home page, linking every service on this box. Config lives in
    # ./glance and is copied into the Nix store, so a rebuild picks up edits.
    glance = {
      image = "glanceapp/glance:v0.8.8@sha256:4d7445bc7971836858ffddee5d7501f1efbabb6e694a45b1dde1a789bb1943bb";
      ports = [ "8080:8080" ];
      volumes = [ "${./glance}:/app/config:ro" ];
      environment.TZ = "Pacific/Auckland";
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    # Web file manager for the pool. FileBrowser Quantum, not the archived
    # filebrowser/filebrowser. Config lives in ./filebrowser and is copied into
    # the Nix store, so a rebuild picks up edits.
    filebrowser = {
      image = "ghcr.io/gtsteffaniak/filebrowser:2.1.0-stable@sha256:17de8d0ac6a6bcfd5ef9aca43d6c0aa2fd031a07d6ee9b8a3b7c6c646efe35bf";
      environment = {
        TZ = "Pacific/Auckland";
      };
      volumes = [
        "/var/lib/filebrowser:/home/filebrowser/data"
        "${./filebrowser/config.yaml}:/home/filebrowser/data/config.yaml:ro"
        "/tank:/tank"
      ];
      # The image's healthcheck is pinned to port 80 inside.
      ports = [ "8083:80" ];
      autoStart = true;
      extraOptions = [
        "--network=mhrlab"
        "--user=0:0" # unrestricted read-write over the pool
      ];
    };
  };

  sops.secrets.immich_env = { };
  sops.secrets.frigate_env = { };

  # Don't start before the pool is mounted. FileBrowser would otherwise index
  # an empty directory on the SSD.
  systemd.services.docker-immich-server = {
    requires = [ "zfs-mount.service" ];
    after = [ "zfs-mount.service" ];
    unitConfig.ConditionPathIsMountPoint = "/tank/photos";
  };
  systemd.services.docker-frigate = {
    requires = [ "zfs-mount.service" ];
    after = [ "zfs-mount.service" ];
    unitConfig.ConditionPathIsMountPoint = "/tank/frigate";
  };
  systemd.services.docker-filebrowser = {
    requires = [ "zfs-mount.service" ];
    after = [ "zfs-mount.service" ];
    unitConfig.ConditionPathIsMountPoint = "/tank/media";
  };

  systemd.tmpfiles.rules = [
    "d /var/lib/filebrowser 0750 root root - -"
    "d /var/lib/frigate 0755 root root - -"
    "d /var/lib/frigate/config 0755 root root - -"
    "d /var/lib/immich 0750 root root - -"
    "d /var/lib/immich/model-cache 0750 root root - -"
    # Postgres runs as uid 999 in its image. tmpfiles re-applies this owner on
    # every boot and rebuild, so root here locks the database out.
    "d /var/lib/immich/postgres 0700 999 999 - -"
  ];

  networking.firewall.allowedTCPPorts = [
    2283 # Immich
    8971 # Frigate UI
    8554 # RTSP
    8555 # WebRTC
    8080 # Glance
    8083 # FileBrowser
  ];
  networking.firewall.allowedUDPPorts = [ 8555 ]; # WebRTC
}

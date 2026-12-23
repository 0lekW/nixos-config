{ config, pkgs, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ../../modules/common.nix
    ../../modules/olek-lan.nix
    ../../modules/git-status.nix
    ./ai.nix
    ./monitoring.nix
  ];

  networking.hostName = "nixos_zfs_storage";
  networking.hostId = "afd9d661"; # required by ZFS

  homelab.gitStatus = {
    enable = true;
    repoPath = "/home/olek/nixos-config";
    user = "olek";
    hostLabel = "homelab_zfs";
  };

  environment.systemPackages = with pkgs; [
    vim
    git
    lm_sensors
    kitty.terminfo
    perccli # for storage managment
    pciutils
    lsscsi
    smartmontools
    hdparm
    sg3_utils
    zfs
  ];

  # RAIDZ1 pool across three SSDs, mounted at /tank.
  boot.supportedFilesystems = [ "zfs" ];
  boot.zfs.extraPools = [ "tank" ];

  # Secrets are unlocked at boot with this host's SSH key.
  sops = {
    defaultSopsFile = ../../secrets/homelab_zfs.yaml;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    secrets.immich_env = { };
  };

  services.zfs = {
    autoScrub.enable = true; # monthly scrub (integrity check)
  };

  # Containers on /tank must not start before the pool is mounted; otherwise
  # Docker bind-mounts freshly created empty dirs from the root filesystem and
  # Immich crash-loops on its missing folder markers.
  systemd.services.docker-immich-server = {
    requires = [ "zfs-mount.service" ];
    after = [ "zfs-mount.service" ];
    unitConfig.ConditionPathIsMountPoint = "/tank/shared";
  };

  systemd.services.docker-filebrowser = {
    requires = [ "zfs-mount.service" ];
    after = [ "zfs-mount.service" ];
    unitConfig.ConditionPathIsMountPoint = "/tank/shared";
  };

  systemd.tmpfiles.rules = [
    "d /tank/shared 0775 olek users -"
    "d /var/lib/filebrowser 0755 olek docker - -"

    "d /var/lib/immich 0750 root root - -"
    "d /var/lib/immich/model-cache 0750 root root - -"
    "d /var/lib/immich/postgres 0700 999 999 - -"
  ];

  networking.interfaces.eno8303.ipv4.addresses = [
    {
      address = "192.168.1.201";
      prefixLength = 24;
    }
  ];

  # SMB share of /tank/shared, LAN only.
  services.samba = {
    enable = true;
    openFirewall = true;
    settings = {
      global = {
        "workgroup" = "WORKGROUP";
        "server string" = "NixOS ZFS NAS";
        "security" = "user";
        "hosts allow" = "192.168.1.0/24";
        "map to guest" = "bad user";
      };

      "shared" = {
        "path" = "/tank/shared";
        "browseable" = "yes";
        "writable" = "yes";
        "guest ok" = "no";
        "valid users" = "olek";
        "force user" = "olek";
        "create mask" = "0664";
        "directory mask" = "0775";
      };
    };
  };

  systemd.services.create-immich-network = {
    serviceConfig.Type = "oneshot";
    wantedBy = [ "multi-user.target" ];
    script = ''
      ${pkgs.docker}/bin/docker network ls | grep immich || ${pkgs.docker}/bin/docker network create immich
    '';
  };

  virtualisation.oci-containers = {
    backend = "docker";
    containers = {
      # Exposes this host's containers to the Dozzle instance on the homelab.
      dozzle-agent = {
        image = "amir20/dozzle:v10.10.0@sha256:2875e3c1f31f2244ee99d6067b53852b30666b3e2fb293d179bc8be94b1da5eb";
        cmd = [ "agent" ];
        ports = [ "7007:7007" ];
        volumes = [ "/var/run/docker.sock:/var/run/docker.sock:ro" ];
        autoStart = true;
      };

      # FileBrowser Quantum. Config lives in ./filebrowser and is copied into
      # the Nix store, so a rebuild picks up edits.
      filebrowser = {
        image = "ghcr.io/gtsteffaniak/filebrowser:2.1.0-stable@sha256:17de8d0ac6a6bcfd5ef9aca43d6c0aa2fd031a07d6ee9b8a3b7c6c646efe35bf";
        environment = {
          TZ = "Pacific/Auckland";
        };
        ports = [ "8080:80" ];
        volumes = [
          "/var/lib/filebrowser:/home/filebrowser/data"
          "${./filebrowser/config.yaml}:/home/filebrowser/data/config.yaml:ro"
          "/tank/shared:/srv/shared"
        ];
        autoStart = true;
        extraOptions = [ "--user=0:0" ]; # unrestricted read-write over the share
      };

      immich-server = {
        image = "ghcr.io/immich-app/immich-server:v4.0.0@sha256:88829492f94adbfd74200408039fb0be870ebeff1c374976a55a8bfdc7f90ed0";
        ports = [ "2283:2283" ];
        environmentFiles = [ config.sops.secrets.immich_env.path ];
        dependsOn = [
          "immich-redis"
          "immich-postgres"
        ];
        environment = {
          DB_HOSTNAME = "immich-postgres";
          DB_USERNAME = "postgres";
          DB_DATABASE_NAME = "immich";
          REDIS_HOSTNAME = "immich-redis";
        };
        volumes = [ "/tank/shared/Olek/Photos/immich:/data" ]; # was /usr/src/app/upload
        autoStart = true;
        extraOptions = [ "--network=immich" ];
      };

      immich-machine-learning = {
        image = "ghcr.io/immich-app/immich-machine-learning:v4.0.0@sha256:bf48002b2d1a0e0a63fd4c9d9f43e554fc92c3f488bcf11952f3efe33fb5ca87";
        volumes = [ "/var/lib/immich/model-cache:/cache" ];
        autoStart = true;
        extraOptions = [ "--network=immich" ];
      };

      immich-redis = {
        image = "docker.io/valkey/valkey:9@sha256:4963247afc4cd33c7d3b2d2816b9f7f8eeebab148d29056c2ca4d7cbc966f2d9"; # was valkey:8-bookworm
        autoStart = true;
        extraOptions = [ "--network=immich" ];
      };

      immich-postgres = {
        image = "ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0@sha256:bcf63357191b76a916ae5eb93464d65c07511da41e3bf7a8416db519b40b1c23"; # tag had drifted
        environmentFiles = [ config.sops.secrets.immich_env.path ];
        environment = {
          POSTGRES_USER = "postgres";
          POSTGRES_DB = "immich";
        };
        volumes = [ "/var/lib/immich/postgres:/var/lib/postgresql/data" ];
        autoStart = true;
        extraOptions = [ "--network=immich" ];
      };

    };
  };

  networking.firewall.allowedTCPPorts = [
    22 # SSH
    139 # Samba
    445 # Samba
    2283 # Immich
    8080 # FileBrowser
    7007 # Dozzle agent
  ];
  networking.firewall.allowedUDPPorts = [
    137 # NetBIOS
    138 # NetBIOS
  ];

  system.stateVersion = "25.05";

}

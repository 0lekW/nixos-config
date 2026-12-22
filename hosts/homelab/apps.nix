# Dashboard, file browser, game server, my own web apps.
{ config, pkgs, ... }:

{
  virtualisation.oci-containers.containers = {
    glance = {
      image = "glanceapp/glance:v0.8.8@sha256:4d7445bc7971836858ffddee5d7501f1efbabb6e694a45b1dde1a789bb1943bb";
      ports = [ "8080:8080" ];
      volumes = [
        "/home/olek/nixos-config/hosts/homelab/glance/config:/app/config"
        "/home/olek/nixos-config/hosts/homelab/glance/assets:/app/assets"
      ];
      environment = {
        TZ = "Pacific/Auckland";
      };
      autoStart = true;
      extraOptions = [ "--network=homelab" ];
    };

    # FileBrowser Quantum. Config lives in ./filebrowser and is copied into
    # the Nix store, so a rebuild picks up edits.
    filebrowser = {
      image = "ghcr.io/gtsteffaniak/filebrowser:2.1.0-stable@sha256:17de8d0ac6a6bcfd5ef9aca43d6c0aa2fd031a07d6ee9b8a3b7c6c646efe35bf";
      environment = {
        TZ = "Pacific/Auckland";
      };
      volumes = [
        "/var/lib/filebrowser:/home/filebrowser/data"
        "${./filebrowser/config.yaml}:/home/filebrowser/data/config.yaml:ro"
        "/srv:/srv" # browse your files under /srv
      ];
      ports = [ "8090:80" ]; # Web UI at http://192.168.1.200:8090
      autoStart = true;
      extraOptions = [
        "--network=homelab"
        "--user=0:0" # unrestricted read-write over /srv
      ];
    };

    crafty-controller = {
      image = "registry.gitlab.com/crafty-controller/crafty-4:4.10.7@sha256:67c2cbab1c88b75efb41b2970b1faca1a736b3532f6d1a806a7fe3f81664a199";
      ports = [
        "8000:8443"
        "25565:25565"
      ]; # 8000 = web UI (local only), 25565 = Minecraft
      volumes = [
        "/srv/minecraft/backups:/crafty/backups"
        "/srv/minecraft/logs:/crafty/logs"
        "/srv/minecraft/servers:/crafty/servers"
        "/srv/minecraft/config:/crafty/app/config"
      ];
      environment = {
        TZ = "Pacific/Auckland";
      };
      autoStart = true;
      extraOptions = [ "--network=homelab" ];
    };

    cjsonfmt-ui = {
      image = "0iek/cjsonfmt-ui@sha256:c862c5894869c3153ddd9a41198a7317f6ef19b13684288a548f64af3b4409f0";
      ports = [ "8761:8761" ];
      autoStart = true;
      extraOptions = [ "--network=homelab" ];
    };

    oleks-closet = {
      image = "0iek/oleks-closet@sha256:a3cf095585fe9bdd633ecf3cea7dbb490bde66b3b82c88e4ff48b23dcc8f3ee5";
      ports = [ "8762:8762" ];
      environmentFiles = [ config.sops.secrets.closet_env.path ];
      volumes = [
        "/var/lib/oleks-closet/data:/app/data"
        "/var/lib/oleks-closet/uploads:/app/app/static/uploads"
      ];
      environment = {
        SQLALCHEMY_DATABASE_URI = "sqlite:////app/data/closet.db";
      };
      autoStart = true;
      extraOptions = [ "--network=homelab" ];
    };

    vikunja = {
      image = "vikunja/vikunja:2.3.0@sha256:f6b80393c1998cd5cd0dc38d24762c59ab4c10000a6f1032ef5b554e262cab93";
      ports = [ "8763:3456" ];
      volumes = [
        "/var/lib/vikunja:/app/vikunja/files"
      ];
      environment = {
        TZ = "Pacific/Auckland";
        VIKUNJA_DATABASE_TYPE = "sqlite";
        VIKUNJA_DATABASE_PATH = "/app/vikunja/files/vikunja.db";
        VIKUNJA_SERVICE_PUBLICURL = "http://192.168.1.200:8763";
      };
      environmentFiles = [ config.sops.secrets.vikunja_env.path ];
      autoStart = true;
      extraOptions = [ "--network=homelab" ];
    };

    wealthfolio = {
      image = "wealthfolio/wealthfolio:3.12.0@sha256:10420266494ee29e7d68585599d1de08cc070ddb1adbacf066426af3e0721dba";
      ports = [ "8764:8088" ];
      volumes = [
        "/var/lib/wealthfolio:/data"
      ];
      environment = {
        TZ = "Pacific/Auckland";
        WF_LISTEN_ADDR = "0.0.0.0:8088";
        WF_CORS_ALLOW_ORIGINS = "https://wealth.olek.co.nz";
      };
      environmentFiles = [ config.sops.secrets.wealthfolio_env.path ];
      autoStart = true;
      extraOptions = [ "--network=homelab" ];
    };

    opengym-api = {
      image = "ghcr.io/duartesantos8/opengym-api@sha256:1913df42d97a3187a02281359b4b8b4835c844ea0f6665cb17cca07e74ec7f00";
      volumes = [
        "/var/lib/opengym/data:/data"
        "/var/lib/opengym/coach-auth:/coach-auth"
      ];
      environment = {
        TZ = "Pacific/Auckland";
        PORT = "3000";
        DATA_DIR = "/data";
        TRUST_PROXY = "1";
        RP_ID = "gym.olek.co.nz";
        ORIGIN = "https://gym.olek.co.nz";
        RP_NAME = "openGym";
        FIRST_USER_ADMIN = "1";
        PASSWORD_LOGIN = "1";
      };
      autoStart = true;
      extraOptions = [ "--network=homelab" ];
    };

    opengym = {
      image = "ghcr.io/duartesantos8/opengym-web@sha256:0090133859add25df7e53d707176071d10654bac4611ab57924430b76f6b0d53";
      ports = [ "8765:80" ];
      dependsOn = [ "opengym-api" ];
      environment = {
        TZ = "Pacific/Auckland";
        NGINX_PORT = "80";
        BACKEND = "opengym-api";
        PORT = "3000";
        RESOLVER = "127.0.0.11";
      };
      autoStart = true;
      extraOptions = [ "--network=homelab" ];
    };

    # Built locally from /home/olek/Git/habits (no registry push needed).
    habits = {
      image = "habits:latest";
      pull = "never";
      ports = [ "8766:8766" ];
      volumes = [
        "/var/lib/habits:/data"
      ];
      environment = {
        TZ = "Pacific/Auckland";
        DATA_DIR = "/data";
        PORT = "8766";
        OPENGYM_URL = "http://opengym:80";
        NOTIFY_INTERVAL_MINUTES = "30";
        WATER_GOAL_ML = "3200";
      };
      # DISCORD_WEBHOOK_URL, OPENGYM_TOKEN, WIDGET_TOKEN
      environmentFiles = [ config.sops.secrets.habits_env.path ];
      autoStart = true;
      extraOptions = [ "--network=homelab" ];
    };

  };

  sops.secrets.closet_env = { };
  sops.secrets.vikunja_env = { };
  sops.secrets.wealthfolio_env = { };
  sops.secrets.habits_env = { };

  # FileBrowser serves /srv, so it must not start before the torrent disk is
  # mounted there - a bind mount made before the mount exists shows an empty dir.
  systemd.services.docker-filebrowser.unitConfig.RequiresMountsFor = "/srv/torrents";

  # Build the local habits image on first boot if it is not in Docker yet.
  systemd.services.build-habits-image = {
    serviceConfig.Type = "oneshot";
    after = [ "docker.service" ];
    requires = [ "docker.service" ];
    script = ''
      ${pkgs.docker}/bin/docker image inspect habits:latest >/dev/null 2>&1 || ${pkgs.docker}/bin/docker build -t habits:latest /home/olek/Git/habits
    '';
  };
  systemd.services.docker-habits = {
    after = [ "build-habits-image.service" ];
    wants = [ "build-habits-image.service" ];
  };

  systemd.tmpfiles.rules = [
    "d /var/lib/filebrowser 0755 olek docker - -"
    "d /srv/minecraft 0755 olek docker - -"
    "d /srv/minecraft/backups 0755 olek docker - -"
    "d /srv/minecraft/logs 0755 olek docker - -"
    "d /srv/minecraft/servers 0755 olek docker - -"
    "d /srv/minecraft/config 0755 olek docker - -"
    "d /var/lib/oleks-closet 0755 olek docker - -"
    "d /var/lib/oleks-closet/data 0755 olek docker - -"
    "d /var/lib/oleks-closet/uploads 0755 olek docker - -"
    "d /var/lib/vikunja 0755 olek docker - -"
    "d /var/lib/wealthfolio 0755 olek docker - -"
    "d /var/lib/opengym 0755 olek docker - -"
    "d /var/lib/opengym/data 0755 olek docker - -"
    "d /var/lib/opengym/coach-auth 0755 olek docker - -"
    "d /var/lib/habits 0755 olek docker - -"
  ];

  networking.firewall.allowedTCPPorts = [
    8000 # Crafty web UI
    8080 # Glance dashboard
    8090 # FileBrowser
    8761 # cjsonfmt-ui
    8762 # oleks-closet
    8763 # Vikunja
    8764 # Wealthfolio
    8765 # openGym
    8766 # Habits
    25565 # Minecraft
  ];
}

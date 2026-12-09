# Web file manager for the pool. FileBrowser Quantum, not the archived
# filebrowser/filebrowser. Config lives in ./filebrowser and is copied into
# the Nix store, so a rebuild picks up edits.
{ ... }:

{
  virtualisation.oci-containers.containers.filebrowser = {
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

  # Don't start before the pool is mounted, or it indexes an empty directory
  # on the SSD.
  systemd.services.docker-filebrowser = {
    requires = [ "zfs-mount.service" ];
    after = [ "zfs-mount.service" ];
    unitConfig.ConditionPathIsMountPoint = "/tank/media";
  };

  systemd.tmpfiles.rules = [
    "d /var/lib/filebrowser 0750 root root - -"
  ];

  networking.firewall.allowedTCPPorts = [
    8083 # FileBrowser
  ];
}

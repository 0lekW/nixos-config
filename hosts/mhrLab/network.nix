# DNS ad blocking for the house, the reverse proxy behind *.mhr.olek.co.nz,
# and Tailscale so Olek can reach it remotely.
{ config, pkgs, ... }:

let
  tailscaleServeConfig = pkgs.writeText "tailscale-serve.json" (builtins.toJSON {
    TCP."443".HTTPS = true;
    Web."\${TS_CERT_DOMAIN}:443".Handlers."/".Proxy = "http://127.0.0.1:8085";
    AllowFunnel."\${TS_CERT_DOMAIN}:443" = true;
  });
in
{
  virtualisation.oci-containers.containers = {
    pihole = {
      image = "pihole/pihole:2025.08.0@sha256:90a1412b3d3037d1c22131402bde19180d898255b584d685c84d943cf9c14821";
      ports = [
        "53:53/tcp" # DNS TCP
        "53:53/udp" # DNS UDP
        "8082:8082/tcp" # Web interface
      ];
      # FTLCONF_webserver_api_password
      environmentFiles = [ config.sops.secrets.pihole_env.path ];
      environment = {
        TZ = "Pacific/Auckland";
        FTLCONF_webserver_api_max_sessions = "50";
        FTLCONF_webserver_api_session_timeout = "300";
        FTLCONF_dns_listeningMode = "all";
        FTLCONF_webserver_port = "8082";
      };
      volumes = [
        "/var/lib/pihole/etc-pihole:/etc/pihole"
      ];
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    # Proxy hosts and certificates are set up in its admin UI on :81.
    nginx-proxy-manager = {
      image = "jc21/nginx-proxy-manager@sha256:6ab097814f54b1362d5fd3c5884a01ddd5878aaae9992ffd218439180f0f92f3";
      ports = [
        "80:80" # HTTP
        "443:443" # HTTPS
        "81:81" # Admin interface
      ];
      volumes = [
        "/var/lib/nginx-proxy-manager/data:/data"
        "/var/lib/nginx-proxy-manager/letsencrypt:/etc/letsencrypt"
      ];
      autoStart = true;
      extraOptions = [ "--network=mhrlab" ];
    };

    # Advertises only this host's LAN IP so *.mhr.olek.co.nz resolves over
    # Tailscale without routing the rest of 192.168.0.0/24.
    tailscale = {
      image = "tailscale/tailscale:v1.106.6@sha256:b6f00ab1c0a8423591e587847c58ac21f64c043fc644a161a7f85791dbd94f45";
      volumes = [
        "/var/lib/tailscale:/var/lib/tailscale"
        "/dev/net/tun:/dev/net/tun"
        "${tailscaleServeConfig}:/config/serve.json:ro"
      ];
      environment = {
        TS_STATE_DIR = "/var/lib/tailscale";
        TS_HOSTNAME = "mhrlab";
        TS_USERSPACE = "false";
        TS_ACCEPT_DNS = "false";
        TS_ROUTES = "192.168.0.200/32";
        TS_EXTRA_ARGS = "--reset";
        TS_SERVE_CONFIG = "/config/serve.json";
      };
      # TS_AUTHKEY
      environmentFiles = [ config.sops.secrets.tailscale_env.path ];
      extraOptions = [
        "--network=host"
        "--cap-add=NET_ADMIN"
        "--cap-add=SYS_MODULE"
      ];
      autoStart = true;
    };
  };

  sops.secrets.pihole_env = { };
  sops.secrets.tailscale_env = { };

  # Docker bridge networks need forwarding on. The subnet router that
  # originally required these is gone.
  boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
  boot.kernel.sysctl."net.ipv6.conf.all.forwarding" = 1;

  systemd.tmpfiles.rules = [
    "d /var/lib/pihole 0755 root root - -"
    "d /var/lib/pihole/etc-pihole 0755 root root - -"
    "d /var/lib/nginx-proxy-manager 0755 root root - -"
    "d /var/lib/nginx-proxy-manager/data 0755 root root - -"
    "d /var/lib/nginx-proxy-manager/letsencrypt 0755 root root - -"
    "d /var/lib/tailscale 0700 root root - -"
  ];

  networking.firewall.allowedTCPPorts = [
    53 # Pi-hole DNS
    80 # proxy HTTP
    443 # proxy HTTPS
    81 # proxy admin
    8082 # Pi-hole admin
  ];
  networking.firewall.allowedUDPPorts = [ 53 ];
}

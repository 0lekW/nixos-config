# Read-only backend for the rainwater tank sensor, Open-Meteo weather cache,
# Prometheus metrics exporter, and mobile PWA / Glance widget host.
{ pkgs, ... }:

let
  tankHubSrc = ./.;
in
{
  # Resolve tank-sensor.local over mDNS on LAN.
  services.avahi = {
    enable = true;
    nssmdns4 = true;
  };

  systemd.services.tank-hub = {
    description = "mhrLab rainwater tank hub (API, weather cache, metrics, PWA)";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];

    environment = {
      TZ = "Pacific/Auckland";
      TANK_BIND_HOST = "0.0.0.0";
      TANK_BIND_PORT = "8085";
      TANK_SENSOR_URL = "http://tank-sensor.local";
      TANK_WIDGET_JS = "${../iphone-widget/water-tank.js}";
      WEATHER_LAT = "-36.77";
      WEATHER_LON = "174.77";
    };

    serviceConfig = {
      ExecStart = "${pkgs.python3}/bin/python3 ${tankHubSrc}/server.py";
      DynamicUser = true;
      Restart = "always";
      RestartSec = 5;
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
    };
  };

  networking.firewall.allowedTCPPorts = [
    8085 # tank-hub (API, PWA, Glance embed, Prometheus /metrics)
  ];
}

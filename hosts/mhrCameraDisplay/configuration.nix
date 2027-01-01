# Raspberry Pi 4 Model B driving a 14" NT140FHM-N47 eDP panel through an
# HDMI->eDP controller board. Camera wall display for the mhr household.
#
# No nixos-hardware: the generic aarch64 kernel already drives HDMI, the
# onboard BCM43455 wifi and ethernet.
{
  lib,
  pkgs,
  ...
}:

let
  # BCM43455 Wi-Fi firmware can silently wedge while staying "associated".
  # Ping the LAN gateway every minute; escalate from toggling Wi-Fi -> reloading
  # brcmfmac -> rebooting if the router stays unreachable.
  wifiWatchdog = pkgs.writeShellScript "wifi-watchdog" ''
    set -eu
    gateway="192.168.0.1"
    state_file="/run/wifi-watchdog/fails"

    if ${pkgs.iputils}/bin/ping -c 3 -W 2 -I wlan0 "$gateway" >/dev/null 2>&1; then
      ${pkgs.coreutils}/bin/rm -f "$state_file"
      exit 0
    fi

    fails=0
    if [ -r "$state_file" ]; then
      read -r fails < "$state_file" || fails=0
    fi
    fails=$((fails + 1))
    printf '%s\n' "$fails" > "$state_file"
    echo "wifi-watchdog: cannot reach $gateway (consecutive failures: $fails)" >&2

    if [ "$fails" -eq 2 ]; then
      echo "wifi-watchdog: bouncing Wi-Fi radio via NetworkManager" >&2
      ${pkgs.networkmanager}/bin/nmcli radio wifi off || true
      ${pkgs.coreutils}/bin/sleep 3
      ${pkgs.networkmanager}/bin/nmcli radio wifi on || true
    elif [ "$fails" -eq 4 ]; then
      echo "wifi-watchdog: reloading brcmfmac driver" >&2
      ${pkgs.kmod}/bin/modprobe -r brcmfmac_wcc 2>/dev/null || true
      ${pkgs.kmod}/bin/modprobe -r brcmfmac 2>/dev/null || true
      ${pkgs.coreutils}/bin/sleep 2
      ${pkgs.kmod}/bin/modprobe brcmfmac || true
    elif [ "$fails" -ge 6 ]; then
      echo "wifi-watchdog: still offline after $fails checks; rebooting" >&2
      ${pkgs.coreutils}/bin/rm -f "$state_file"
      exec ${pkgs.systemd}/bin/systemctl reboot
    fi
  '';
in
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/common.nix
    ../../modules/git-status.nix
    ./kiosk.nix
  ];

  networking.hostName = "mhrCameraDisplay";

  homelab.gitStatus = {
    enable = true;
    repoPath = "/home/nixos/nixos-config";
    user = "nixos";
    hostLabel = "mhrCameraDisplay";
  };

  # Native node-exporter (Docker is off here) so homelab's Prometheus can
  # scrape git_status.prom over Tailscale (tailscale0 is a trusted interface).
  services.prometheus.exporters.node = {
    enable = true;
    port = 9100;
    enabledCollectors = [ "textfile" ];
    extraFlags = [ "--collector.textfile.directory=/var/lib/node-exporter/textfile" ];
  };

  # Boots firmware -> U-Boot -> /boot/extlinux/extlinux.conf, so common.nix's
  # systemd-boot has to go or the two conflict.
  boot.loader = {
    systemd-boot.enable = lib.mkForce false;
    efi.canTouchEfiVariables = lib.mkForce false;
    grub.enable = false;
    generic-extlinux-compatible.enable = true;
  };

  # The last console= wins, so tty0 stays primary and boot output reaches the
  # panel.
  boot.kernelParams = [
    "console=ttyS0,115200n8"
    "console=ttyAMA0,115200n8"
    "console=tty0"
  ];

  # Mesa and GBM for the VideoCore GPU. Without /run/opengl-driver mpv cannot
  # create a GBM device.
  hardware.graphics.enable = true;

  # brcmfmac firmware for the onboard BCM43455; no wlan0 without it.
  hardware.enableRedistributableFirmware = true;

  # Stop BCM43455 firmware from roaming across BSSIDs on its own; the display
  # is stationary and firmware roams trigger brcmf_set_channel errors and
  # silent Wi-Fi lockups.
  boot.extraModprobeConfig = ''
    options brcmfmac roamoff=1
  '';

  # Wifi credentials stay in NetworkManager on disk: declaring the PSK needs
  # sops, which this host has no setup for.
  networking.networkmanager = {
    enable = true;
    wifi.powersave = false;
  };

  systemd.services.wifi-watchdog = {
    description = "Recover or reboot if wlan0 silently stops passing traffic";
    serviceConfig = {
      Type = "oneshot";
      RuntimeDirectory = "wifi-watchdog";
      RuntimeDirectoryPreserve = "yes";
      ExecStart = "${wifiWatchdog}";
    };
  };

  systemd.timers.wifi-watchdog = {
    description = "Check LAN gateway reachability over wlan0";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "3min";
      OnUnitActiveSec = "60s";
      AccuracySec = "5s";
    };
  };

  # Native rather than the container the x86 hosts run, since Docker is off
  # here. Authenticate once with `sudo tailscale up`; the state in
  # /var/lib/tailscale survives rebuilds. Reject advertised subnet routes so
  # LAN RTSP traffic to mhrLab (192.168.0.200) stays direct over wlan0.
  services.tailscale = {
    enable = true;
    useRoutingFeatures = "none";
    extraSetFlags = [ "--accept-routes=false" ];
  };
  networking.firewall.trustedInterfaces = [ "tailscale0" ];

  # No containers here, so skip common.nix's Docker and its SD-card wear.
  virtualisation.docker.enable = lib.mkForce false;
  virtualisation.docker.rootless.enable = lib.mkForce false;

  # Password set by hand with `passwd`, for the physical console only: SSH is
  # key-only.
  users.users.nixos = {
    isNormalUser = true;
    extraGroups = [
      "networkmanager"
      "wheel"
    ];
    openssh.authorizedKeys.keys = import ../../modules/ssh-keys.nix;
  };

  # Unattended `nixos-rebuild` over SSH.
  security.sudo.wheelNeedsPassword = false;

  # 1GB of RAM: nix evaluation alone OOMs without swap. common.nix enables zram
  # to take most of it; the SD card file is the backstop for build peaks.
  swapDevices = [
    {
      device = "/swapfile";
      size = 2048;
    }
  ];

  environment.systemPackages = with pkgs; [
    git
    vim
    ddcutil
    mpv
    ffmpeg
  ];

  system.stateVersion = "26.05";
}

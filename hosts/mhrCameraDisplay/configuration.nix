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

  # Wifi credentials stay in NetworkManager on disk: declaring the PSK needs
  # sops, which this host has no setup for.
  networking.networkmanager = {
    enable = true;
    wifi.powersave = false;
  };

  # Native rather than the container the x86 hosts run, since Docker is off
  # here. Authenticate once with `sudo tailscale up`; the state in
  # /var/lib/tailscale survives rebuilds.
  services.tailscale = {
    enable = true;
    useRoutingFeatures = "none";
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

  # 1GB of RAM: nix evaluation alone OOMs without swap. zram takes most of it,
  # the SD card file is the backstop for build peaks.
  zramSwap.enable = true;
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

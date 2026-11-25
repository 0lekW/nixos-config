# Raspberry Pi 4 Model B driving a 14" NT140FHM-N47 eDP panel through an
# HDMI->eDP controller board. Destined for the mhr household as a camera wall
# display; it sits on Olek's LAN while it is being built.
#
# Deliberately NOT using nixos-hardware's raspberry-pi-4 module. The generic
# aarch64 kernel from the official SD image already drives HDMI, the onboard
# BCM43455 wifi and ethernet on this board. The vendor kernel brings more
# breakage than it fixes here, so only revisit if something concrete needs it.
{
  lib,
  pkgs,
  ...
}:

{
  imports = [
    ./hardware-configuration.nix
    ../../modules/common.nix
    ./kiosk.nix
  ];

  networking.hostName = "mhrCameraDisplay";

  # common.nix assumes an x86 box with UEFI. This one boots
  # firmware -> U-Boot -> /boot/extlinux/extlinux.conf, so systemd-boot has to
  # go or the two bootloader modules conflict and the Pi stops booting.
  boot.loader = {
    systemd-boot.enable = lib.mkForce false;
    efi.canTouchEfiVariables = lib.mkForce false;
    grub.enable = false;
    generic-extlinux-compatible.enable = true;
  };

  # Same console list the SD image shipped with. The LAST console= wins, so
  # tty0 stays primary and boot output keeps landing on the panel. Drop tty0
  # and a black screen on boot looks like a display fault when it isn't.
  boot.kernelParams = [
    "console=ttyS0,115200n8"
    "console=ttyAMA0,115200n8"
    "console=tty0"
  ];

  # Mesa and the GBM backend for the VideoCore GPU. Without this there is no
  # /run/opengl-driver and mpv cannot create a GBM device, so it falls back to
  # software rendering or fails to start at all.
  hardware.graphics.enable = true;

  # brcmfmac firmware for the onboard BCM43455. Without this there is no wlan0
  # at all, and the box is unreachable until someone walks over with a cable.
  hardware.enableRedistributableFirmware = true;

  # The wifi credentials are held by NetworkManager on disk rather than
  # declared here, because the PSK would need sops and this host has no
  # secrets set up yet. common.nix already turns NetworkManager on; removing it
  # would strand the box the moment this config is switched to.
  networking.networkmanager.enable = true;

  # Native Tailscale, not the container the three x86 hosts run: Docker is off
  # here and there is no sops on this host, so an auth key would have nowhere
  # to live. Authenticate once by hand with `sudo tailscale up --accept-routes`;
  # the state in /var/lib/tailscale survives rebuilds.
  #
  # --accept-routes matters because mhrLab advertises its LAN as a subnet
  # route, which is how this box reaches Frigate while it sits on Olek's LAN.
  services.tailscale = {
    enable = true;
    useRoutingFeatures = "client";
  };
  networking.firewall.trustedInterfaces = [ "tailscale0" ];

  # No containers on this host. common.nix enables Docker for the three x86
  # servers, which is just SD-card wear and boot time on a kiosk.
  virtualisation.docker.enable = lib.mkForce false;
  virtualisation.docker.rootless.enable = lib.mkForce false;

  # Set by hand with `passwd`; only used at the physical console, since
  # common.nix leaves SSH key-only.
  users.users.nixos = {
    isNormalUser = true;
    extraGroups = [
      "networkmanager"
      "wheel"
    ];
    openssh.authorizedKeys.keys = [
      # Olek's desktop
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINp0RMo9XWxdu7y2ZcYpPm5+0Ne+QvcVa9guJYch8XyV alexw@DESKTOP-PGJ65GF"
    ];
  };

  # Keeps `nixos-rebuild` over SSH working unattended. This box is a headless
  # appliance on a LAN with key-only SSH; flip it back if that stops being true.
  security.sudo.wheelNeedsPassword = false;

  # This is a 1GB Pi 4. Nix evaluation alone OOMs on it with no swap, which is
  # how the first rebuild on this box died. zram absorbs most of the pressure
  # in RAM; the file on the SD card is the backstop for peaks during a build.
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
    # To find out whether the controller board exposes brightness over DDC/CI.
    # If `ddcutil detect` finds nothing, brightness is OSD-buttons-only and the
    # button board has to stay reachable in whatever case this ends up in.
    ddcutil
    # The kiosk player, and ffprobe for poking at streams by hand.
    mpv
    ffmpeg
  ];

  system.stateVersion = "26.05"; # installed from the 26.05 aarch64 SD image
}

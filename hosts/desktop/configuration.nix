{ config, lib, pkgs, ... }:

let
  voidSddm = pkgs.stdenv.mkDerivation {
    name = "void-sddm";
    src = pkgs.fetchFromGitHub {
      owner = "talyamm";
      repo = "VoidSDDM";
      rev = "main";
      sha256 = "sha256-Kt/ZoxLP6sJl3SvfPBhliI+D+d7OYKnd/kDgMzIXPxU=";
    };
    installPhase = ''
      mkdir -p $out/share/sddm/themes/voidsddm
      cp -r * $out/share/sddm/themes/voidsddm/
    '';
  };
in
{
  imports = [
    ./hardware-configuration.nix
  ];

  # Bootloader
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  boot.kernelModules = [ "hid_nintendo" "joydev" ];
  services.udev.packages = [ pkgs.dolphin-emu ];

  boot.supportedFilesystems = [ "cifs" ];

  # Hostname
  networking.hostName = "nixos-olek";
  networking.networkmanager.enable = true;

  networking.firewall.allowedUDPPorts = [ 24872 ];

  # Time zone
  time.timeZone = "Pacific/Auckland";

  # Locale
  i18n.defaultLocale = "en_NZ.UTF-8";

  # Enable Hyprland
  programs.hyprland = {
    enable = true;
    withUWSM = true;
    xwayland.enable = true;
  };

  # NVIDIA drivers for Hyprland
  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.nvidia = {
    modesetting.enable = true;
    powerManagement.enable = false;
    powerManagement.finegrained = false;
    open = false; # Use proprietary driver
    nvidiaSettings = true;
    package = config.boot.kernelPackages.nvidiaPackages.stable;
  };

  hardware.graphics = {
    enable = true;
    enable32Bit = true;
  };

  services.displayManager.sddm = {
    enable = true;
    wayland.enable = true;
    theme = "voidsddm";
    package = pkgs.kdePackages.sddm;
    extraPackages = [
      pkgs.kdePackages.qt6ct
      pkgs.kdePackages.qtdeclarative
      pkgs.kdePackages.qtsvg
      voidSddm
    ];
  };

  # Audio with PipeWire
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
    jack.enable = true;
  };

  # Enable polkit for authentication
  security.polkit.enable = true;

  # Docker
  virtualisation.docker = {
    enable = true;
  };

  # User account
  users.users.alex = {
    isNormalUser = true;
    description = "Alex";
    extraGroups = [ "networkmanager" "wheel" "video" "audio" "docker" ];
    shell = pkgs.bash;
  };

  # System packages
  environment.systemPackages = with pkgs; [
    claude-code

    # For nfs mount
    cifs-utils

    # Editor
    vim
    neovim

    # User applications
    spotify
    spotify-player
    discord
    steam
    slack
    kdePackages.kolourpaint
    vlc
    obsidian
    anki
    prismlauncher
    gamescope

    # Hyprland ecosystem
    hyprland
    hyprpaper
    hyprlock
    hypridle
    xdg-desktop-portal-hyprland
    waypaper

    # Wayland utilities
    waybar
    waybar-mpris
    mako
    fuzzel
    swww
    grim
    slurp
    wl-clipboard
    imv

    # Terminal & shell
    kitty

    # File manager
    nautilus

    # Browser
    firefox
    tor-browser

    # System utilities
    networkmanagerapplet
    playerctl
    gobject-introspection
    pavucontrol
    pulseaudio
    alsa-utils
    fastfetch
    cmatrix

    # Basic tools
    appimage-run
    vscode
    code-cursor
    gitFull
    wget
    curl
    htop
    btop
    tree
    unzip
    (python3.withPackages (ps: with ps; [
      pygobject3
      dbus-python
    ]))
    python312Packages.python-lsp-server

    # Dev
    gcc
    gnumake
    pkg-config
    gdb
    clang
    clang-tools
    python312Packages.black
    python312Packages.flake8
    cmake
    ripgrep
    fd
    fzf
    lazygit
    trash-cli
    ghostscript
    cppcheck
    lldb
    python312Packages.debugpy
    tectonic
    tree-sitter
    libarchive
    zlib
    p7zip
    unrar
    ffmpeg
    go

    # Fonts
    noto-fonts
    noto-fonts-cjk-sans
    noto-fonts-color-emoji
    font-awesome
    inter

    # GTK themes
    adwaita-icon-theme
    gnome-themes-extra

    # SDDM login theme (must be here so it lands in the system themes dir)
    voidSddm
  ];

  # Fonts
  fonts.packages = with pkgs; [
    noto-fonts
    noto-fonts-cjk-sans
    noto-fonts-color-emoji
    font-awesome
    nerd-fonts.jetbrains-mono
    nerd-fonts.fira-code
  ];

  # XDG portal for screen sharing etc
  xdg.portal = {
    enable = true;
    extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
    config.common.default = "*";
  };

  # Environment variables
  environment.sessionVariables = {
    NIXOS_OZONE_WL = "1"; # Hint electron apps to use wayland
    WLR_NO_HARDWARE_CURSORS = "1"; # Fix cursor on NVIDIA
    XCURSOR_THEME = "Adwaita";
    XCURSOR_SIZE = "24";
  };

  # Enable dconf (needed for some GTK apps)
  programs.dconf.enable = true;

  # Enable GNOME Keyring
  services.gnome.gnome-keyring.enable = true;

  # Enable GVFS (for Nautilus)
  services.gvfs.enable = true;

  # Allow unfree packages (NVIDIA drivers, Spotify, etc.)
  nixpkgs.config.allowUnfree = true;

  # Enable flakes
  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  # Garbage collection
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 7d";
  };

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. Don't change this.
  system.stateVersion = "25.05";
}

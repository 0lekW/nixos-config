{ config, pkgs, ... }:

let
  repo = "/home/alex/Documents/Git/nixos-config";
  dotfiles = "${repo}/hosts/desktop/home/alex/dotfiles";
  link = path: config.lib.file.mkOutOfStoreSymlink "${dotfiles}/${path}";
in
{
  home.username = "alex";
  home.homeDirectory = "/home/alex";

  home.stateVersion = "25.05";

  home.sessionPath = [ "$HOME/.local/bin" ];

  programs.bash = {
    enable = true;
    shellAliases = {
      ls = "ls --color=auto";
      grep = "grep --color=auto";
      nixconf = "nvim ${repo}/hosts/desktop/configuration.nix";
      hyprconf = "nvim ~/.config/hypr/hyprland.lua";
      waves = "~/Documents/Git/xmbWavpp/waves";
      manga = "~/Documents/Git/yomucli/build/yomucli ~/Documents/Manga";
      books = "~/Documents/Git/yomucli/build/yomucli ~/Documents/Books";
    };
    bashrcExtra = ''
      PS1='[\u@\h \W]\$ '
    '';
  };

  xdg.configFile = {
    "hypr".source = link "hypr";
    "waybar".source = link "waybar";
    "kitty".source = link "kitty";
    "fuzzel".source = link "fuzzel";
    "fastfetch".source = link "fastfetch";
    "waypaper".source = link "waypaper";
    "nvim".source = link "nvim";
    "mako".source = link "mako";
    "btop".source = link "btop";
    "scripts".source = link "scripts";
  };
}

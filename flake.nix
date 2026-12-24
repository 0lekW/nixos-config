{
  description = "Flake-based NixOS config for homelab";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    # mhrLab was installed from a 26.05 ISO; keep it there rather than downgrade.
    nixpkgs-mhrlab.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixpkgs-desktop.url = "github:NixOS/nixpkgs/nixos-26.11";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";

    # Not set to follow nixpkgs: sops-nix tracks unstable and its helper
    # needs a newer Go than nixos-25.05 ships.
    sops-nix.url = "github:Mic92/sops-nix";

    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs-desktop";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-mhrlab,
      nixpkgs-desktop,
      nixpkgs-unstable,
      flake-utils,
      sops-nix,
      home-manager,
      ...
    }:
    let
      system = "x86_64-linux";
      # Parameterised by system because mhrCameraDisplay is a Pi (aarch64) and
      # the rest are x86_64.
      mkUnstableOverlay =
        system: final: prev: {
          unstable = import nixpkgs-unstable {
            inherit system;
            config.allowUnfree = true;
          };
        };
      overlay-unstable = mkUnstableOverlay system;
    in
    {
      nixosConfigurations.homelab = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          (
            { ... }:
            {
              nixpkgs.overlays = [ overlay-unstable ];
            }
          )
          sops-nix.nixosModules.sops
          # Build the secrets helper from sops-nix's own nixpkgs, not ours.
          { sops.package = sops-nix.packages.${system}.sops-install-secrets; }
          { system.configurationRevision = self.rev or "dirty"; }
          ./hosts/homelab/configuration.nix
        ];
      };

      nixosConfigurations.homelab_zfs = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          (
            { ... }:
            {
              nixpkgs.overlays = [ overlay-unstable ];
            }
          )
          sops-nix.nixosModules.sops
          { sops.package = sops-nix.packages.${system}.sops-install-secrets; }
          { system.configurationRevision = self.rev or "dirty"; }
          ./hosts/homelab_zfs/configuration.nix
        ];
      };

      # Jozef's machine, on his own LAN. Olek reaches it over Tailscale.
      nixosConfigurations.mhrLab = nixpkgs-mhrlab.lib.nixosSystem {
        inherit system;
        modules = [
          (
            { ... }:
            {
              nixpkgs.overlays = [ overlay-unstable ];
            }
          )
          sops-nix.nixosModules.sops
          { sops.package = sops-nix.packages.${system}.sops-install-secrets; }
          { system.configurationRevision = self.rev or "dirty"; }
          ./hosts/mhrLab/configuration.nix
        ];
      };

      # Pi 4 driving a 14" eDP panel, bound for the mhr household. Shares
      # nixpkgs-mhrlab because it was installed from a 26.05 SD image, not
      # because it has anything else to do with mhrLab's hardware.
      # No sops-nix: this host has no secrets yet.
      nixosConfigurations.mhrCameraDisplay = nixpkgs-mhrlab.lib.nixosSystem {
        system = "aarch64-linux";
        modules = [
          (
            { ... }:
            {
              nixpkgs.overlays = [ (mkUnstableOverlay "aarch64-linux") ];
            }
          )
          { system.configurationRevision = self.rev or "dirty"; }
          ./hosts/mhrCameraDisplay/configuration.nix
        ];
      };

      nixosConfigurations.desktop = nixpkgs-desktop.lib.nixosSystem {
        inherit system;
        modules = [
          home-manager.nixosModules.home-manager
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.backupFileExtension = "hm-bak";
            home-manager.users.alex = import ./hosts/desktop/home/alex/home.nix;
          }
          { system.configurationRevision = self.rev or "dirty"; }
          ./hosts/desktop/configuration.nix
        ];
      };
    };
}

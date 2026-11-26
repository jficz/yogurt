{
  description = "Yogurt — private AI meeting notes, with no bot in your call";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    {
      self,
      nixpkgs,
    }:
    let
      lib = nixpkgs.lib;
      supportedSystems = [
        "x86_64-linux"
        "aarch64-darwin"
      ];
      forSystems = lib.genAttrs supportedSystems;
      perSystem =
        system:
        import ./nix/default.nix {
          inherit self lib system;
          pkgs = nixpkgs.legacyPackages.${system};
        };
    in
    {
      packages = forSystems (system: (perSystem system).packages);
      devShells = forSystems (system: {
        default = (perSystem system).devShell;
      });
      checks = forSystems (system: (perSystem system).checks);

      # the module with a default package wired in: programs.yogurt.enable
      # installs this flake's build for the host system (pkgs.system — the
      # same nixpkgs instance home-manager evaluates with)
      homeManagerModules.yogurt =
        {
          pkgs,
          lib,
          ...
        }:
        {
          imports = [ ./nix/hm-module.nix ];
          config.programs.yogurt.package = lib.mkDefault self.packages.${pkgs.system}.yogurt;
        };
    };
}

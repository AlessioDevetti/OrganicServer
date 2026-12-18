{
  description = "OrganicServer — NixOS GitOps harness (IPv6-first dual-stack, Docker Compose, Gitea)";

  inputs = {
    # Pin espliciti: eseguire `nix flake lock` e committare flake.lock dopo il primo lock.
    nixpkgs.url = "github:NixOS/nixpkgs/d33083e70a19ddc785e800fe616d5458c4651efb";
    sops-nix = {
      url = "github:Mic92/sops-nix/c60841d57ffe90c58b845298e873b63cca15afdd";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, sops-nix, ... }@inputs:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in {
      nixosConfigurations.target = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = {
          inherit inputs;
          revision = self.rev or (self.dirtyRev or "unknown");
        };
        modules = [
          ./hosts/target/default.nix
          sops-nix.nixosModules.sops
        ];
      };

      checks.x86_64-linux.target =
        self.nixosConfigurations.target.config.system.build.toplevel;

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}

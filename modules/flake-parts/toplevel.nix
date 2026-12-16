# Top-level flake glue to get our configuration working
{ inputs, lib, self, ... }:

{
  imports = [
    inputs.nixos-unified.flakeModules.default
    inputs.nixos-unified.flakeModules.autoWire
  ];
  perSystem = { self', pkgs, ... }: {
    # For 'nix fmt'
    formatter = pkgs.nixpkgs-fmt;

    # Enables 'nix run' to activate.
    packages.default = self'.packages.activate;

    # Every fleet machine's system (fleet.nix). Config validation lives in each
    # module's `home.checks`, which these builds include.
    checks = lib.mapAttrs'
      (name: _: lib.nameValuePair "nixos-${name}" self.nixosConfigurations.${name}.config.system.build.toplevel)
      (import ../../fleet.nix);
  };
}

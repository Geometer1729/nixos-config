{ config, lib, ... }:
let
  fleet = import ../../fleet.nix;
in
{
  imports = [ ./cache.nix ];

  assertions = [{
    assertion = fleet.${config.networking.hostName} or { } ? builder;
    message = "builder: give ${config.networking.hostName} a builder entry in fleet.nix so the others build on it";
  }];

  nix.settings.system-features = fleet.${config.networking.hostName}.builder.supportedFeatures;
  # Dedicated restricted nix-ssh user for remote builds (ForceCommand nix-daemon --stdio;
  # no login shell), authenticated by per-client PQ keys (modules/nixos/useBuilders.nix).
  nix.sshServe = {
    enable = true;
    write = true;
    protocol = "ssh-ng";
    trusted = true;
    # Every fleet machine that builds here (fleet.nix).
    keys = lib.catAttrs "builderKey" (lib.attrValues fleet);
  };
}

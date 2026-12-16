{ config, lib, ... }:
let
  fleet = import ../../fleet.nix;
in
{
  sops.secrets.nix-builder-key.sopsFile = ./secrets/${config.networking.hostName}.yaml;

  assertions = [{
    assertion = fleet.${config.networking.hostName} or { } ? builderKey;
    message = "useBuilders: give ${config.networking.hostName} a builderKey in fleet.nix, the public half of its nix-builder-key secret";
  }];

  nix = {
    settings.builders-use-substitutes = true;
    distributedBuilds = true;
    # The fleet's builders (fleet.nix). Their host keys are in programs.ssh.knownHosts.
    buildMachines = lib.mapAttrsToList
      (name: host: {
        hostName = name;
        protocol = "ssh-ng";
        sshKey = config.sops.secrets.nix-builder-key.path;
        sshUser = "nix-ssh";
        system = "x86_64-linux";
        inherit (host.builder) supportedFeatures maxJobs speedFactor;
        mandatoryFeatures = [ ];
      })
      (lib.filterAttrs (name: host: host ? builder && name != config.networking.hostName) fleet);
  };
}

{ config, ... }:
{
  sops.secrets.nix-builder-key.sopsFile = ./secrets/${config.networking.hostName}.yaml;

  nix = {
    settings = {
      builders-use-substitutes = true;
      # Add durin as a substitute server, after cache.nixos.org (priority 40)
      substituters = [ "http://durin:5000?priority=50&retry-attempts=1" ];
      trusted-substituters = [ "http://durin:5000?priority=50&retry-attempts=1" ];
      trusted-public-keys = [ "am:Z8PSUn37U1JU2UXWxnfHPpMQDrCcXa3oLMvNCVPUz5s=" ];
    };
    distributedBuilds = true;
    buildMachines = [
      {
        hostName = "durin";
        protocol = "ssh-ng";
        publicHostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSUtwTGEwcW53ektTMkF1NlZrcmZEOFlvN1U5dWRzUkpNaHpEQnhFdjZmeDAgcm9vdEBhbQo=";
        sshKey = config.sops.secrets.nix-builder-key.path;
        sshUser = "nix-ssh";
        system = "x86_64-linux";
        # Match exactly what the builder machine supports
        supportedFeatures = [ "benchmark" "big-parallel" "kvm" "nixos-test" ];
        mandatoryFeatures = [ ];
        # Increase speed setting to prefer remote builder
        speedFactor = 2;
        maxJobs = 12;
      }
    ];
  };
}

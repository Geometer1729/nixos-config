{ config, ... }:
let
  fleet = import ../../fleet.nix;
in
{
  assertions = [{
    assertion = fleet.${config.networking.hostName} or { } ? cache;
    message = "cache: give ${config.networking.hostName} a cache entry in fleet.nix so the others substitute from it";
  }];

  sops.secrets.cache-priv-key.sopsFile = ./secrets/${config.networking.hostName}.yaml;

  nix.settings.secret-key-files = [ config.sops.secrets.cache-priv-key.path ];

  # Harmonia rather than nix-serve: 26.11's nix-serve builds without the Nix
  # Perl bindings (`nix.libs.nix-perl-bindings or null`), so every request
  # crashed its worker and clients hung. Same port (its default) and key.
  # Reached over Tailscale (`tailscale0` is in trustedInterfaces), so port 5000
  # stays closed on non-Tailscale interfaces.
  services.harmonia.cache = {
    enable = true;
    signKeyPaths = [ config.sops.secrets.cache-priv-key.path ];
  };

  environment.persistence."/persist/system".files = [
    "/var/cache-pub-key.pem"
  ];
}

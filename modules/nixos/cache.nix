{
  nix.settings.secret-key-files = [ "/var/cache-priv-key.pem" ];

  # Harmonia rather than nix-serve: 26.11's nix-serve builds without the Nix
  # Perl bindings (`nix.libs.nix-perl-bindings or null`), so every request
  # crashed its worker and clients hung. Same port (its default) and key.
  services.harmonia.cache = {
    enable = true;
    signKeyPaths = [ "/var/cache-priv-key.pem" ];
  };

  networking.firewall.allowedTCPPorts = [ 5000 ];

  environment.persistence."/persist/system".files = [
    "/var/cache-priv-key.pem"
    "/var/cache-pub-key.pem"
  ];
}

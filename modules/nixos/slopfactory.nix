# slopfactory: a friend's Debian VM running this user's OpenCode server on
# port 4096, reached over its WireGuard network.
# Its wg0 (10.8.0.1, wg-quick) isn't managed here: each host's peer was added
# by hand to /etc/wireguard/wg0.conf there, with the AllowedIPs set below.
# Where his network is stays out of this public repo: the endpoint is the
# sops secret slopfactory-endpoint (host:port).
{ config, lib, pkgs, ... }:
let
  cfg = config.slopfactory;
  secret = "slopfactory-wg-${config.networking.hostName}";
  serverKey = "7fUbwXVfxKMjRcJl8e9ksk0zAoUTWEbQ62ObPp3Sekk=";
in
{
  options.slopfactory.address = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "10.8.0.3";
    description = "This host's address on slopfactory's WireGuard network (its peer's AllowedIPs there); null stays off it.";
  };

  config = lib.mkIf (cfg.address != null) {
    sops.secrets.${secret}.sopsFile = ./secrets/${config.networking.hostName}.yaml;
    sops.secrets.slopfactory-endpoint.sopsFile = ./secrets/${config.networking.hostName}.yaml;

    networking.wireguard.interfaces.slopfactory = {
      ips = [ "${cfg.address}/32" ];
      privateKeyFile = config.sops.secrets.${secret}.path;
      # No endpoint here; slopfactory-endpoint below sets it.
      peers = [{
        name = "slopfactory";
        publicKey = serverKey;
        allowedIPs = [ "10.8.0.0/24" ];
        persistentKeepalive = 25;
      }];
    };

    # Sets the secret endpoint when the interface comes up, retrying until DNS
    # works (boot, a laptop joining a network), and every 5 minutes after, so
    # the name is re-resolved when his home address changes.
    systemd.services.slopfactory-endpoint = {
      description = "Point the slopfactory WireGuard peer at its endpoint";
      after = [ "wireguard-slopfactory.service" ];
      bindsTo = [ "wireguard-slopfactory.service" ];
      wantedBy = [ "wireguard-slopfactory.service" ];
      startAt = "*:0/5";
      path = [ pkgs.wireguard-tools ];
      script = ''
        wg set slopfactory peer ${serverKey} endpoint "$(<${config.sops.secrets.slopfactory-endpoint.path})"
      '';
      serviceConfig = {
        Type = "oneshot";
        Restart = "on-failure";
        RestartSec = 30;
      };
    };

    # opencode-remote reaches the server at http://slopfactory:<port>.
    networking.hosts."10.8.0.1" = [ "slopfactory" ];
    programs.ssh.knownHosts.slopfactory = {
      hostNames = [ "slopfactory" "10.8.0.1" ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGAheWw5b6NIfPnJvwyjocspjQjgzJLrGFbLW3RZKjgv";
    };
  };
}

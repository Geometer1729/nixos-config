{ config, lib, ... }:
{
  services.taskchampion-sync-server = {
    enable = true;
    dynamicUser = false;
    host = "0.0.0.0"; # Reached over Tailscale (`tailscale0` is in trustedInterfaces).
    port = 8888;
    openFirewall = false;
  };

  # Persist data if using impermanence
  environment.persistence."/persist/system" = lib.mkIf (config ? environment.persistence) {
    directories = [
      config.services.taskchampion-sync-server.dataDir
    ];
  };
}

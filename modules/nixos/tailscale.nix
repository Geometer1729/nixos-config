{ config, pkgs, lib, ... }:

{
  # Enable Tailscale VPN
  services.tailscale = {
    enable = true;
    useRoutingFeatures = lib.mkDefault "client";
    # These are only applied by the tailscale-reset thing.
    # SSH stays exclusively on OpenSSH with our own keys (no Tailscale SSH).
    extraUpFlags = [
      "--accept-routes"
      "--accept-dns"
      "--operator=${config.mainUser}"
    ];
  };

  # Reset Tailscale preferences on boot to match NixOS config
  # This ensures manual `tailscale set` commands don't persist unexpectedly
  # Uses `tailscale up --reset` to enforce complete desired state
  systemd.services.tailscale-reset-prefs = {
    description = lib.mkDefault "Reset Tailscale preferences to NixOS defaults";
    after = [ "tailscaled.service" ];
    wants = [ "tailscaled.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = lib.mkDefault ''
      # Wait for tailscaled to be ready
      sleep 2
      ${pkgs.tailscale}/bin/tailscale up --reset ${lib.concatStringsSep " " config.services.tailscale.extraUpFlags}
    '';
  };

  networking.firewall.trustedInterfaces = [ "tailscale0" ];

  # Ensure tailscale package is available in system
  environment.systemPackages = with pkgs; [
    tailscale
  ];

  # Auto-start tailscale daemon on boot
  systemd.services.tailscaled = {
    wantedBy = [ "multi-user.target" ];
  };
}

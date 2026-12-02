{ config, pkgs, lib, ... }:

{
  # Enable Tailscale VPN
  services.tailscale = {
    enable = true;
    useRoutingFeatures = lib.mkDefault "client";
    # These are only applied by the tailscale-reset thing.
    extraUpFlags = [
      "--ssh"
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

  # Enable the required kernel module for NAT traversal
  boot.kernel.sysctl = lib.mkIf (config.services.tailscale.useRoutingFeatures == "server") {
    "net.ipv4.ip_forward" = 1;
    "net.ipv6.conf.all.forwarding" = 1;
  };

  # Open firewall ports for Tailscale
  networking.firewall = {
    # Allow Tailscale traffic
    allowedUDPPorts = lib.mkIf (config.services.tailscale.useRoutingFeatures == "server") [ 41641 ];
    # Trust the Tailscale interface
    trustedInterfaces = [ "tailscale0" ];
  };

  # Ensure tailscale package is available in system
  environment.systemPackages = with pkgs; [
    tailscale
  ];

  # Auto-start tailscale daemon on boot
  systemd.services.tailscaled = {
    wantedBy = [ "multi-user.target" ];
    # Deploys SSH in over Tailscale, and deploy runs switch-to-configuration
    # inside that session (nh --no-systemd-run), so restarting tailscaled
    # mid-switch kills the switch halfway. A new tailscaled therefore only
    # starts on reboot or a manual `systemctl restart --no-block tailscaled`.
    # Remove once every host has systemd >= 261 (likely NixOS 26.11) and
    # deploy.sh no longer passes --no-systemd-run: nh >= 4.5.1 then runs
    # activation in a detached unit (`systemd-run --wait --output=cat`).
    restartIfChanged = false;
  };
}

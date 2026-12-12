{ flake, config, lib, ... }:
let
  inherit (flake) inputs;
  inherit (inputs) self;
in
{

  networking.hostName = "gimli";
  machine.hasGui = true;
  drive = "/dev/nvme0n1";
  nix.settings.max-jobs = 12;

  # Let the NixOS firewall handle tailscale0. Otherwise tailscaled accepts
  # unsolicited UDP 41641 before our firewall and installs forwarding rules.
  services.tailscale.extraUpFlags = [ "--netfilter-mode=off" ];
  # Docker needs IPv4 forwarding, but only its explicit rules should allow it.
  networking.firewall.extraCommands = "ip46tables -P FORWARD DROP";

  # The 500 MiB ESP must fit default/rescue initrds and the next update.
  boot.loader.grub.configurationLimit = lib.mkForce 3;

  # NixOS-level wifi configuration
  wifi = {
    enable = true;
    interface = "wlp0s20f3";
  };

  home-manager.users.${config.mainUser} = {
    fast_lock = true;
    #programs.alacritty.settings.font.size = pkgs.lib.mkForce 9;

    # Single monitor setup for laptop
    programs.hyprland-custom = {
      dualMonitor = false;
      primaryMonitor = "eDP-1,1920x1080@60,0x0,1";
      battery = true;
    };
  };

  imports =
    with self.nixosModules;
    [
      ./hardware.nix
      workstation
      useBuilders
    ];
}

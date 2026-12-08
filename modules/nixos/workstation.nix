{ flake, config, lib, ... }:
let
  inherit (flake) inputs;
  inherit (inputs) self;
in
{

  nixos-unified.sshTarget = "${config.mainUser}@${config.networking.hostName}";
  system.stateVersion = "25.05";

  # HACK: these services added a 90 second wait to every rebuild.
  # Remove when: both default to false in nixpkgs (they do in 26.11; drop and
  # check a rebuild doesn't wait).
  virtualisation.virtualbox.guest.enable = false;
  services.tcsd.enable = false;

  home-manager.users = {
    root.imports = [ (self + /configurations/users/root.nix) ];
  };

  nix.sshServe.keys = import ../../ssh-authorized-keys.nix;

  services.tailscale = {
    useRoutingFeatures = "server";
    extraUpFlags = lib.mkAfter [ "--advertise-exit-node" ];
  };

  imports =
    with self.nixosModules;
    [
      #inputs
      inputs.nur.modules.nixos.default
      (self + /configurations/users/yixin)
      #self
      base
      brave
      bt
      chatgpt
      docker
      fwupd
      gaming
      gh-noto
      hex
      hyprland
      kde
      main
      work
      wifi
      #xlibre #honestly I think nixpkgs is breaking this on purpose :(
      yubikey
      hm-fallback
    ];
}

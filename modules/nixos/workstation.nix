{ flake, config, lib, ... }:
let
  inherit (flake) inputs;
  inherit (inputs) self;
in
{

  nixos-unified.sshTarget = "${config.mainUser}@${config.networking.hostName}";
  system.stateVersion = "25.05";

  home-manager.users = {
    root.imports = [ (self + /configurations/users/root.nix) ];
    ${config.mainUser}.tasks.import.enable = true;
  };

  sops.secrets = lib.genAttrs
    [
      "linear_api_key"
      "github_token"
      "gitea"
      "slack_mcp_client_id"
      "slack_mcp_client_secret"
      "slack_session_token"
      "slack_session_cookie"
    ]
    (_: {
      sopsFile = ./secrets/workstations.yaml;
      owner = config.mainUser;
    });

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
      yubikey
      hm-fallback
    ];
}

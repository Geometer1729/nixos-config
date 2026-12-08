{ config, ... }:
{
  imports = [ ./steam.nix ];

  home-manager.users = {
    ${config.mainUser}.imports = [ ./home.nix ];
    yixin.imports = [ ./home.nix ];
  };

  environment.persistence."/persist/system".users.${config.mainUser}.directories = [
    ".local/share/PrismLauncher"
    ".local/share/Steam"
  ];
}

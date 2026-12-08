{ flake, config, lib, ... }:
{
  imports = [ ./steam.nix ];

  # HACK: Prism Launcher nightly, because the nixpkgs release kept failing Microsoft
  # account sign-in ("auth issues", January 2026).
  # Remove when: nixpkgs' prismlauncher signs in reliably with this overlay off; then
  # drop the prismlauncher input and prismlauncher.cachix.org from nix/default.nix.
  #
  # Applied before our local runtime-library overlay (overlays/prismlauncher.nix).
  nixpkgs.overlays = lib.mkBefore [ flake.inputs.prismlauncher.overlays.default ];

  home-manager.users = {
    ${config.mainUser}.imports = [ ./home.nix ];
    yixin.imports = [ ./home.nix ];
  };

  environment.persistence."/persist/system".users.${config.mainUser}.directories = [
    ".local/share/PrismLauncher"
    ".local/share/Steam"
  ];
}

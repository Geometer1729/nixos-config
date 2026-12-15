{ flake, lib, pkgs, ... }:
let
  unstable = import flake.inputs.nixpkgs-unstable {
    system = pkgs.stdenv.hostPlatform.system;
    config.allowUnfree = true;
  };
  stableDiscordFixed = lib.hasInfix "localModulesRoot"
    (builtins.readFile (pkgs.path + "/pkgs/by-name/di/discord/linux.nix"));
in
{
  home.packages = with pkgs; [
    # Communication apps
    # HACK: nixos-26.11's Discord 1.0.171 dies on launch with "Cannot find module
    # 'discord_desktop_core'": the host dropped its legacy module loader and the package
    # doesn't point build_info.json's localModulesRoot at the packaged modules.
    # nixpkgs-unstable carries the fix.
    # Upstream: NixOS/nixpkgs#602224
    # Remove when: nixos-26.11's discord sets localModulesRoot (the warning below fires).
    (lib.warnIf stableDiscordFixed
      "communication: nixos-26.11's discord now sets localModulesRoot; drop the nixpkgs-unstable Discord hack"
      unstable.discord)
    element-desktop # matrix client
    signal-desktop
    # zoom-us # video calls
  ];
}

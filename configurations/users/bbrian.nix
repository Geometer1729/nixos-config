# Home Manager profile, composed by the NixOS configuration.
{ flake, lib, machine, ... }:
let
  inherit (flake) inputs;
  inherit (inputs) self;
in
{
  home.stateVersion = "25.05";
  home.username = "bbrian";
  home.homeDirectory = "/home/bbrian";

  imports = (with self.homeModules; [
    ./bbrian/git.nix
    ./bbrian/scripts.nix
    inputs.nixvim.homeModules.nixvim

    ranger

    # System configuration
    system
    development

    # Core functionality
    anki
    git
    nvim
    scripts
    ssh
    syncthing
    tasks
    systemd-failure-notifications
    tea
    tmux
    zsh
    claude
    opencode
  ]) ++ lib.optionals machine.hasGui (with self.homeModules; [
    ghostty
    notify-sync
    dependabot-notifications
    desktop
    media
    communication
    work
  ]);

  # HACK: speech-dispatcher comes in as a dependency and its user units kept
  # failing; nothing here uses it, so its units are emptied and NIXOS_SPEECH
  # (also set for Discord in modules/nixos/hyprland/home) turns it off.
  # Remove when: nothing installed pulls in speech-dispatcher, or its units
  # start cleanly without this (check `systemctl --user --failed`).
  home.sessionVariables.NIXOS_SPEECH = "False";
  systemd.user.services.speech-dispatcher = lib.mkForce { };
  systemd.user.sockets.speech-dispatcher = lib.mkForce { };

}

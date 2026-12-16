{ config, lib, osConfig, pkgs, ... }:
let
  me = {
    User = config.home.username;
    IdentityFile = "${config.home.homeDirectory}/.ssh/id_ed25519";
  };
  sshOpen = config.scripts.ssh.packages.ssh-open;
  # Kept out of home.packages so it only shadows xdg-open in SSH sessions.
  xdgOpenShim = pkgs.runCommand "ssh-open-xdg-open" { } ''
    mkdir -p $out/bin
    ln -s ${sshOpen}/bin/ssh-open $out/bin/xdg-open
  '';
in
{
  scripts.ssh = {
    directory = ./.;
    extras = with pkgs; [ getent iproute2 tmux ];
  };

  # Send browser launches from SSH sessions back to the connecting machine.
  programs.zsh.envExtra = ''
    if [[ -n $SSH_CONNECTION ]]; then
      export BROWSER=${sshOpen}/bin/ssh-open
      path=(${xdgOpenShim}/bin ''${path:#${xdgOpenShim}/bin})
    fi
  '';

  # Enable ssh-agent for regular SSH key management
  services.ssh-agent.enable = true;

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;
    # Secret HostNames (modules/nixos/ssh.nix). Included first, so they win.
    # Only the owner may: ssh rejects an Include owned by someone else, which
    # broke root's (the nix-daemon's) remote builds.
    includes = lib.optional (config.home.username == osConfig.sops.secrets.ssh-hosts.owner)
      osConfig.sops.secrets.ssh-hosts.path;
    settings = {
      # Set TERM for hosts that don't have ghostty terminfo
      "*" = {
        SetEnv = { TERM = "xterm-256color"; };
        # Give up on a dead connection after ~30 s instead of hanging. A deploy
        # that restarts tailscaled kills nh's reused (ControlMaster) connection;
        # without this its next step waited forever on it.
        ServerAliveInterval = 10;
        ServerAliveCountMax = 3;
      };
      # The fleet authenticates both ways with ML-DSA hybrid keys only (host
      # and user keys in fleet.nix). IdentitiesOnly stops ssh-agent offering its
      # ed25519 key first. `~` keeps root (the nix-daemon's builds, which pass
      # their own key) off the user's key.
      ${lib.concatStringsSep " " (lib.attrNames (import ../../../fleet.nix))} = {
        IdentityFile = "~/.ssh/id_mldsa44_ed25519";
        IdentitiesOnly = true;
        HostKeyAlgorithms = [ "ssh-mldsa44-ed25519" "ssh-ed25519" ];
      };
      # Use Tailscale SSH for all .tail-scale.ts.net hosts
      "*.tail-scale.ts.net" = {
        ProxyCommand = "${pkgs.tailscale}/bin/tailscale nc %h %p";
        inherit (me) User;
      };
      # HostNames come from the secret include above.
      tub = me;
      capitol = me // {
        ProxyJump = "tub";
      };
    };
  };
}

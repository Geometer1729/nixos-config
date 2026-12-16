{ config, lib, ... }:
let
  keys = import ../../ssh-authorized-keys.nix;
  fleet = import ../../fleet.nix;
in
{
  services.openssh = {
    enable = true;
    # tailscale0 is trusted; opt in to off-tailnet recovery per host.
    openFirewall = lib.mkDefault false;
    # Keyboard-interactive would also allow password login through PAM.
    settings.PasswordAuthentication = false;
    settings.KbdInteractiveAuthentication = false;
  };
  users.users.${config.mainUser}.openssh.authorizedKeys.keys = keys;
  users.users.root.openssh.authorizedKeys.keys = keys;

  # Client Host blocks whose addresses stay out of this public repo (a friend's
  # network): HostName lines that ~/.ssh/config Includes first (modules/home/ssh).
  sops.secrets.ssh-hosts.owner = config.mainUser;

  # Each fleet machine's host keys, under its name (fleet.nix).
  programs.ssh.knownHosts = lib.concatMapAttrs
    (name: host: lib.listToAttrs (lib.imap0
      (index: publicKey: lib.nameValuePair "${name}-${toString index}" {
        hostNames = [ name ];
        inherit publicKey;
      })
      host.hostKeys))
    fleet // {
    # The rooted LG TV, by its tailnet name (modules/nixos/subtitle-finder/README.md).
    tv.publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHZsuzo9aHPTJn51EO+WYDnlZ0qWQcXkCLZ/7lgc5StA";
  };
}

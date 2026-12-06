{ config, ... }:
let
  keys = import ../../ssh-authorized-keys.nix;
in
{
  services.openssh = {
    enable = true;
    # Keys only. Keyboard-interactive is a password login through PAM, and port
    # 22 is open on every network.
    settings.PasswordAuthentication = false;
    settings.KbdInteractiveAuthentication = false;
  };
  users.users.${config.mainUser}.openssh.authorizedKeys.keys = keys;
  users.users.root.openssh.authorizedKeys.keys = keys;

  # Client Host blocks whose addresses stay out of this public repo (a friend's
  # network): HostName lines that ~/.ssh/config Includes first (modules/home/ssh).
  sops.secrets.ssh-hosts.owner = config.mainUser;

  programs.ssh.knownHosts = {
    durin.publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKpLa0qnwzKS2Au6VkrfD8Yo7U9udsRJMhzDBxEv6fx0";
    narvi.publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICtJxLeb6qRxO7NUBqrptGwY/UoHAUhqauY7IwhVzg+z";
    gimli.publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHVdkr6cMcuuKeM5jSC8uvkzehLpuSwb83FEKk0j/tu/";
    # The rooted LG TV, by its tailnet name (modules/nixos/subtitle-finder/README.md).
    tv.publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHZsuzo9aHPTJn51EO+WYDnlZ0qWQcXkCLZ/7lgc5StA";
  };
}

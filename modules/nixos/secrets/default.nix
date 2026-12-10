{ config, ... }:
{
  sops = {
    defaultSopsFile = ./common.yaml;
    defaultSopsFormat = "yaml";
    # Each host has its own root-owned post-quantum age key (`age-keygen -pq`).
    age.keyFile = "/persist/system/var/lib/sops-nix/key.txt";
    age.sshKeyPaths = [ ];
    gnupg.sshKeyPaths = [ ];

    # Only secrets genuinely shared across all hosts live here; host- and
    # role-specific secrets declare their own sopsFile in their owning module.
    secrets = {
      hosts.owner = config.mainUser;
      taskwarrior-sync-secret.owner = config.mainUser;
    };
  };

  # secret hosts
  environment.etc.hosts.mode = "0644";
  system.activationScripts.hosts = {
    deps = [ "setupSecrets" "etc" ];
    text = ''
      cat /run/secrets/hosts >> /etc/hosts
    '';
  };
}

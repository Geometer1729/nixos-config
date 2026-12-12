{ flake, config, lib, pkgs, ... }:
let
  inherit (flake) inputs;
in
{
  imports = with inputs.self.nixosModules; [
    base
    cache
    foundryvtt
    nginx
    subtitle-finder
    taskchampion
    useBuilders
    ./hardware.nix
  ];

  networking.hostName = "narvi";
  networking.useDHCP = true;
  machine.hasGui = false;
  storageHealth.notificationHost = "durin";
  # Receives durin's kernel messages and heartbeats.
  crashCapture.receiver.interface = "eno1";

  services.nginx.virtualHosts.default = {
    serverName = "bbrian.xyz";
    serverAliases = [ "www.bbrian.xyz" ];
    enableACME = true;
    forceSSL = true;
    root = ./www;
    locations."/".tryFiles = "$uri $uri/ =404";
  };

  home-manager.users.${config.mainUser} = hm: {
    # Keep management tools without enabling workstation hardware authentication.
    imports = [ ../../../modules/nixos/yubikey/home.nix ];
    home.sessionVariables.NH_FLAKE = lib.mkForce "github:Geometer1729/nixos-config";
    programs.git.signing.signByDefault = lib.mkForce false;
    tasks.dailies.enable = true;
    programs.opencode.context = lib.mkAfter (builtins.readFile ./AGENTS.md);
    # Agents here read and fix the config in ~/conf (persisted). The clone is anonymous,
    # so it can't push: narvi's commits would be unsigned (see ./AGENTS.md).
    home.activation.cloneConf = hm.lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      if [[ ! -e "$HOME/conf/.git" ]]; then
        run ${pkgs.git}/bin/git clone https://github.com/Geometer1729/nixos-config.git "$HOME/conf" \
          || echo "cloneConf: could not clone the config into ~/conf; it will retry next activation" >&2
      fi
    '';
    # These folders are backup targets on this host.
    services.syncthing.settings.folders = lib.genAttrs [ "documents" "pictures" "memes" ]
      (_: { type = "receiveonly"; });
  };

  # Samsung SSD 860 EVO 250GB, serial S3YHNX0KB88921Z.
  drive = "/dev/disk/by-id/wwn-0x5002538e40a0ae76";

  services.openssh = {
    openFirewall = true;
    settings = {
      PermitRootLogin = "prohibit-password";
    };
  };

  # The always-on host is the fleet's only exit node.
  services.tailscale = {
    useRoutingFeatures = "server";
    openFirewall = true;
    extraUpFlags = [ "--advertise-exit-node" ];
  };

  systemd.services.tailscale-reset-prefs = {
    description = "Apply declarative Tailscale preferences";
    script = ''
      # Initial tailnet authentication is intentionally interactive.
      if ! ${pkgs.tailscale}/bin/tailscale status >/dev/null 2>&1; then
        exit 0
      fi
      ${pkgs.tailscale}/bin/tailscale up --reset ${lib.escapeShellArgs config.services.tailscale.extraUpFlags}
    '';
  };

  users.users.root = {
    hashedPassword = "!";
  };
  users.users.${config.mainUser} = {
    hashedPassword = "!";
    linger = true;
  };
  users.groups.github-runner = { };
  users.users.github-runner = {
    isSystemUser = true;
    group = "github-runner";
  };
  environment.systemPackages = with pkgs; [ git tmux vim wakeonlan ];
  environment.persistence."/persist/system".directories = [
    {
      directory = "/var/lib/github-runner/cache-warmer";
      user = "github-runner";
      group = "github-runner";
      mode = "0700";
    }
    {
      directory = "/var/lib/cache-warmer";
      user = "github-runner";
      group = "github-runner";
      mode = "0750";
    }
    {
      directory = "/var/lib/narvi-auto-update";
      user = "root";
      group = "root";
      mode = "0700";
    }
  ];

  sops.secrets.github-runner-token.sopsFile = ../../../modules/nixos/secrets/narvi.yaml;

  services.github-runners.cache-warmer = {
    enable = true;
    url = "https://github.com/Geometer1729/nixos-config";
    tokenFile = config.sops.secrets.github-runner-token.path;
    user = "github-runner";
    group = "github-runner";
    extraLabels = [ "narvi" "cache-warmer" ];
    extraPackages = with pkgs; [ netcat-openbsd wakeonlan ];
    serviceOverrides.ReadWritePaths = [ "/var/lib/cache-warmer" ];
  };
  systemd.services.github-runner-cache-warmer.restartIfChanged = false;

  # Nightly 2 a.m. update completely independent of the GitHub runner: fetches
  # master, verifies the commit's GPG signature against Brian's YubiKey keys,
  # builds (hitting the warmed cache), and reboots only if the closure changed.
  systemd.services.narvi-auto-update = {
    description = "Verify signed master commit, build narvi, and reboot if changed";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    restartIfChanged = false;
    path = [
      config.nix.package
      pkgs.coreutils
      pkgs.git
      pkgs.gnugrep
      pkgs.gnupg
      pkgs.systemd
    ];
    serviceConfig.Type = "oneshot";
    script = ''
      set -euo pipefail

      gnupg=$(mktemp -d)
      chmod 700 "$gnupg"
      trap 'rm -rf "$gnupg"' EXIT
      export GNUPGHOME="$gnupg"

      gpg --batch --quiet --import \
        ${../../../modules/nixos/yubikey/primary.asc} \
        ${../../../modules/nixos/yubikey/backup.asc}
      printf '%s:6:\n%s:6:\n' \
        F9653665D8A4D6CE6385ADC5A1314A37485AD93E \
        2A686ED540C94BFA6FCA6E3A70FFEBFD294AFDCD \
        | gpg --batch --quiet --import-ownertrust

      repo=/var/lib/narvi-auto-update/repo
      if [[ ! -d "$repo/.git" ]]; then
        git clone --branch master --single-branch https://github.com/Geometer1729/nixos-config.git "$repo"
      else
        git -C "$repo" fetch --prune origin master
      fi

      raw=$(git -C "$repo" verify-commit --raw origin/master 2>&1) || {
        echo "Refusing to update: origin/master failed GPG signature verification" >&2
        printf '%s\n' "$raw" >&2
        exit 1
      }
      if ! grep -q '^\[GNUPG:\] VALIDSIG ' <<<"$raw" || ! grep -q '^\[GNUPG:\] TRUST_ULTIMATE ' <<<"$raw"; then
        echo "Refusing to update: origin/master signature is not ultimately trusted" >&2
        printf '%s\n' "$raw" >&2
        exit 1
      fi

      git -C "$repo" checkout --detach --force origin/master
      target=$(nix build --no-link --print-out-paths "$repo#nixosConfigurations.narvi.config.system.build.toplevel")
      current=$(readlink -f /run/current-system)

      if [[ "$target" == "$current" ]]; then
        echo "narvi is already running $target; no update or reboot needed"
        exit 0
      fi

      echo "Updating narvi: $current -> $target"
      nix-env -p /nix/var/nix/profiles/system --set "$target"
      "$target/bin/switch-to-configuration" boot
      systemctl reboot
    '';
  };

  systemd.timers.narvi-auto-update = {
    description = "Nightly signed auto-update for narvi";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 02:00:00 America/New_York";
      AccuracySec = "1m";
      Persistent = false;
    };
  };

  nix = {
    package = pkgs.nixVersions.stable;
    settings = {
      max-jobs = 2;
      # Preserve this cache server's upstreams rather than substituting from itself.
      substituters = lib.mkForce [ "https://cache.nixos.org/" "http://durin:5000?priority=50&retry-attempts=1" ];
      trusted-substituters = lib.mkForce [ "http://durin:5000?priority=50&retry-attempts=1" ];
      trusted-public-keys = lib.mkForce [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        "am:Z8PSUn37U1JU2UXWxnfHPpMQDrCcXa3oLMvNCVPUz5s="
      ];
    };
  };

  system.stateVersion = "26.05";
}

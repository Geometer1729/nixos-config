{ flake, config, lib, pkgs, ... }:
let
  inherit (flake) inputs;
  scheduleReboot = pkgs.writeShellScriptBin "schedule-narvi-reboot" ''
    set -euo pipefail
    export TZ=America/New_York

    now=$(${pkgs.coreutils}/bin/date +%s)
    next=$(${pkgs.coreutils}/bin/date -d "today 02:00" +%s)
    if (( next <= now )); then
      next=$(${pkgs.coreutils}/bin/date -d "tomorrow 02:00" +%s)
    fi

    unit="narvi-reboot-$next"
    if ${pkgs.systemd}/bin/systemctl is-active --quiet "$unit.timer"; then
      echo "Reboot already scheduled for $(${pkgs.coreutils}/bin/date -d "@$next")"
      exit 0
    fi

    ${pkgs.systemd}/bin/systemd-run \
      --unit="$unit" \
      --description="Reboot narvi after cache update" \
      --on-calendar="*-*-* 02:00:00 America/New_York" \
      --timer-property=AccuracySec=1s \
      --collect \
      ${pkgs.systemd}/bin/systemctl reboot
    echo "Reboot scheduled for $(${pkgs.coreutils}/bin/date -d "@$next")"
  '';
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
    tasks.import.enable = true;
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
  ];

  services.github-runners.cache-warmer = {
    enable = true;
    url = "https://github.com/Geometer1729/nixos-config";
    tokenFile = "/persist/system/secrets/github-runner-token";
    user = "github-runner";
    group = "github-runner";
    extraLabels = [ "narvi" "cache-warmer" ];
    extraPackages = with pkgs; [ netcat-openbsd wakeonlan ];
    serviceOverrides.ReadWritePaths = [ "/var/lib/cache-warmer" ];
  };
  systemd.services.github-runner-cache-warmer.restartIfChanged = false;
  systemd.paths.cache-warmer-activate = {
    description = "Watch for a cache-warmer activation request";
    wantedBy = [ "multi-user.target" ];
    pathConfig = {
      PathExists = "/var/lib/cache-warmer/activate";
      Unit = "cache-warmer-activate.service";
    };
  };
  systemd.services.cache-warmer-activate = {
    description = "Activate narvi and schedule its reboot";
    restartIfChanged = false;
    serviceConfig.Type = "oneshot";
    script = ''
      set -euo pipefail
      status_dir=/var/lib/cache-warmer
      rm -f "$status_dir/activate" "$status_dir/activation-success" "$status_dir/activation-failed"
      trap 'printf "Activation failed with exit code %s\n" "$?" > "$status_dir/activation-failed"' ERR

      target=$(${pkgs.coreutils}/bin/readlink -e /var/lib/cache-warmer/narvi)
      case "$target" in
        /nix/store/*-nixos-system-narvi-*) ;;
        *)
          echo "Refusing to activate unexpected path: $target" >&2
          exit 1
          ;;
      esac
      # Record it as a generation, so GRUB and rollbacks can reach it.
      ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --set "$target"
      "$target/bin/switch-to-configuration" switch
      ${scheduleReboot}/bin/schedule-narvi-reboot
      printf 'Activated %s\n' "$target" > "$status_dir/activation-success"
    '';
  };

  nix = {
    package = pkgs.nixVersions.stable;
    settings = {
      max-jobs = 2;
      # HACK: durin's cache has no `retry-attempts=1` here, unlike nix/default.nix and
      # useBuilders.nix: narvi runs Nix stable, and 2.34 lacked that store setting.
      # Remove when: narvi's nix.package is Nix >= 2.35 (it has retry-attempts); then
      # add `&retry-attempts=1` back to both durin URLs.
      #
      # Preserve this cache server's upstreams rather than substituting from itself.
      substituters = lib.mkForce [ "https://cache.nixos.org/" "http://durin:5000?priority=50" ];
      trusted-substituters = lib.mkForce [ "http://durin:5000?priority=50" ];
      trusted-public-keys = lib.mkForce [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        "am:Z8PSUn37U1JU2UXWxnfHPpMQDrCcXa3oLMvNCVPUz5s="
      ];
    };
  };

  system.stateVersion = "26.05";
}

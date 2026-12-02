{ config, lib, pkgs, ... }:
# Subtitle finder: search US Prime Video and Apple TV subscription titles by subtitle or
# audio language at http://<host>/subs/. A nightly crawl writes titles.json; nginx serves
# it only to the tailnet and the LAN (the TV has no Tailscale).
#
# "On TV" buttons open a title on an LG webOS TV. The TV's address, MAC and pairing key are
# the sops secret subtitle-finder-tv: JSON {"host": ..., "key": ..., "mac": ...}.
let
  user = "subtitle-finder";
  stateDir = "/var/lib/subtitle-finder";
  host = config.networking.hostName;
  tvPort = 8417;
  tvPython = pkgs.python3.withPackages (p: [ p.aiowebostv ]);
  hardening = {
    User = user;
    Group = user;
    StateDirectory = "subtitle-finder";
    StateDirectoryMode = "0755";
    NoNewPrivileges = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
  };
in
{
  users.users.${user} = {
    isSystemUser = true;
    group = user;
  };
  users.groups.${user} = { };

  sops.secrets.subtitle-finder-tv = {
    owner = user;
    restartUnits = [ "subtitle-finder-tv.service" ];
  };

  systemd.services.subtitle-finder = {
    description = "Crawl Prime Video and Apple TV subtitle languages";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    startAt = "*-*-* 05:00:00";
    environment.SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
    serviceConfig = hardening // {
      Type = "oneshot";
      ExecStart = "${pkgs.python3.interpreter} -I ${./build.py} ${stateDir}";
    };
  };
  systemd.timers.subtitle-finder.timerConfig.RandomizedDelaySec = "1h";

  systemd.services.subtitle-finder-tv = {
    description = "Open subtitle finder titles on the TV";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    serviceConfig = hardening // {
      ExecStart = "${tvPython.interpreter} -I ${./tv.py} ${config.sops.secrets.subtitle-finder-tv.path} ${toString tvPort}";
      Restart = "on-failure";
      # asyncio's event loop wakes itself through a Unix socketpair.
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
    };
  };

  # The TV app is installed through webOS Developer Mode, whose session must be reset
  # before it runs out or the TV uninstalls the app.
  systemd.services.subtitle-finder-devmode = {
    description = "Reset the TV's webOS Developer Mode session";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    startAt = "*-*-* 06:00:00";
    environment.SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
    serviceConfig = hardening // {
      Type = "oneshot";
      ExecStart = "${pkgs.python3.interpreter} -I ${./devmode.py} ${config.sops.secrets.subtitle-finder-tv.path}";
    };
  };
  systemd.timers.subtitle-finder-devmode.timerConfig.RandomizedDelaySec = "1h";

  # The TV app: a launcher for tv.html, installed through Developer Mode. Run from a
  # workstation, not installed here; see tvapp/subtitle-finder-tvapp.sh.
  scripts.subtitle-finder-tvapp = {
    directory = ./tvapp;
    enable = false;
    extras = with pkgs; [ ares-cli imagemagick ];
    runtimeEnv = {
      TVAPP_SRC = "${./tvapp}";
      ICON_FONT = "${pkgs.noto-fonts-cjk-sans-static}/share/fonts/opentype/noto-cjk/NotoSansCJK-Bold.ttc";
    };
  };

  services.nginx.virtualHosts.subtitle-finder = {
    # By name over the tailnet (narvi, narvi.<tailnet>.ts.net), or by bare IP from the LAN.
    serverName = host;
    serverAliases = [ "${host}.*" "~^[0-9.]+$" ];
    extraConfig = ''
      allow 127.0.0.0/8;
      allow ::1;
      allow 100.64.0.0/10;
      allow fd7a:115c:a1e0::/48;
      allow 10.0.0.0/8;
      allow 172.16.0.0/12;
      allow 192.168.0.0/16;
      deny all;
    '';
    locations."= /subs".return = "301 /subs/";
    locations."/subs/".alias = "${./www}/";
    locations."= /subs/titles.json" = {
      alias = "${stateDir}/titles.json";
      extraConfig = ''
        gzip_static on;
        add_header Cache-Control "no-cache";
      '';
    };
    locations."/subs/api/" = {
      proxyPass = "http://127.0.0.1:${toString tvPort}";
      extraConfig = "proxy_read_timeout 60s;";
    };
  };

  # The crawl takes minutes and hits two unofficial APIs; keep the last good result across reboots.
  environment.persistence."/persist/system" = lib.mkIf (config ? environment.persistence) {
    directories = [
      { directory = stateDir; inherit user; group = user; mode = "0755"; }
    ];
  };
}

{ config, lib, pkgs, ... }:
let
  cliphist = config.scripts.cliphist.packages.cliphist;
in
{
  scripts.cliphist = {
    directory = ./.;
    extras = with pkgs; [ pkgs.cliphist config.programs.rofi.package wl-clipboard wtype python3 ];
    # The picker must use our runtime-only database wrapper before upstream cliphist.
    overrides.clipboard-history.extras = [ cliphist ];
  };

  services.cliphist = {
    enable = true;
    package = cliphist;
    allowImages = true;
    systemdTargets = [ "hyprland-session.target" ];
    extraOptions = [ ];
  };

  # HACK: home-manager's cliphist service watches every clipboard type even with
  # allowImages, so it overlaps the cliphist-images watcher; restrict it to text.
  # Upstream: nix-community/home-manager#7898 (closed in 2025 with the module
  # unchanged as of release-26.11)
  # Remove when: home-manager's modules/services/cliphist.nix passes --type text
  # to the main watcher when allowImages is set.
  systemd.user.services.cliphist.Service.ExecStart = lib.mkForce
    "${lib.getExe' pkgs.wl-clipboard "wl-paste"} --type text --watch ${lib.getExe cliphist} store";

  xdg.configFile."cliphist/config".text = ''
    max-items 500
    max-dedupe-search 100
    preview-width 1000
  '';
}

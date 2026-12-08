{ config, lib, ... }:
{
  programs.hyprlock = {
    enable = true;
    settings.general.ignore_empty_input = true;
  };

  # Start only on a lock request, in a cgroup independent of hypridle.
  systemd.user.services.hyprlock = {
    Unit = {
      Description = "Hyprland session lock";
      ConditionEnvironment = "WAYLAND_DISPLAY";
      After = [ config.wayland.systemd.target ];
      PartOf = [ config.wayland.systemd.target ];
      # An active locker must survive package/config changes until unlock.
      X-SwitchMethod = "keep-old";
    };
    Service = {
      Type = "exec";
      ExecStart = lib.getExe config.programs.hyprlock.package;
      # HACK: hyprlock aborts on wl_display "invalid object" when outputs are
      # recreated on resume; relaunch to restore the lock (with
      # misc.allow_session_lock_restore in hyprland.nix).
      # Upstream: hyprwm/hyprlock#1064
      # Remove when: hyprwm/hyprlock#1064 is fixed in nixpkgs' hyprlock (0.9.7 now).
      Restart = "on-failure";
      RestartSec = 1;
    };
  };
}

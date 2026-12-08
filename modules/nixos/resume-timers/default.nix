{ config, lib, ... }:
let
  sleepTargets = [
    "suspend.target"
    "hibernate.target"
    "hybrid-sleep.target"
    "suspend-then-hibernate.target"
  ];
in
{
  scripts.resume-timers = {
    directory = ./.;
    enable = false;
  };

  # HACK: timers that elapse during sleep fire on resume while the sleep job is still
  # queued; a triggered unit that conflicts with sleep.target is rejected and the timer
  # stays dead with Result=resources (restart-failed-timers.sh restarts those).
  # Remove when: after a suspend across a timer's elapse (btrfs scrub, fwupd-refresh),
  # `systemctl list-units --type=timer --state=failed` stays empty on resume without this.
  #
  # Sleep targets are reached only after resume, once their start jobs no longer
  # conflict with units started by Persistent timer catch-up.
  systemd.services.restart-failed-timers = {
    description = "Restart timers that failed to fire on resume";
    wantedBy = sleepTargets;
    after = sleepTargets;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe config.scripts.resume-timers.packages.restart-failed-timers;
    };
  };
}

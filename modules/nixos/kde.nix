{ lib, ... }:
{
  services.desktopManager.plasma6.enable = true;
  # DrKonqi's launcher socket only exists inside a Plasma session; under Hyprland every
  # processor run is a no-op, and one whose journal entry lacks _SYSTEMD_UNIT times out.
  systemd.services."drkonqi-coredump-processor@".wantedBy = lib.mkForce [ ];
}

# System session, greeter, and portal configuration.
{ config, lib, pkgs, ... }:
let
  hyprlandSession = pkgs.writeShellScript "greetd-hyprland" ''
    log_dir="$HOME/.local/state/greetd"
    ${pkgs.coreutils}/bin/mkdir -p "$log_dir"
    log="$log_dir/hyprland.log"
    exec >>"$log" 2>&1

    echo "== $(${pkgs.coreutils}/bin/date --iso-8601=seconds) greetd-hyprland $$ =="
    echo "USER=$USER HOME=$HOME XDG_RUNTIME_DIR=''${XDG_RUNTIME_DIR:-} DBUS_SESSION_BUS_ADDRESS=''${DBUS_SESSION_BUS_ADDRESS:-} XDG_SESSION_TYPE=''${XDG_SESSION_TYPE:-} XDG_CURRENT_DESKTOP=''${XDG_CURRENT_DESKTOP:-}"

    export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(${pkgs.coreutils}/bin/id -u)}"
    export DBUS_SESSION_BUS_ADDRESS="''${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"

    for _ in 1 2 3 4 5; do
      if ${pkgs.systemd}/bin/systemctl --user is-system-running --quiet 2>/dev/null; then
        break
      fi
      ${pkgs.coreutils}/bin/sleep 0.2
    done

    echo "systemd-user-state=$(${pkgs.systemd}/bin/systemctl --user is-system-running 2>&1 || true)"

    # HACK: failed or exited Hyprland attempts leave the Home Manager session targets
    # and services active, which makes the next start-hyprland attempt refuse or race
    # user shutdown.
    # Remove when: after Hyprland exits or crashes, `systemctl --user is-active
    # hyprland-session.target` is inactive and a new greetd login starts Hyprland without this stop.
    ${pkgs.systemd}/bin/systemctl --user stop \
      hyprland-session.target \
      graphical-session.target \
      graphical-session-pre.target \
      hyprpaper.service \
      hypridle.service \
      waybar.service \
      2>/dev/null || true
    ${pkgs.systemd}/bin/systemctl --user reset-failed 2>/dev/null || true

    echo "starting ${pkgs.hyprland}/bin/start-hyprland"
    exec ${pkgs.hyprland}/bin/start-hyprland
  '';
  userSession = pkgs.writeShellScript "greetd-user-session" ''
    case "$(${pkgs.coreutils}/bin/id -un)" in
      ${lib.escapeShellArg config.mainUser})
        exec ${hyprlandSession}
        ;;
      yixin)
        exec ${pkgs.kdePackages.plasma-workspace}/libexec/plasma-dbus-run-session-if-needed \
          ${pkgs.kdePackages.plasma-workspace}/bin/startplasma-wayland
        ;;
      *)
        echo "No graphical session configured for $(${pkgs.coreutils}/bin/id -un)" >&2
        exit 1
        ;;
    esac
  '';
in
{
  # Enable Hyprland
  programs.hyprland = {
    enable = true;
    xwayland.enable = true;
  };

  # The Home Manager locker needs a system PAM service to authenticate unlocks.
  security.pam.services.hyprlock = { };

  # XDG portal for Hyprland
  xdg.portal = {
    enable = true;
    # HACK: mkForce drops xdg-desktop-portal-gtk, which nixpkgs' wayland-session.nix adds
    # for every Hyprland (programs.hyprland can't pass enableGtkPortal = false) and which
    # pulls in all of GNOME (gnome-health checks for it).
    # Remove when: nixpkgs' programs.hyprland has an option to leave out the GTK portal, or
    # stops importing wayland-session.nix with enableGtkPortal = true.
    extraPortals = lib.mkForce [
      pkgs.xdg-desktop-portal-hyprland
      pkgs.kdePackages.xdg-desktop-portal-kde
      pkgs.xdg-desktop-portal-termfilechooser
    ];
    # Scoped to Hyprland so Plasma sessions keep Plasma's own kde-portals.conf.
    config.hyprland = {
      default = [ "hyprland" "kde" ];
      # Pick files with ranger in a terminal instead of the KDE dialog.
      "org.freedesktop.impl.portal.FileChooser" = [ "termfilechooser" ];
    };
  };

  services = {
    # Register Hyprland for greeters/session menus.
    displayManager = {
      defaultSession = "hyprland";
      sessionPackages = [ pkgs.hyprland ];
    };

    greetd = {
      enable = true;
      settings = {
        initial_session = {
          command = hyprlandSession;
          user = config.mainUser;
        };
        default_session.command = lib.concatStringsSep " " [
          "${pkgs.tuigreet}/bin/tuigreet"
          "--time"
          "--asterisks"
          "--user-menu"
          "--cmd ${lib.escapeShellArg userSession}"
        ];
      };
    };

    xserver = {
      enable = true;

      # Keep your keyboard configuration
      xkb.options = "caps:swapescape";
      xkb.layout = "us";
    };
  };

  console.useXkbConfig = true;

  # Environment variables for Hyprland
  environment.sessionVariables = {
    # HACK: wlroots' software-cursor switch, for a cursor that becomes invisible.
    # Remove when: Hyprland no longer reads wlroots variables; it has used aquamarine and
    # cursor:no_hardware_cursors instead since 0.42, so this is likely dead already.
    WLR_NO_HARDWARE_CURSORS = "1";
    # Hint electron apps to use wayland
    NIXOS_OZONE_WL = "1";
    # HACK: the KDE settings portal provides no org.gnome.desktop.interface, so GTK 4
    # falls back to light Adwaita instead of reading the stylix settings.ini.
    # Remove when: with this unset, GTK 4 apps under the KDE portal follow the stylix
    # theme (xdg-desktop-portal-kde serves org.gnome.desktop.interface).
    GDK_DEBUG = "no-portals";
  };
}

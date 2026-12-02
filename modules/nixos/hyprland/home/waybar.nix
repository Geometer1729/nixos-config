{ pkgs, lib, config, osConfig, ... }:
let
  cfg = config.programs.hyprland-custom;

  # Extract monitor name from monitor configuration string (format: "MONITOR-NAME,resolution@refresh,position,scale")
  extractMonitorName = monitorConfig: builtins.head (lib.splitString "," monitorConfig);
  primaryMonitorName = extractMonitorName cfg.primaryMonitor;
  secondaryMonitorName =
    if cfg.dualMonitor
    then extractMonitorName cfg.secondaryMonitor
    else primaryMonitorName;

  settings =
    {
      layer = "top";
      position = "top";
      height = 24;
      output = [ primaryMonitorName ];

      modules-left = [ "hyprland/workspaces" "hyprland/window" ];
      modules-center = [ "clock" ];
      modules-right = [
        "custom/ai-usage"
        "custom/inbox"
        "custom/keep-awake"
        "custom/notifications"
        "pulseaudio#source"
        "pulseaudio"
      ] ++ lib.optionals (osConfig.wifi.enable or false) [ "network" ]
      ++ lib.optionals cfg.battery [ "battery" ]
      ++ [
        "temperature"
        "cpu"
        "memory"
      ];

      # Workspaces module - similar to your XMonad workspace display
      "hyprland/workspaces" = {
        disable-scroll = true;
        all-outputs = false;
        format = "{name}";
        format-icons = {
          urgent = "";
          active = "";
          default = "";
        };
        on-click = "activate";
      };

      # Window title - similar to your XMobar title display
      "hyprland/window" = {
        format = "{title}";
        max-length = 40;
        separate-outputs = true;
      };

      # Audio
      "pulseaudio#source" = {
        format = "{format_source}";
        format-source = "{volume}%";
        format-source-muted = "🔇{volume}%";
        format-icons = {
          headphone = "";
          hands-free = "";
          headset = "";
          phone = "";
          portable = "";
          car = "";
          default = [ "" "" ];
        };
        on-click = "pactl set-source-mute @DEFAULT_SOURCE@ toggle";
        on-click-right = "pavucontrol -t 4";
        on-scroll-up = "pactl set-source-volume @DEFAULT_SOURCE@ +5%";
        on-scroll-down = "pactl set-source-volume @DEFAULT_SOURCE@ -5%";
        tooltip = false;
      };
      pulseaudio = {
        format = "{volume}%";
        format-bluetooth = "{volume}%";
        format-muted = "🔇{volume}%";
        format-source = "source?";
        format-icons = {
          headphone = "";
          hands-free = "";
          headset = "";
          phone = "";
          portable = "";
          car = "";
          default = [ "" "" ];
        };
        on-click = "pulsemixer --toggle-mute";
        on-click-right = "pavucontrol -t 3";
        on-scroll-up = "pulsemixer --change-volume +1";
        on-scroll-down = "pulsemixer --change-volume -1";
      };

      # Network
      network = {
        format-wifi = "{essid} ({signalStrength}%) ";
        format-ethernet = "{ifname} ";
        format-disconnected = "Disconnected ";
        max-length = 50;
        on-click = "ghostty --title='Wi-Fi picker' -e wifi-picker";
        on-click-right = "captive-browser";
        tooltip-format = "{ifname}: {essid}\nLeft: select Wi-Fi\nRight: captive portal";
      };

      # Battery
      battery = {
        format = "{capacity}% {icon} {time}";
        format-time = "{H}:{m}";
        format-icons = [ "" "" "" "" "" ];
        states = {
          warning = 30;
          critical = 15;
        };
        events = {
          on-discharging-warning = "notify-send -u normal 'Low Battery'";
          on-discharging-critical = "notify-send -u normal 'Very Low Battery'";
        };
      };

      temperature = {
        hwmon-path = "/sys/class/hwmon/hwmon1/temp1_input"; # k10temp CPU sensor
        format = "🌡️ {temperatureC}°C ";
        tooltip-format = "CPU temperature: {temperatureC}°C\nClick: open btop";
        critical-threshold = 85;
        on-click = "hyprctl dispatch 'hl.dsp.exec_cmd(\"ghostty -e btop\")'";
      };

      # CPU usage
      cpu = {
        format = "🤖 {usage}% ";
        tooltip = true;
        on-click = "hyprctl dispatch 'hl.dsp.exec_cmd(\"ghostty -e btop\")'";
      };

      # Memory usage
      memory = {
        format = "🐏 {}% ";
        tooltip-format = "Memory usage: {percentage}%\nClick: open btop";
        on-click = "hyprctl dispatch 'hl.dsp.exec_cmd(\"ghostty -e btop\")'";
      };

      # Clock
      clock = {
        timezone = "America/New_York";
        tooltip-format = "{:%a %d}\n<tt><small>{calendar}</small></tt>";
        calendar.format.today = "<b>{}</b>";
        on-click = "scratchPad calcurse";
        format = "{:%m-%d-%Y : %a : %H:%M:%S}";
        interval = 1;
      };

      "custom/ai-usage" = {
        exec = lib.getExe config.scripts.hyprland.packages.ai-usage;
        return-type = "json";
        interval = 30;
        signal = 9; # Sent by ai-usage-renew once the plugin has polled.
        on-click = lib.getExe config.scripts.hyprland.packages.ai-usage-renew;
        format = " {} ";
        tooltip = true;
      };

      "custom/keep-awake" = {
        exec = "${lib.getExe osConfig.scripts.keep-awake.packages.keep-awake} waybar";
        return-type = "json";
        interval = 2;
        signal = 10; # Sent by keep-awake toggle for an immediate refresh.
        format = " {} ";
        on-click = "${lib.getExe osConfig.scripts.keep-awake.packages.keep-awake} toggle";
        tooltip = true;
      };

      "custom/notifications" = {
        exec = "${lib.getExe config.scripts.hyprland.packages.notification-center} waybar";
        return-type = "json";
        interval = 5;
        signal = 8; # Sent by notification-center dnd for an immediate refresh.
        format = " {} ";
        on-click = "${lib.getExe config.scripts.hyprland.packages.notification-center} dnd";
        on-click-middle = "${lib.getExe config.scripts.hyprland.packages.notification-center} work";
        on-click-right = "${lib.getExe config.scripts.hyprland.packages.notification-center} history";
        tooltip = true;
      };

      # Custom inbox counter
      "custom/inbox" =
        let
          inboxCounter = pkgs.writeShellScript "inbox-counter" ''
            COUNT=$(${pkgs.taskwarrior3}/bin/task rc.gc=0 status:pending -next -waiting -someday count 2>/dev/null || echo "0")

            if [ "$COUNT" -eq 0 ]; then
              CLASS="empty"
            elif [ "$COUNT" -gt 5 ]; then
              CLASS="urgent"
            else
              CLASS="normal"
            fi

            echo "{\"text\":\"$COUNT\",\"class\":\"$CLASS\",\"tooltip\":\"$COUNT tasks in inbox\"}"
          '';
        in
        {
          exec = "${inboxCounter}";
          return-type = "json";
          interval = 30;
          format = " 📥 {} ";
          on-click = "hyprctl dispatch 'hl.dsp.exec_cmd(\"onScratchPad vit process process\")'";
        };
    };

  # Click actions of the enabled modules, listed alongside keybinds in rofi.
  clickButtons = {
    on-click = "Left";
    on-click-middle = "Middle";
    on-click-right = "Right";
  };
  enabledModules = settings.modules-left ++ settings.modules-center ++ settings.modules-right;
  clickActions = lib.concatMap
    (module:
      let moduleSettings = settings.${module} or { };
      in lib.concatLists (lib.mapAttrsToList
        (key: button: lib.optional (moduleSettings ? ${key}) {
          inherit module button;
          command = moduleSettings.${key};
        })
        clickButtons))
    # Workspace clicks are a built-in waybar action, not a shell command.
    (lib.remove "hyprland/workspaces" enabledModules);
in
{
  options.programs.waybar.clickActions = lib.mkOption {
    type = lib.types.package;
    readOnly = true;
    internal = true;
    description = "JSON file listing waybar click actions, read by rofi-keybinds.";
  };

  config.programs.waybar.clickActions = pkgs.writeText "waybar-click-actions.json" (builtins.toJSON clickActions);

  config.home.packages = with pkgs; [
    pulseaudioFull
    pavucontrol
  ];
  config.stylix.targets.waybar = {
    enable = true;
    addCss = true;
    enableLeftBackColors = true;
    enableCenterBackColors = false;
    enableRightBackColors = true;
  };

  config.programs.waybar = {
    enable = true;
    systemd = {
      enable = true;
      targets = [ "hyprland-session.target" ];
    };
    settings =
      if cfg.dualMonitor then {
        mainBar = settings;
        secondaryBar = settings // { output = [ secondaryMonitorName ]; };
      } else {
        mainBar = settings;
      };
    # Override workspace colors to match hyprland window borders
    # I don't like the stylix defaults here
    style = ''
      window#waybar #workspaces button {
        background-color: @base07;
        color: @base00;
      }

      window#waybar #workspaces button.active {
        background-color: @base0D;
        color: @base00;
      }

      #custom-ai-usage.warning {
        background-color: @base0A;
        color: @base00;
      }

      #custom-ai-usage.critical {
        background-color: @base08;
        color: @base00;
        font-weight: bold;
      }

      #custom-ai-usage.incomplete {
        font-style: italic;
      }

      #custom-keep-awake.automatic,
      #custom-keep-awake.other {
        background-color: @base0D;
        color: @base00;
      }

      #custom-keep-awake.manual,
      #custom-keep-awake.both {
        background-color: @base0A;
        color: @base00;
      }

      #custom-keep-awake.error {
        background-color: @base08;
        color: @base00;
      }

      #custom-notifications.pending {
        background-color: @base0D;
        color: @base00;
      }

      #custom-notifications.dnd {
        background-color: @base0A;
        color: @base00;
      }

      #custom-notifications.error {
        background-color: @base08;
        color: @base00;
      }

      /* inbox theme */
      #custom-inbox.empty {
        background-color: @base0B;
        color: @base00;
        font-weight: bold;
      }

      #custom-inbox.normal {
        background-color: @base0D;
        color: @base00;
      }

      #custom-inbox.urgent {
        background-color: @base08;
        color: @base00;
        font-weight: bold;
      }
    '';
  };


}

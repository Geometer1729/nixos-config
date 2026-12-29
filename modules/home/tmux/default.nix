{ config, machine, lib, pkgs, ... }:
let
  tmuxExe = lib.getExe config.programs.tmux.package;
  tmuxSessions = lib.getExe config.scripts.tmux.packages.tmux-sessions;
  tmuxKeys = config.scripts.tmux.packages.tmux-keys;
  tmuxSessionName = config.scripts.tmux.packages.tmux-session-name;
  # The focused tab's directory of an OpenCode TUI in the current window, which
  # its tmux-dir plugin keeps in its pane's @opencode_dir: the active pane's own,
  # else any pane's.
  tabDir = "#{?@opencode_dir,#{@opencode_dir},#{P:#{@opencode_dir}}}";
in
{
  scripts.tmux = {
    directory = ./.;
    enable = machine.hasGui;
    extras = with pkgs; [ tmux ]
      ++ lib.optionals machine.hasGui [ ghostty hyprland socat ];
    overrides.tmux-keys.extras = [ pkgs.fzf ];
  };

  keyHelp.tmux = {
    order = 10;
    match.process = "";
    binds = [{
      key = "C-b ?";
      description = "Search tmux binds";
      command = ''${lib.getExe tmuxKeys} "$KEY_HELP_CLIENT"'';
    }];
  };

  programs.tmux = {
    enable = true;
    secureSocket = false;
    plugins = with pkgs.tmuxPlugins;
      [
        vim-tmux-navigator
        yank
        plumb
      ];
    mouse = true;
    keyMode = "vi";
    extraConfig =
      ''
        bind -N "Search key bindings" ? run-shell -b "${lib.getExe tmuxKeys} '#{client_name}'"

        bind -N "Send prefix to nested tmux" C-b send-prefix

        bind -N "Save tmux sessions and their workspaces" C-s run-shell '${tmuxSessions} save'

        # Kill detached, numbered sessions that are a single idle shell pane in $HOME.
        bind -N "Kill idle orphan sessions" X run-shell '${config.scripts.tmux.packages.prune-orphans}/bin/prune-orphans'

        # In a window showing an OpenCode TUI, new panes, windows and popups open
        # in the directory of its focused tab. Elsewhere they behave as tmux's defaults.
        unbind %
        bind -N "Split pane below" h if -F "${tabDir}" "split-window -v -c '${tabDir}'" "split-window -v"
        unbind '"'
        bind -N "Split pane right" v if -F "${tabDir}" "split-window -h -c '${tabDir}'" "split-window -h"
        bind -N "Create a new window" c if -F "${tabDir}" "new-window -c '${tabDir}'" "new-window"

        bind -N "Open lazygit" g if -F "${tabDir}" "popup -h 90% -w 90% -d '${tabDir}' 'EDITOR=nvim lazygit'" "popup -h 90% -w 90% 'EDITOR=nvim lazygit'"
        # Worktrees share their repository's session (see tmux-session-name).
        bind -N "Name session after current repository" a run-shell '${tmuxExe} rename-session -- "$(${lib.getExe tmuxSessionName} "#{pane_current_path}")"'
        # Only with a client on the renamed session: attach-session acts on the
        # current client, which for a detached session (one direnv renames
        # straight after tmux-sessions restores it) is whatever terminal was
        # used last, and it would be switched into that session.
        set-hook -g session-renamed 'if -F "#{session_attached}" { attach-session -c "#{pane_current_path}" }'

        set-option -g @tmux-autoreload-configs '${config.home.homeDirectory}/.config/tmux/tmux.conf'

        # Only enable status when there is more than one window
        # from https://schauderbasis.de/posts/hide_tmux_status_bar_if_its_not_needed/
        set -g status off
        set-hook -g after-new-window      'if "[ #{session_windows} -gt 1 ]" "set status on"'
        set-hook -g after-kill-pane       'if "[ #{session_windows} -lt 2 ]" "set status off"'
        set-hook -g pane-exited           'if "[ #{session_windows} -lt 2 ]" "set status off"'
        set-hook -g window-layout-changed 'if "[ #{session_windows} -lt 2 ]" "set status off"'

        # Popups (lazygit) show the terminal background, transparency included,
        # like panes; tmux 3.8 defaults them to its theme's dark grey.
        set -g popup-style 'bg=default,fg=default'
        set -g popup-border-style 'bg=default,fg=themelightgrey'

        set -g default-terminal tmux-256color
        # Forward OSC 8 hyperlinks so wrapped links stay clickable as one URL.
        set -as terminal-features 'xterm-ghostty:hyperlinks'

        # Title each terminal window after its current session; dictation, focus,
        # and workspace restore find sessions by it. Don't launch these windows
        # with Ghostty's --title: it pins the title, which goes stale on a session switch.
        set -g set-titles on
        set -g set-titles-string 'tmux:#{session_name}'

        # Allow passthrough of escape sequences (needed for kitty image protocol in ranger)
        set -g allow-passthrough on

        # Pass focus events through to applications (e.g. neovim autoread)
        set -g focus-events on

        # Fixes escape being slow in vim (when in tmux)
        set -sg escape-time 0

        bind -N "Clear screen and scrollback" u send-keys C-l \; run-shell "sleep .5s" \; clear-history
      '';
  };

  # Load the generated config into a throwaway server; `source-file` fails on
  # unknown options/commands (including inside bindings) and failing plugins.
  home.checks = [
    (pkgs.runCommand "tmux-config-check" { nativeBuildInputs = [ config.programs.tmux.package ]; } ''
      export HOME=$TMPDIR TMUX_TMPDIR=$TMPDIR XDG_RUNTIME_DIR=$TMPDIR
      # Plugin scripts use `#!/usr/bin/env bash`, which the sandbox lacks.
      sed -E 's|^run-shell (/nix/store/[^ ]+\.tmux)$|run-shell "bash \1"|' \
        ${config.xdg.configFile."tmux/tmux.conf".source} > tmux.conf
      tmux -f /dev/null new-session -d
      trap 'tmux kill-server' EXIT
      tmux source-file tmux.conf
      touch $out
    '')
  ];

  # The server is a service, so its lifetime doesn't depend on whichever
  # terminal or script happened to start it first. It starts with the
  # graphical session, so panes inherit WAYLAND_DISPLAY and Hyprland's
  # instance, and is left running when the session ends: Hyprland can restart
  # under it. If a server is already running (an SSH login started one), skip.
  systemd.user.services.tmux = lib.mkIf machine.hasGui {
    Unit = {
      Description = "tmux server";
      After = [ "graphical-session.target" ];
      # Restarting it would kill every session.
      X-RestartIfChanged = false;
    };
    Service = {
      ExecCondition = "${pkgs.runtimeShell} -c '! ${tmuxExe} has-session 2>/dev/null'";
      ExecStart = "${tmuxExe} -D";
      ExecStartPost = "${tmuxSessions} restore";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  systemd.user.services.tmux-terminals = lib.mkIf machine.hasGui {
    Unit = {
      Description = "Open restored tmux sessions and track their workspaces";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" "tmux.service" ];
      Wants = [ "tmux.service" ];
    };
    Service = {
      ExecStart = "${tmuxSessions} track";
      Restart = "on-failure";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Picks up directory changes, which raise no window event.
  systemd.user.services.save-tmux = lib.mkIf machine.hasGui {
    Unit.Description = "Save tmux sessions and their workspaces";
    Service = {
      Type = "oneshot";
      ExecStart = "${tmuxSessions} save";
    };
  };

  systemd.user.timers.save-tmux = lib.mkIf machine.hasGui {
    Unit.Description = "Save tmux sessions every 5 minutes";
    Timer = {
      OnStartupSec = "5min";
      OnUnitActiveSec = "5min";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}

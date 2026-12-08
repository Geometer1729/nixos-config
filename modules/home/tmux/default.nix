{ config, machine, lib, pkgs, ... }:
let
  resurrect = pkgs.tmuxPlugins.resurrect;
  appScratchpadPattern = lib.concatMapStringsSep "|" (scratchpad: scratchpad.name)
    (lib.filter (scratchpad: scratchpad.name != "sp") (import ../../nixos/hyprland/home/scratchpads.nix));
  # HACK: tmux-resurrect restores direct-exec app scratchpads (panes whose
  # process is the app, not a shell) as empty shells. Exclude them so
  # scratchPad launches their apps fresh after reboot.
  # Remove when: tmux-resurrect restores a pane started with a command by
  # running that command (nixpkgs tmuxPlugins.resurrect newer than
  # 4.0.0-unstable-2022-05-01 with that change).
  filterScratchpads = pkgs.writeShellScript "tmux-filter-scratchpads" ''
    ${pkgs.gnused}/bin/sed -i -E \
      -e '/^(pane|window)\t(${appScratchpadPattern})\t/d' \
      -e '/^(state|grouped_session)\t/ { /\t(${appScratchpadPattern})(\t|$)/d; }' \
      "$1"
  '';
  restoreTerminals = config.scripts.tmux.packages.restore-terminals;
  restoreCommands = config.scripts.tmux.packages.restore-commands;
  tmuxKeys = config.scripts.tmux.packages.tmux-keys;
  tmuxSessionName = config.scripts.tmux.packages.tmux-session-name;
  # The focused tab's directory of an OpenCode TUI in the current window, which
  # its tmux-dir plugin keeps in its pane's @opencode_dir: the active pane's own,
  # else any pane's.
  tabDir = "#{?@opencode_dir,#{@opencode_dir},#{P:#{@opencode_dir}}}";
  saveTmux = pkgs.writeShellApplication {
    name = "save-tmux";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gawk
      gnugrep
      gnused
      config.programs.nixvim.build.package
      procps
      tmux
    ];
    text = ''
      ${lib.optionalString machine.hasGui "${restoreTerminals}/bin/restore-terminals save"}

      shopt -s nullglob
      for socket in "''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"/nvim-session-*.sock; do
        timeout 5s nvim --server "$socket" --remote-expr \
          'execute("lua require(\"auto-session\").save_session(nil, { show_message = false, is_autosave = true })")' \
          >/dev/null 2>&1 || true
      done

      if tmux has-session 2>/dev/null; then
        ${resurrect}/share/tmux-plugins/resurrect/scripts/save.sh quiet
      fi
    '';
  };
in
{
  scripts.tmux = {
    directory = ./.;
    enable = machine.hasGui;
    extras = with pkgs; [ tmux ]
      ++ lib.optionals machine.hasGui [ ghostty hyprland ];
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
        {
          plugin = resurrect;
          extraConfig = ''
            # Set before continuum starts its background restore.
            # restore-commands replaces resurrect's typed-ahead process restore;
            # same list syntax, plus resurrect's default programs.
            set -g @resurrect-processes 'false'
            set -g @restore-processes '\
              "~(^|/)opencode-remote " \
              "~(^|/)opencode( |$)->opencode --continue" \
              "~lazygit->lazygit" \
              "~nvim->env NVIM_AUTO_RESTORE=1 nvim" \
              "~ghc.*--interactive->ghci" \
              "~calcurse->calcurse" \
              "~vit->vit" \
              vi vim view emacs man less more tail top htop irssi weechat mutt'
            set -g @resurrect-hook-post-save-layout '${filterScratchpads}'
            set -g @resurrect-hook-pre-restore-all '${restoreCommands}/bin/restore-commands pre'
            set -g @resurrect-hook-post-restore-all '${restoreCommands}/bin/restore-commands post'
          '';
        }
        {
          plugin = continuum;
          extraConfig = ''
            # HACK: continuum saves from a status-right hook, so it stops saving
            # when the status line below is hidden for one-window sessions;
            # autosave uses the save-tmux systemd timer instead.
            # Upstream: tmux-plugins/tmux-continuum#99
            # Remove when: tmux-plugins/tmux-continuum#99 is fixed in nixpkgs' tmuxPlugins.continuum.
            set -g @continuum-save-interval '0'
            set -g @continuum-restore 'on'
          '';
        }
      ];
    mouse = true;
    keyMode = "vi";
    extraConfig =
      ''
        bind -N "Search key bindings" ? run-shell -b "${lib.getExe tmuxKeys} '#{client_name}'"

        bind -N "Send prefix to nested tmux" C-b send-prefix

        bind -N "Save terminals, Neovim, and tmux" C-s run-shell '${saveTmux}/bin/save-tmux'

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
        bind -N "Name session after current repository" a run-shell '${lib.getExe config.programs.tmux.package} rename-session -- "$(${lib.getExe tmuxSessionName} "#{pane_current_path}")"'
        set-hook -g session-renamed 'attach-session -c "#{pane_current_path}"'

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

  systemd.user.services.restore-terminals = lib.mkIf machine.hasGui {
    Unit = {
      Description = "Restore terminal windows and tmux attachments";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
      Before = [ "save-tmux-on-exit.service" ];
      # Restoring belongs to login; re-running it on activation reopens windows.
      X-RestartIfChanged = false;
    };
    Service = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${restoreTerminals}/bin/restore-terminals";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  systemd.user.services.save-tmux = {
    Unit.Description = "Save tmux sessions";
    Service = {
      Type = "oneshot";
      ExecStart = "${saveTmux}/bin/save-tmux";
    };
  };

  systemd.user.timers.save-tmux = {
    Unit.Description = "Save tmux sessions every 15 minutes";
    Timer = {
      OnStartupSec = "15min";
      OnUnitActiveSec = "15min";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  # tmux puts panes in transient scopes. The server can also live in a
  # Ghostty scope when a terminal starts it before restore-terminals does.
  # Stop ordering is the reverse of Before=: keep both alive until ExecStop
  # has finished saving. Prefix drop-ins cover existing and future scopes.
  xdg.configFile = lib.mkIf machine.hasGui (lib.genAttrs [
    "systemd/user/tmux-spawn-.scope.d/save-tmux.conf"
    "systemd/user/app-ghostty-.scope.d/save-tmux.conf"
  ]
    (_: {
      text = ''
        [Unit]
        Before=save-tmux-on-exit.service
      '';
    }));

  systemd.user.services.save-tmux-on-exit = lib.mkIf machine.hasGui {
    Unit = {
      Description = "Save Neovim and tmux sessions on logout";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
      Before = [ "shutdown.target" ];
    };
    Service = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.coreutils}/bin/true";
      ExecStop = "${saveTmux}/bin/save-tmux";
      # Each Neovim checkpoint can take up to 5s before the tmux save starts.
      TimeoutStopSec = "1min";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}

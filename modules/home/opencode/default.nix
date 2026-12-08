{ flake, pkgs, config, osConfig, machine, lib, ... }:
# OpenCode V2 gaps are worked around below, each with its own HACK comment.
let
  inherit (flake) inputs;
  pluginBuild = import ./plugins/package.nix {
    inherit lib pkgs;
    # The OpenCode iOS app's push notifications, sent through Anomaly's relay.
    # Alerts arrive generic ("New activity"): the app never calls the plugin's
    # pair RPC (anomalyco/opencode#61549). Exporting ./rpc so /api/plugin reports
    # features.rpc did not make it pair (tried 2026-11-19, OpenCode 2.3.0).
    npmPlugins.mobile-notifications = inputs.opencode-mobile-notifications-npm;
    npmPlugins.vim = inputs.opencode-vim-plugin-npm;
  };
  # npm flake inputs are unpacked package tarballs.
  npmVersion = package: (builtins.fromJSON (builtins.readFile "${package}/package.json")).version;
  plugins = pluginBuild.package;
  notify = pkgs.writeShellApplication {
    name = "opencode-notify";
    runtimeInputs = with pkgs; [ coreutils jq libnotify mako socat util-linux ];
    text = builtins.readFile ./notify.sh;
  };
  focus = pkgs.writeShellApplication {
    name = "opencode-focus";
    runtimeInputs = with pkgs; [ coreutils hyprland jq procps tmux ];
    text = builtins.readFile ./focus.sh;
  };
  # The markers below are outside installPhase: comments inside it are part of the
  # build, and changing them restarts the OpenCode server on switch.
  #
  # HACK: the Bun binary is loaded by nix-ld, with its libraries in
  # NIX_LD_LIBRARY_PATH (installPhase): Bun extracts native libraries at
  # runtime, where a build-time rpath can't reach them, and adding an rpath to
  # Bun's binary makes it segfault.
  # Remove when: this npm build is replaced by nixpkgs' opencode (built from
  # source), or Bun's compiled binaries run with an rpath added by patchelf.
  #
  # HACK: FORCE_HYPERLINK (installPhase's wrapper): OpenTUI disables OSC 8 links
  # under tmux, so wrapped URLs only open their clicked row; tmux forwards them
  # via the hyperlinks terminal feature (modules/home/tmux).
  # Remove when: OpenTUI emits OSC 8 links under tmux without FORCE_HYPERLINK.
  #
  # HACK: NPM_CONFIG_FORCE (installPhase's wrapper): opencode-vim's broad peer
  # ranges made OpenCode's npm install of it resolve a conflicting OpenTUI tree.
  # plugins/package.nix now builds it and every plugin is registered by file://
  # path, so OpenCode likely installs nothing from npm.
  # Remove when: no plugin entry in opencode.json or cli.json is an npm package
  # name (true now; drop it and check the vim plugin still loads).
  opencode = pkgs.stdenv.mkDerivation {
    pname = "opencode";
    version = npmVersion inputs.opencode-npm;
    src = inputs.opencode-npm;

    nativeBuildInputs = [ pkgs.makeWrapper ];
    dontBuild = true;
    dontStrip = true; # Stripping removes Bun's embedded application payload.
    installPhase = ''
      runHook preInstall

      install -Dm755 bin/opencode $out/bin/opencode
      # Bun extracts native libraries at runtime, where a build-time rpath can't
      # reach them: OpenTUI dlopens libwayland-client.so.0 for host clipboard reads,
      # and the @parcel/watcher addon needs libstdc++ (without it directory watches
      # fail as "watcher backend not supported" and a switch goes unnoticed).
      # Adding an rpath to Bun's binary makes it segfault. nix-ld as the loader
      # hands NIX_LD_LIBRARY_PATH to ld.so as LD_LIBRARY_PATH, then hides it again
      # before main, so children don't inherit it: an older libstdc++ there broke
      # hyprctl, which links a newer one.
      patchelf --set-interpreter ${pkgs.nix-ld}/libexec/nix-ld $out/bin/opencode
      # OpenTUI disables OSC 8 links under tmux, so wrapped URLs only open their
      # clicked row; tmux forwards them via the hyperlinks terminal feature.
      wrapProgram $out/bin/opencode \
        --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.ripgrep ]} \
        --set NIX_LD ${pkgs.stdenv.cc.bintools.dynamicLinker} \
        --prefix NIX_LD_LIBRARY_PATH : ${pkgs.lib.makeLibraryPath [ pkgs.wayland pkgs.stdenv.cc.cc.lib ]} \
        --set NPM_CONFIG_FORCE true \
        --set DIRENV_NO_TMUX_RENAME true \
        --set OPENCODE_DISABLE_AUTOUPDATE true \
        --set FORCE_HYPERLINK 1 \
        --set OPENCODE_CLAUDE_PATH ${lib.getExe config.scripts.claude.packages.claude-agent} \
        --set PINENTRY_USER_DATA ${if machine.hasGui then "gui" else "curses"}

      runHook postInstall
    '';

    meta = {
      description = "OpenCode";
      homepage = "https://github.com/anomalyco/opencode/tree/v2";
      license = pkgs.lib.licenses.mit;
      mainProgram = "opencode";
      platforms = [ "x86_64-linux" ];
    };
  };
  # browse lets agents drive Brave through its extension; the relay starts on demand.
  browse = pkgs.stdenv.mkDerivation {
    pname = "browse";
    version = npmVersion inputs.browse-npm;
    src = inputs.browse-npm;

    nativeBuildInputs = [ pkgs.autoPatchelfHook pkgs.makeWrapper ];
    dontBuild = true;
    dontStrip = true; # Upstream ships it stripped; keep it byte-identical.
    installPhase = ''
      runHook preInstall

      install -Dm755 bin/browse $out/bin/browse
      # The flake input updates browse; its own updater would reinstall into ~/.local/bin.
      # Recordings shell out to ffmpeg.
      wrapProgram $out/bin/browse \
        --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.ffmpeg ]} \
        --set OPENCODE_BROWSER_AUTO_UPDATE off

      runHook postInstall
    '';

    meta = {
      description = "Let AI agents use your real browser";
      homepage = "https://github.com/anomalyco/browse";
      license = pkgs.lib.licenses.mit;
      mainProgram = "browse";
      platforms = [ "x86_64-linux" ];
    };
  };
  serve = pkgs.writeShellApplication {
    name = "opencode-serve";
    runtimeInputs = [ opencode pkgs.coreutils pkgs.gnugrep pkgs.jq pkgs.systemd config.programs.zsh.package ];
    text = builtins.readFile ./serve.sh;
  };
  # Plugins call Hyprland, so wait for the session environment where there is one.
  serveTarget = if machine.hasGui then "graphical-session.target" else "default.target";
  lspServers = import ./lsp-servers.nix;
  permissionRules = import ./permissions.nix { inherit config; };
  # Every auto-mode decision, for opencode-auto-log.
  autoModeLog = "${config.xdg.stateHome}/opencode/auto-mode.jsonl";
  # opencode-remote's zsh completion: the machines other than this one, and
  # slopfactory where this host has its WireGuard tunnel (modules/nixos/slopfactory.nix).
  remoteCompletion = pkgs.writeTextDir "share/zsh/site-functions/_opencode-remote"
    (builtins.replaceStrings [ "@hosts@" "@jq@" ]
      [
        (lib.concatStringsSep " " (lib.remove osConfig.networking.hostName [ "durin" "gimli" "narvi" ]
          ++ lib.optional (osConfig.slopfactory.address != null) "slopfactory"))
        (lib.getExe pkgs.jq)
      ]
      (builtins.readFile ./launch/_opencode-remote));
  # Calls Hex recorded (modules/nixos/hex): list, read and search transcripts. Read-only.
  hexMcp = lib.optionalAttrs (config.programs.hex.enable or false) {
    hex = {
      type = "local";
      command = [ "${config.programs.hex.package}/bin/hex" "mcp" ];
    };
  };
in
{
  # The speech plugin's server voices its messages with speak-synthesize and speak-play.
  imports = [ ../speech ];

  # Plugin typecheck/tests, then load the real plugins under the deployed config.
  home.checks = [
    pluginBuild.check
    (import ./checks/load.nix { inherit lib pkgs; home = config; plugins = pluginBuild; })
    (import ./checks/claude-replay.nix {
      inherit pkgs opencode;
      filter = ../claude/lib/strip-replayed-tool-media.jq;
    })
  ];

  # programs.opencode installs OpenCode itself.
  home.packages = with pkgs; [ remoteCompletion ] ++ lib.optionals machine.hasGui [ libnotify notify browse ];

  # opencode-start: every launcher opens its session through this one script.
  # The work module adds linearis for Linear tickets.
  scripts.opencode-launch = {
    directory = ./launch;
    extras = [
      opencode
      focus
      pkgs.gh
      pkgs.socat
      config.programs.taskwarrior.package
      config.programs.tmux.package
      config.scripts.tmux.packages.tmux-session-name
    ] ++ lib.optional machine.hasGui config.programs.ghostty.package;
  };
  # opencode-auto-log: what auto mode decided, and how often you were asked.
  scripts.opencode-auto-mode = {
    directory = ./auto-mode;
    runtimeEnv.AUTO_MODE_LOG = autoModeLog;
  };
  # HACK: part of the lsp plugin's stand-in for V2's missing language servers
  # (its marker is in plugins/lsp/index.ts); servers come from lsp-servers.nix.
  # Upstream: anomalyco/opencode#38528
  # Remove when: the lsp plugin goes (V2 runs the configured servers itself).
  home.sessionVariables.OPENCODE_DISABLE_LSP_DOWNLOAD = "true";
  home.sessionVariables.OPENCODE_EXPERIMENTAL_LSP_TOOL = "true";

  programs.opencode = {
    enable = true;
    package = opencode;
    # Written to AGENTS.md. Desktop-only tools get their instructions only where they
    # exist; a machine adds its own notes with mkAfter (configurations/nixos/narvi).
    context = builtins.readFile ./AGENTS.md
      + lib.optionalString machine.hasGui (builtins.readFile ./AGENTS-desktop.md);
  };
  stylix.targets.opencode.enable = true;
  # HACK: Stylix's target also sets the V1 tui.theme, which OpenCode 2 ignores
  # (home-manager warns); cli.json below selects the stylix theme instead.
  # Upstream: nix-community/stylix#2536
  # Remove when: Stylix's opencode target sets the theme in cli.json instead of
  # programs.opencode.tui (nix-community/stylix#2536 closes).
  programs.opencode.tui = lib.mkForce { };

  keyHelp.opencode = {
    match.process = "(^|/)opencode( |$)";
    binds = [{
      key = "ctrl+p";
      description = "Command palette (lists binds)";
      keys = [ "C-p" ];
    }];
  };

  systemd.user.services.opencode-serve = {
    Unit = {
      Description = "Start the OpenCode server for paired apps";
      After = [ serveTarget ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${serve}/bin/opencode-serve";
    };
    Install.WantedBy = [ serveTarget ];
  };

  services.mako.settings = lib.mkIf machine.hasGui {
    "app-name=OpenCode category=opencode.waiting" = {
      width = 500;
      height = 900;
      default-timeout = 0;
      ignore-timeout = true;
      history = false;
      on-button-left = "exec ${notify}/bin/opencode-notify --focus \"$id\"";
    };
  };

  # HACK: a TUI settings change replaces the cli.json symlink with a regular
  # file. linkGeneration would move that to cli.json.bkp before linking, and an
  # OpenCode reading in that gap finds no cli.json and writes one migrated from
  # tui.json and kv.json, without plugins (2026-11-24). ln -T swaps it by
  # rename, so linkGeneration only replaces a symlink.
  # Upstream: anomalyco/opencode#45067
  # Remove when: anomalyco/opencode#45067 is fixed in the deployed OpenCode
  # (saving preferences leaves a symlinked cli.json a symlink).
  home.activation.opencodeCliJson = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
    cli=${lib.escapeShellArg "${config.xdg.configHome}/opencode/cli.json"}
    if [[ -f "$cli" && ! -L "$cli" ]]; then
      run cp $VERBOSE_ARG "$cli" "$cli.bkp"
      run ln -sfT $VERBOSE_ARG ${config.xdg.configFile."opencode/cli.json".source} "$cli"
    fi
  '';

  xdg.configFile = {
    "opencode/cli.json" = {
      force = true;
      text = builtins.toJSON {
        "$schema" = "https://opencode.ai/v2/cli.json";
        animations = true;
        attention.sound = true;
        attention.notifications = !machine.hasGui;
        # ctrl+o opens the external editor, as the old local vim plugin bound it;
        # the recent sessions menu it shadowed stays in the command palette.
        keybinds = {
          "prompt.editor" = "ctrl+o,<leader>e";
          "open.menu" = "none";
          # Agents cycle in the server's order, built-ins first: build, plan, pilot.
          # Going backwards makes shift+tab run plan → build → pilot.
          "agent.cycle" = "none";
          "agent.cycle.reverse" = "shift+tab";
        };
        plugins = [
          # No gt/gT: a "g t" normal_keybinds sequence swallows the g of gg, g$ and the rest.
          {
            package = "file://${plugins}/vim";
            options.enter_submit = true;
          }
          "file://${plugins}/auto-tabs"
          # Tags the TUI's pane with its focused tab's directory for the tmux bindings.
          {
            package = "file://${plugins}/tmux-dir";
            options.tmux = lib.getExe config.programs.tmux.package;
          }
        ]
        # The notifications TUI half is discovered through the server's plugin list.
        # Receives Hex dictation from the dictate script.
        ++ lib.optional machine.hasGui "file://${plugins}/dictation";
        diffs.wrap = "word";
        session = {
          # Not "autoaccept": the TUI would answer every permission request
          # itself, including auto mode's explicit asks (plugins/auto-mode).
          permissions = "prompt";
          markdown = "rendered";
          scrollbar = false;
          sidebar = "auto";
          thinking = "hide";
        };
        # TUIs are usually full-screen. Tab sets are per launch directory (scope cwd),
        # and opencode-start starts each repository's TUI at its main checkout.
        tabs = {
          mode = "on";
          layout = "vertical";
        };
        theme = {
          mode = "dark";
          name = "stylix";
        };
      };
    };
    # Add global skills as ./skills/<id>/SKILL.md.
    "opencode/skills" = {
      source = ./skills;
      recursive = true;
    };
    "opencode/commands" = {
      source = ./commands;
      recursive = true;
    };

    "opencode/opencode.json".text = builtins.toJSON {
      "$schema" = "https://opencode.ai/config.json";
      autoupdate = false;
      # HACK: a Console workspace sign-in (/connect → OpenCode) otherwise sets its
      # own paid hosted search, which fails with HTTP 402 when the workspace has no
      # credit instead of falling back to another provider.
      # Upstream: anomalyco/opencode#63487
      # Remove when: anomalyco/opencode#63487 is fixed in the deployed OpenCode.
      websearch.provider = "exa";
      lsp = lspServers;
      references.conf = {
        path = "${config.home.homeDirectory}/conf";
        description = builtins.concatStringsSep " " [
          "Declarative NixOS/home-manager configuration for this machine, including OpenCode itself"
          "(MCP servers, plugins, permissions, skills, AGENTS.md) and the dev tools agents rely on."
          "Read it when the environment behaves unexpectedly."
          "When OpenCode, an MCP server, or a dev tool is broken or misconfigured, this is where to fix it:"
          "follow its AGENTS.md."
        ];
      };
      mcp = hexMcp // lib.optionalAttrs machine.hasGui {
        slack = {
          type = "remote";
          url = "https://mcp.slack.com/mcp";
          # Slack requires MCP clients to be backed by a registered Slack app
          # (no dynamic client registration). Read-only user scopes only.
          oauth = {
            clientId = "{file:/run/secrets/slack_mcp_client_id}";
            clientSecret = "{file:/run/secrets/slack_mcp_client_secret}";
            scope = builtins.concatStringsSep " " [
              "search:read.public"
              "search:read.private"
              "search:read.mpim"
              "search:read.im"
              "search:read.files"
              "search:read.users"
              "files:read"
              "emoji:read"
              "channels:history"
              "groups:history"
              "mpim:history"
              "im:history"
              "channels:read"
              "groups:read"
              "mpim:read"
              "users:read"
              "users:read.email"
              "canvases:read"
            ];
          };
        };
        # Desktop-only browser tools can't reach the TUI; this is the TUI's browser:
        # Brave Origin with its logins, once its extension is paired (`browse pair`).
        browse = {
          type = "local";
          command = [ (lib.getExe browse) "mcp" ];
        };
      };
      #model = "openai/gpt-6-astra";
      model = "claude-agent/opus#xhigh";
      agents = {
        build.model = "claude-agent/opus#xhigh";
        explore.model = "claude-agent/sonnet#xhigh";
        title.model = "openai/gpt-6-luna";
        # Keeps track of all the user's work (the pilot skill), at a desk or on a phone call:
        # the pilot plugin moves the phone apps' "Voice" delegator session onto it.
        pilot = {
          description = "Keeps track of your tasks and sessions, says what's next, and runs phone voice calls.";
          mode = "primary";
          system = builtins.concatStringsSep " " [
            "You are the user's pilot: you keep track of their Taskwarrior tasks and OpenCode sessions on this computer,"
            "say what needs them and what to start next, and answer quick questions."
            "Load the pilot skill for status, what's left or what's next."
            "Start work or message another session only when the user asks."
            "On a phone call, the call instructions say how to speak."
          ];
        };
        expert = {
          description = "Handles architecture, difficult diagnosis, and independent code review. Helps simplify overengineered plans.";
          mode = "subagent";
          model = "claude-agent/fable#xhigh";
          permissions = [
            {
              action = "edit";
              resource = "*";
              effect = "deny";
            }
          ];
        };
      };
      # HACK: plugins here and in cli.json are registered by their /nix/store path,
      # never as Home Manager symlinks in the config directory: the loader caches
      # canonical paths, so a retargeted symlink silently loses its registration
      # after a generation change and reload. checks/reload.mjs enforces this.
      # Upstream: anomalyco/opencode#53763
      # Remove when: anomalyco/opencode#53763 is fixed in the deployed OpenCode.
      plugins = [
        {
          package = "file://${plugins}/lsp";
          options.servers = lspServers;
        }
        # Pushes to the iOS app paired through opencode-serve: when a run it prompted (or a session
        # with Always Notify) ends, and from the notify_phone tool. The desktop plugins don't see it.
        "file://${plugins}/mobile-notifications"
        # Session tools for the pilot agent; on a call from the phone apps' OpenCode Session
        # Delegator (Settings › Experimental), also live session and task overviews and the
        # phone-side ios_voice_* tools. It also wakes the latest `agent` session with a
        # [Task update] when a Taskwarrior task is completed, deleted or appears (pilot/taskupdates.ts),
        # and lists and prunes work worktrees, which open tasks keep (pilot/worktrees.ts).
        # Its TUI half adds a Tasks section to the session sidebar, grouped as work, conf and
        # the rest: sessions in flight (open in a TUI or running), tasks paused (their sessions
        # closed and idle) and startable tasks, refreshed each poll (pilot/tui.ts).
        # Calls switch to `model`: replies are spoken, so latency
        # matters. On 2026-11-23 Sol took ~3.6s a short turn and Sol Fast ~2.5s, but Fast uses
        # twice the ChatGPT plan allowance; turns are short, so standard speed costs little time.
        {
          package = "file://${plugins}/pilot";
          options.agent = "pilot";
          options.model = "openai/gpt-6.2-sol#low";
          options.task = lib.getExe config.programs.taskwarrior.package;
          options.timezone = "America/New_York";
          # pilot_worktrees: the worktrees of the repositories here, and pruning the finished ones.
          options.git = lib.getExe config.programs.git.package;
          options.workDirectory = "${config.home.homeDirectory}/Code/work";
        }
        # Worktrees OpenCode creates (worktree tools, /api/worktree, opencode-start) get
        # a branch named after them from a fresh origin, plus the .env files and direnv
        # approvals of the main checkout. They stay in OpenCode's own location.
        {
          package = "file://${plugins}/worktrees";
          options.git = lib.getExe config.programs.git.package;
          options.direnv = lib.getExe config.programs.direnv.package;
        }
        # Answers the asks of "auto" permission rules (permissions.nix): edits in
        # the session's directory and pushes of its branch outright, the rest by
        # a fast classifier that allows or explains the risk. /auto toggles it per
        # session; in plan sessions it allows only read-only actions. opencode-auto-log
        # reads its log.
        {
          package = "file://${plugins}/auto-mode";
          options = {
            rules = permissionRules;
            model = "openai/gpt-6-luna-fast";
            git = lib.getExe config.programs.git.package;
            log = autoModeLog;
            readOnlyAgents = [ "plan" ];
          };
        }
      ] ++ lib.optionals machine.hasGui [{
        package = "file://${plugins}/notifications";
        options.command = "${notify}/bin/opencode-notify";
        options.focusCommand = "${focus}/bin/opencode-focus";
        # Lists agents blocked in a browse handoff().
        options.browseCommand = lib.getExe browse;
        # Sessions here are hidden while `notification-center work` mutes them.
        options.workDirectory = "${config.home.homeDirectory}/Code/work";
        # The pilot: on a call its replies were already spoken; at a desk you asked it directly.
        options.quietAgents = [ "pilot" ];
      }
        {
          package = "file://${plugins}/usage";
          options.timezone = "America/New_York";
          options.claude = config.programs.claude-code.configDir;
        }
        # The speak tool, played where a TUI reports its session is on screen.
        {
          package = "file://${plugins}/speech";
          options.synthesize = lib.getExe config.scripts.speech.packages.speak-synthesize;
          options.play = lib.getExe config.scripts.speech.packages.speak-play;
        }];
      # HACK: gpt-6-astra is defined by hand because OpenCode's model list
      # (models.dev) didn't have it when it was added (2026-09-08).
      # Remove when: models.dev's openai provider lists gpt-6-astra with these
      # variants (it lists the model as of 2026-12-08).
      #
      # V2 model format (variants list, modelID, capabilities). Since 2.4.5 it
      # belongs under `providers`; the deprecated V1 `provider` skips it.
      providers = {
        openai.models."gpt-6-astra" = {
          modelID = "gpt-6-astra";
          name = "GPT-6 Astra";
          capabilities = {
            tools = true;
            input = [ "text" "image" ];
            output = [ "text" ];
          };
          limit = {
            context = 1050000;
            output = 128000;
          };
          variants = map
            (reasoningEffort: {
              id = reasoningEffort;
              settings = { inherit reasoningEffort; };
            })
            [ "low" "medium" "high" "xhigh" "max" ];
        };
      };
      # OpenCode knows no "auto": it asks, and the auto-mode plugin answers.
      permissions = map
        (rule: removeAttrs rule [ "reason" ] // lib.optionalAttrs (rule.effect == "auto") { effect = "ask"; })
        permissionRules;
    };
  };
}

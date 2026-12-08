{ flake, pkgs, config, machine, lib, ... }:
let
  inherit (flake) inputs;
in
{
  scripts.claude = {
    directory = ./.;
    extras = with pkgs; [ libnotify tmux ]
      ++ lib.optionals machine.hasGui [ hyprland xdotool ];
    # HACK: claude-agent (claude-agent.sh) filters Claude's stdin because OpenCode's
    # Claude Agent session replays send earlier tool images as if the user pasted
    # them; lib/strip-replayed-tool-media.jq swaps them for a note. The marker is
    # here because comments in the script are part of OpenCode's build.
    # Upstream: anomalyco/opencode#62085
    # Remove when: every host runs OpenCode >= 2.4.3 (fixed by anomalyco/opencode#66755);
    # then drop the wrapper, this override, the jq file and checks/claude-replay.nix.
    overrides.claude-agent.runtimeEnv.CLAUDE = lib.getExe config.programs.claude-code.package;
  };

  # Use home-manager's official Claude Code module
  programs.claude-code = {
    enable = true;
    # The native binary, wrapped.

    # HACK: Claude Code keeps .claude.json in CLAUDE_CONFIG_DIR when it is set and
    # otherwise in ~/.claude.json, which impermanence would wipe; home-manager
    # only exports CLAUDE_CONFIG_DIR for a non-default configDir, so the wrapper
    # always sets it.
    # Upstream: anthropics/claude-code#1455
    # Remove when: Claude Code keeps .claude.json inside ~/.claude without
    # CLAUDE_CONFIG_DIR (anthropics/claude-code#1455 fixed).
    package = pkgs.symlinkJoin {
      name = "claude-code";
      paths = [ inputs.claude-code.packages.${pkgs.stdenv.hostPlatform.system}.default ];
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postBuild = ''
        wrapProgram $out/bin/claude --set-default CLAUDE_CONFIG_DIR ${config.programs.claude-code.configDir}
      '';
      meta.mainProgram = "claude";
    };

    # Settings for ~/.claude/settings.json
    settings = {
      showThinkingSummaries = true;
      voiceEnabled = machine.hasGui;
      autoMemoryEnabled = false;
      # Disable claude.ai MCP integrations (Gmail, Calendar, Drive, Slack, Linear)
      mcpServers = { };
      disabledMcpServers = [ "claude_ai_Gmail" "claude_ai_Google_Calendar" "claude_ai_Google_Drive" "claude_ai_Slack" "claude_ai_Linear" ];
      permissions = {
        Bash = {
          allowed = [
            "ls"
            "rg"
            "find"
            "grep"
            "cat"
            "head"
            "tail"
            "wc"
            "sort"
            "uniq"
            "cut"
            "tree"
            "file"
            "stat"
            "du"
            "df"
            "ps"
            "which"
            "type"
            "whereis"
            "locate"
            "basename"
            "dirname"
            "realpath"
            "readlink"
            "date"
            "echo"
            "printf"
            "test"
            "expr"
            "git status"
            "git log"
            "git diff"
            "git show"
            "git branch"
            "git remote"
            "nix eval"
            "nix log"
            "nix show-derivation"
            "nix path-info"
            "nix why-depends"
            "nix show-config"
            "nix hash"
            "nix search"
            "nix flake show"
            "nix flake metadata"
            "nix flake check"
            "nix store ls"
            "nix store cat"
            "nix store diff-closures"
            "nix store ping"
            "nix store verify"
          ];
          denied = [
            "git add"
            "git commit"
            "git push"
            "git pull"
            "git merge"
            "git rebase"
            "git reset"
            "git revert"
            "git checkout"
            "git switch"
            "git stash"
            "git cherry-pick"
            "git apply"
            "git am"
            "git clean"
            "git rm"
            "git mv"
            "git tag"
            "git fetch"
            "git clone"
            "git submodule"
            "git worktree"
            "git reflog"
            "git gc"
            "git fsck"
            "git filter-branch"
            "git replace"
            "git notes"
          ];
        };
      };
      hooks = lib.optionalAttrs machine.hasGui {
        Notification = [
          {
            matcher = "";
            hooks = [
              {
                type = "command";
                command = "claude-user-input";
              }
            ];
          }
        ];
        Stop = [
          {
            matcher = "";
            hooks = [
              {
                type = "command";
                command = "claude-completed";
              }
            ];
          }
        ];
        SubagentStop = [
          {
            matcher = "";
            hooks = [
              {
                type = "command";
                command = "claude-completed";
              }
            ];
          }
        ];
      };
    };

    # Global context file (~/CLAUDE.md)
    context = ''
      NixOS. Direnv loads devshells. `nix shell nixpkgs#<pkg> -c <cmd>` if needed, not `nix-shell -p`
      (it runs the direnv-exported shellHook in whatever repo you cd to).
      CLIs: gh, linearis
      Test fixes. Be skeptical.
      Do not be afraid to raise limitations or possible mistakes I missed.
      Ask clarifying questions.
      Suggest possible oversights.
      If you need to fundamentally change the plan from what I said tell me why.
      Questions are usually not rhetorical.
      "What's wrong with x?" does not mean fix x.
      If I ask you to diagnose a problem that's a request to plan.
      Sometimes the best solution is to ask me to solve something.
      If the commit sign fails maybe I need to plug in the yubikey.
      If the gcloud token is stale just run `gcloud auth login` and ask me to approve it.
      When a command would open a browser page for me to approve (gcloud, gh, OAuth logins),
      run it with `BROWSER=echo` so it prints the URL, open that URL in a browser tab you control,
      and point me at that tab.
    '';
  };

  home.packages = lib.optionals machine.hasGui [
    pkgs.libnotify
    pkgs.sox
  ];

  home.file = lib.optionalAttrs machine.hasGui {
    ".local/share/icons/claude-icon.svg".source = inputs.claude-icon;
  };
}

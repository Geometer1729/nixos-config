{ config, pkgs, ... }:
{
  programs.taskwarrior = {
    enable = true;
    package = pkgs.taskwarrior3;
    config = {
      urgency."inherit" = "on";
      # HACK: `task news` records that the news was read by writing news.version
      # into taskrc, which home-manager generates read-only, so every report nags
      # "Please run 'task news'" unless it is set here. It follows the package's
      # version, so an upgrade skips its news (read it with `task news`).
      # Remove when: Taskwarrior records the read news version outside taskrc.
      "news.version" = config.programs.taskwarrior.package.version;
      search.case.sensitive = "no";
      uda.page = {
        type = "string";
        label = "Page";
      };
      # Linked sessions, as space-separated <host>:<session ID>; see opencode-start.
      uda.opencode = {
        type = "string";
        label = "OpenCode";
        # Marks linked tasks in reports' opencode.indicator column.
        indicator = "◆";
      };
      # Worktrees the task claims besides those whose branch names its Linear ID,
      # as space-separated <host>:<directory>; see opencode-start and the pilot plugin.
      uda.worktrees = {
        type = "string";
        label = "Worktrees";
      };
    };
  };

  programs.zsh.shellAliases =
    {
      ta = "task add";
      to = "taskopen";
      t = "task";
      note = "task +LATEST annotate Notes;taskopen $(task +LATEST ids)";
      qn = "quick-note";
      quicknote = "quick-note";
    };

  imports = [
    ./scripts.nix
    ./vit.nix
    ./taskchampion-client.nix
    ./gtd.nix
    ./dailies.nix
    ./import.nix
  ];
}

{ pkgs, ... }:
{
  programs.taskwarrior = {
    enable = true;
    package = pkgs.taskwarrior3;
    config = {
      urgency."inherit" = "on";
      "news.version" = "3.4.1"; # I don't love this but it beats everything else I've tried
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
